def __init__() {
    env.APP_VERSION = "${BOUTIQUE_BRANCH.replace('/','-')}-${GIT_COMMIT[0..6]}-b${BUILD_NUMBER}"
}

services = [
    adservice:[repo: "adservice", srcDir: "adservice", port: 9555, rep: 1],
    cartservice:[repo: "cartservice", srcDir: "cartservice/src", port: 7070, rep: 1],
    checkoutservice:[repo: "checkoutservice", srcDir: "checkoutservice", port: 5050, rep: 1],
    currencyservice:[repo: "currencyservice", srcDir: "currencyservice", port: 7000, rep: 1],
    emailservice:[repo: "emailservice", srcDir: "emailservice", port: 8080, rep: 1],
    frontend:[repo: "frontend", srcDir: "frontend", port: 8080, rep: 1],
    paymentservice:[repo: "paymentservice", srcDir: "paymentservice", port: 50051, rep: 1],
    productcatalogservice:[repo: "productcatalogservice", srcDir: "productcatalogservice", port: 3550, rep: 1],
    recommendationservice:[repo: "recommendationservice", srcDir: "recommendationservice", port: 8080, rep: 1],
    shippingservice:[repo: "shippingservice", srcDir: "shippingservice", port: 50051, rep: 1],
    // shoppingassistantservice:[repo: "shoppingassistantservice", srcDir: "shoppingassistantservice", port: 8080, rep: 1] Asking google's alloydb (postgre)
]

def pullProjectSource(){
  // A fresh start
    sh'''
        rm -rf microservices-demo
        git clone --depth 1 --branch ${BOUTIQUE_BRANCH}  ${BOUTIQUE_REPO}
    '''
}

def buildImages(){
    ecrLogin()
    
    for (service in services.entrySet()){
        services[service.key].imguri = "${ECR_REGISTRY}/${service.value.repo}:${env.APP_VERSION}"

        dir("${WORKSPACE}/microservices-demo/src/$service.value.srcDir"){

            // small fixes per APIs if needed
            _minorPatches(service.key)

            // comment out party ruiner arg
            sh  """
                    sed -i 's/^ARG BUILDPLATFORM.*/# &/' Dockerfile
                    podman build -t ${service.value.imguri} --label "SCM_VERSION=${BOUTIQUE_BRANCH}" . 
                    podman image prune -f
                """
        }
    }
}

def _minorPatches(service){
  // shoppingasistanceservice is missin "asyncio", adding to requirements.txt
  if ( service == "shoppingassistantservice" ) {
    sh 'echo aiohttp >> requirements.txt'
  }
}

def ecrLogin(){
    // "env.AWS_USER_ID" and "env.ECR_REGISTRY" are defined here, too with registry login
    echo "ecrLogin"
    withCredentials([usernamePassword(credentialsId: 'aws_devops_cred', passwordVariable: 'AWS_SECRET_ACCESS_KEY', usernameVariable: 'AWS_ACCESS_KEY_ID')]) {
        env.AWS_USER_ID = sh(script:'aws sts get-caller-identity --query "Account" --output text', returnStdout: true).trim()
        env.ECR_REGISTRY = "${AWS_USER_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"
        echo "CALLER ID: $AWS_USER_ID"
        sh '''
            aws ecr get-login-password \
            --region $AWS_REGION | podman login --username AWS --password-stdin ${AWS_USER_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com
        '''
    }
}

def pushImages(){
    withCredentials([usernamePassword(credentialsId: 'aws_devops_cred', passwordVariable: 'AWS_SECRET_ACCESS_KEY', usernameVariable: 'AWS_ACCESS_KEY_ID')]) {
        for (service in services.entrySet()){
            // Checking whether the repository is exist
            def isRepoExist =  sh(script:"aws ecr describe-repositories --repository-names ${service.value.repo} --region ${AWS_REGION} > /dev/null 2>&1", returnStatus: true)
            if (isRepoExist != 0){
                sh "aws ecr create-repository --repository-name ${service.value.repo} --region ${AWS_REGION}  > /dev/null 2>&1"
            }
    
            sh """
              podman push $service.value.imguri
              podman image rm $service.value.imguri
            """
        }
    }
}

def helmChartCreate(){

    echo 'CREATING HELM CHART'
    sh "rm -rf  ${BOUTIQUE_HELM_CHART_NAME}"
    sh "helm create ${BOUTIQUE_HELM_CHART_NAME}"

    // Cleaning the new chart
    dir(env.BOUTIQUE_HELM_CHART_NAME) {

        // Create new Chart.yaml
        _createHelmChartYaml(env.APP_VERSION)
        
        // Creating templates and values.yaml per service
        for (service in services.entrySet()){ 
            _addServiceVarToValuesYaml(service.value)
            _addDeploymentAndServiceTemplate(service.value)
        }
        
        // Gateway API and ALB resources
        _addTargetGroupConfig()
        _addHttpRoute()

        // Adding Redis deployment and service
        _addRedis()
    }
}

def _addServiceVarToValuesYaml(Map service){
    // Modifying values.yaml

  dir(env.BOUTIQUE_HELM_CHART_NAME) {
    writeFile(
      file: 'values.yaml', 
      text: """\
          # ${service.repo} variables
          ${service.repo}:
              name: ${service.repo}
              port: ${service.port}
              imguri: ${service.imguri}
              replica: ${service.rep}
          """.stripIndent(), 
      encoding: 'UTF-8'
    )
  }
}

def _addDeploymentAndServiceTemplate(Map service){
    // Creating microservice deployment and service manifest templates
    dir(env.BOUTIQUE_HELM_CHART_NAME) {
    writeFile(
      file: "templates/${service.repo}.yaml", 
      text: """\
            apiVersion: apps/v1
            kind: Deployment
            metadata:
                name: "${service.repo}-deployment"
            labels:
                app: "${service.repo}"
            spec:
                replicas: {{ .Values.${service.repo}.replica }}
                selector:
                    matchLabels:
                    app: "${service.repo}"
            template:
                metadata:
                labels:
                    app: "${service.repo}"
                spec:
                    containers:
                    - name: "${service.repo}"
                      image: "{{ .Values.${service.repo}.imguri }}"
                      ports:
                      - containerPort: {{ .Values.${service.repo}.port }}
                      env:
                      - name: PORT
                        value: "{{ .Values.${service.repo}.port }}"
                      - name: AD_SERVICE_ADDR
                        value: "{{ .Values.adservice.name }}:{{ .Values.adservice.port }}"
                      - name: CART_SERVICE_ADDR
                        value: "{{ .Values.cartservice.name }}:{{ .Values.cartservice.port }}"
                      - name: CHECKOUT_SERVICE_ADDR
                        value: "{{ .Values.checkoutservice.name }}:{{ .Values.checkoutservice.port }}"
                      - name: CURRENCY_SERVICE_ADDR
                        value: "{{ .Values.currencyservice.name }}:{{ .Values.currencyservice.port }}"
                      - name: EMAIL_SERVICE_ADDR
                        value: "{{ .Values.emailservice.name }}:{{ .Values.emailservice.port }}"
                      - name: FRONTEND_SERVICE_ADDR
                        value: "{{ .Values.frontend.name }}:{{ .Values.frontend.port }}"
                      - name: PAYMENT_SERVICE_ADDR
                        value: "{{ .Values.paymentservice.name }}:{{ .Values.paymentservice.port }}"
                      - name: PRODUCT_CATALOG_SERVICE_ADDR
                        value: "{{ .Values.productcatalogservice.name }}:{{ .Values.productcatalogservice.port }}" 
                      - name: RECOMMENDATION_SERVICE_ADDR
                        value: "{{ .Values.recommendationservice.name }}:{{ .Values.recommendationservice.port }}" 
                      - name: SHIPPING_SERVICE_ADDR
                        value: "{{ .Values.shippingservice.name }}:{{ .Values.shippingservice.port }}" 
                      - name: SHOPPING_ASSISTANT_SERVICE_ADDR
                        value: "null"                        
                      - name: REDIS_ADDR
                        value: "redis-cart:6379"
                      - name: ENV_PLATFORM
                        value: "aws"
                      - name: ENABLE_SHOPPING_ASSISTANT
                        value: "false"
                      - name: DISABLE_PROFILER
                        value: "1"
                      - name: DISABLE_TRACING
                        value: "1"
                      - name: DISABLE_DEBUGGER
                        value: "1"
                      - name: REGION
                        value: "us-east-1"
                      - name: PROJECT_ID
                        value: "hello1"
                      - name: GCP_PROJECT
                        value: "hello2"
                      - name: GOOGLE_CLOUD_PROJECT
                        value: "hello3"
            ---
            apiVersion: v1
            kind: Service
            metadata:
                name: "${service.repo}"
            spec:
                selector:
                    app: "${service.repo}"
                ports:
                - protocol: TCP
                  port: {{ .Values.${service.repo}.port }}
                  targetPort: {{ .Values.${service.repo}.port }}
            """.stripIndent(), 
      encoding: 'UTF-8'
    )
  }
}

def _createHelmChartYaml(appver){
    dir(BOUTIQUE_HELM_CHART_NAME) {
        writeFile(
            file: 'Chart.yaml', 
            text: """\
                apiVersion: v2
                name: ${BOUTIQUE_HELM_CHART_NAME}
                description: A Helm chart for Online Boutique Application
                type: application
                appVersion: "${env.BOUTIQUE_BRANCH}"
                versionx: "${env.APP_VERSION}"
                """.stripIndent(), 
            encoding: 'UTF-8'
        )
    }
}

def _addTargetGroupConfig(){
    dir(env.BOUTIQUE_HELM_CHART_NAME) {
        writeFile(
            file: 'templates/targetGroupConfig.yaml', 
            text: """\
                apiVersion: "gateway.k8s.aws/v1beta1"
                kind: TargetGroupConfiguration
                metadata:
                    name: "frontend-tgc"
                    annotations: 
                        "argocd.argoproj.io/sync-wave": "10" 
                spec:
                    targetReference:
                        name: "frontend"
                    defaultConfiguration:
                        targetType: "ip"     
                        healthCheckConfig:
                            healthCheckPath: "/_healthz" 
                """.stripIndent(), 
            encoding: 'UTF-8'
        )
    }
}

def _addHttpRoute(){
    dir(env.BOUTIQUE_HELM_CHART_NAME) {
        writeFile(
            file: 'templates/httproute.yaml', 
            text: """\
                apiVersion: "gateway.networking.k8s.io/v1"
                kind: HTTPRoute
                metadata:
                    name: "boutique-httproute"
                    annotations: 
                        "argocd.argoproj.io/sync-wave": "20" 
                spec:
                    hostnames: 
                        - "boutique.${env.AWS_ROUTE53_DOMAIN}"
                    parentRefs: 
                        - group: "gateway.networking.k8s.io"
                        kind : "Gateway"
                        name : "${env.K8S_GATEWAY}"
                        namespace: "gateway-system"
                    rules: 
                    - matches: 
                    - path: 
                        type: "PathPrefix"
                        value: "/" 
                    backendRefs:
                    - name: frontend
                        port: 8080
                        group: ""
                        kind: "Service"
                        weight: 1
                """.stripIndent(), 
            encoding: 'UTF-8'
        )
    }
}

def _addRedis(){
    dir(env.BOUTIQUE_HELM_CHART_NAME) {
        writeFile(
            file: 'templates/redis-cart.yaml', 
            text: """\
                apiVersion: apps/v1
                kind: Deployment
                metadata:
                    name: "redis-cart-deployment"
                    labels:
                        app: "redis-cart"
                spec:
                    replicas: 1
                    selector:
                        matchLabels:
                            app: "redis-cart"
                    template:
                        metadata:
                            labels:
                                app: "redis-cart"
                        spec:
                            containers:
                            - name: "redis-cart"
                            image: "docker.io/redis:latest"
                            ports:
                            - containerPort: 6379
                ---
                apiVersion: v1
                kind: Service
                metadata:
                    name: "redis-cart"
                spec:
                    selector:
                        app: "redis-cart"
                    ports:
                    - protocol: TCP
                    port: 6379
                    targetPort: 6379
                EOF
                """.stripIndent(), 
            encoding: 'UTF-8'
        )
    }
}

def helmChartLinting(){
  sh 'helm lint ${BOUTIQUE_HELM_CHART_NAME}'
}

def helmChartPackAndPush(){
    // Package 
    sh 'helm package ${BOUTIQUE_HELM_CHART_NAME}'

    withCredentials([usernamePassword(credentialsId: 'aws_devops_cred', passwordVariable: 'AWS_SECRET_ACCESS_KEY', usernameVariable: 'AWS_ACCESS_KEY_ID')]) {
        env.AWS_USER_ID = sh(script:'aws sts get-caller-identity --query "Account" --output text', returnStdout: true).trim()
        env.ECR_REGISTRY = "${AWS_USER_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"

        sh '''
            aws ecr get-login-password \
            --region $AWS_REGION | podman login --username AWS --password-stdin ${AWS_USER_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com
        '''

        if (!_isEcrRepoExist(env.BOUTIQUE_HELM_CHART_NAME) ) {
                sh "aws ecr create-repository --region ${env.AWS_REGION} --repository-name ${env.BOUTIQUE_HELM_CHART_NAME}"
        }

        //ship the helm package
        sh 'helm push ${BOUTIQUE_HELM_CHART_NAME}-${APP_VERSION} oci://${ECR_REGISTRY}'
    }

    
    sh '''
        rm -rf ${BOUTIQUE_HELM_CHART_NAME}-${APP_VERSION}
    '''
}



def cveScan(){

    for (service in services.entrySet()){
        String reportFile = "${service.value.repo}-${env.APP_VERSION}_cve_scan_result.${env.CVE_SCAN_REPORT_FORMAT}"

        services[service.key].cveScanPassed = sh( returnStatus: true, script:"""
            podman run --rm \
            --security-opt label=disable \
            -v /run/user/\$(id -u)/podman/podman.sock:/run/podman/podman.sock \
            -v trivy-cache:/root/.cache \
            docker.io/aquasec/trivy:latest image \
            --image-src podman --format ${env.CVE_SCAN_REPORT_FORMAT} \
            --podman-host /run/podman/podman.sock \
            --severity ${env.CVE_SEVERITY} --exit-code 1 --ignore-unfixed \
            ${service.value.imguri} > ${reportFile}
        """) == 0

        archiveArtifacts artifacts: reportFile, allowEmptyArchive: true
    }

    def failed_scan_list = []

    for (service in services.entrySet()){
        if (!services[service.key].cveScanPassed){ 
            failed_scan_list.add(service.key)
            echo ">>> Image scan failed: ${service.value.imguri}"
        }
    }

    if ( failed_scan_list.size() > 0 && !env.CVE_USE_VULNERABLE_IMAGE.toBoolean() ) { 
        error("Pipeline is stopped because of failed CVE scan${failed_scan_list.size() > 1 ? 's.':'.'}")
    }

    if ( env.CVE_USE_VULNERABLE_IMAGE.toBoolean()) {
        echo """
            ******************************************************************
            *                                                                *
            *                     !!!! CAUTION  !!!!                         *
            *       THE BUILD IS CONTINUE WITH VULNERABLE IMAGE${failed_scan_list.size() > 1 ? 'S.':'. '}            *
            *                                                                *
            ******************************************************************
        """
    }
}

def updateGithubHelmChart(){
    sh """ 
        git config --replace-all user.email ${env.CI_BOT_EMAIL}
        git config --replace-all user.name ${env.CI_BOT_USERNAME}
        git add .
        git commit -m "Helm chart update for ${env.APP_VERSION} ${CI_BOT_COMMIT_SIGN}"
    """
    withCredentials([gitUsernamePassword(credentialsId: CI_BOT_GITHUB_CRED, gitToolName: 'Default')]) {
        sh "git push origin HEAD:${env.GIT_BRANCH.replace("origin/","")}"
    }
}

boolean _isEcrRepoExist(String repoName) {  
    String result = sh(script: """
        set +e
        output=\$(aws ecr describe-repositories --region ${env.AWS_REGION} --repository-names $repoName 2>&1)
        status=\$?
        set -e

        if [ \$status -eq 0 ]; then 
            echo 'true'
        elif echo \$output | grep -q 'RepositoryNotFoundException'; then
            echo 'false'
        else
            echo \$output
        fi

    """, returnStdout: true).trim()
    echo "FINAL: ${result.toBoolean()}"
    return result.toBoolean()
}





return this
