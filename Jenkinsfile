def utils
pipeline{
    agent any 
    environment{
        // Boutique Source
        BOUTIQUE_REPO = "https://github.com/GoogleCloudPlatform/microservices-demo.git"
        BOUTIQUE_BRANCH = "v0.10.7"
        // Helm chart
        CHART_NAME = "online-boutique"
        CHART_VERSION = "${BOUTIQUE_BRANCH -'v'}"
        // CHART_VERSION = "${BOUTIQUE_BRANCH -'v'}"
        CHARTS_REPO = "charts"
        // AWS
        AWS_CRED_ID = "aws_devops_cred" //
        AWS_REGION = "us-east-1"
        AWS_ROUTE53_DOMAIN = "senolerd.xyz"
        K8S_GATEWAY = "public-gw"

        // Jenkins server's GitHub bot identity for helm chart version bump Up
        CI_BOT_GITHUB_CRED = 'git-pat-twn-online-boutique-gitops' // Username/Password kind of credential w/ GitHub' Username/PAT 
        CI_BOT_USERNAME = "Alfred Pennyworth"
        CI_BOT_EMAIL = "alfred_pennyworth@wayneenterprises.com"
        CI_BOT_COMMIT_SIGN = "[skip ci]" // (?s).*\[skip ci\].*

        // Trivy CVE scanner
        CVE_SCAN_ENABLED = false
        CVE_SEVERITY = "HIGH,CRITICAL" // "UNKNOWN,LOW,MEDIUM,HIGH,CRITICAL"
        CVE_SCAN_REPORT_FORMAT = "json"
        CVE_USE_VULNERABLE_IMAGE = false // "true" for pipeline testing, "false" for normal operation
    }
    stages{
        stage("init") { 
            steps{  
                script{
                    echo "init for Boutique ${BOUTIQUE_BRANCH} has started" 
                    utils = load "libs/utils.groovy"
                    utils.__init__()
                }
            } 
        }

        stage("Download Source") { 
            steps{
                script{
                    utils.pullProjectSource()
                }
            } 
        } 

        // stage("Build Images") { 
        //     steps{  
        //         script{
        //             utils.buildImages()
        //         }
        //     } 
        // } 

        // stage("Image CVE Scan") { 
        //     when { 
        //         expression { env.CVE_SCAN_ENABLED.toBoolean() } 
        //     } 
        //     steps{  
        //         script{
        //             utils.cveScan()
        //         }
        //     } 
        // } 

        // stage("Push images to ECR") { 
        //     steps{  
        //         script{
        //             utils.pushImages()
        //         }
        //     } 
        // } 

        stage("Helm chart create and push to repo") { 
            steps{  
                script{
                    utils.helmChartCreate() // creates new chart
                    utils.helmChartLinting() // new chart linting
                    utils.helmChartPackAndPush() // Pushing helm package to oci://ECR 
                }
            } 
        } 

        // stage("Helm Chart Version Bump Up") { 
        //     steps{  
        //         script{
        //             utils.updateGithubHelmChart()
        //         }
        //     } 
        // } 

    }
}
