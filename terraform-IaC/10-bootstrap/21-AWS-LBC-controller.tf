resource "helm_release" "aws-lbc" {
    depends_on = [ kubectl_manifest.gateway_api_crds ]
    name             = "aws-load-balancer-controller"
    repository       = "https://aws.github.io/eks-charts"
    chart            = "aws-load-balancer-controller"
    version          = "3.8.0"
    namespace        = "kube-system"
    create_namespace = false
    wait             = true
    wait_for_jobs    = true
    timeout          = 600
    values = [
        yamlencode({
            clusterName = data.terraform_remote_state.infra.outputs.vpc_name
            region      = data.terraform_remote_state.infra.outputs.region
            vpcTags     = { Name = data.terraform_remote_state.infra.outputs.vpc_name }
            serviceAccount = {
                create = true
                name   = "aws-load-balancer-controller"
            }
            controllerConfig = {
                featureGates = {
                    ALBGatewayAPI = true
                }
            }
        })
    ]
}
