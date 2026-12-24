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

# Install AWS LBC controller wia ArgoCD as sub application of app-of-apps with wave annotation 20
# resource "local_file" "aws-load-balancer-controller-app" {
#   filename = "${var.argocd-dir}/platform/21-aws-load-balancer-controller.app.yaml"
#   content = yamlencode({
#     apiVersion = "argoproj.io/v1alpha1"
#     kind       = "Application"
#     metadata = {
#       name      = "aws-load-balancer-controller-tf"
#       namespace = "argocd"
#       annotations = { "argocd.argoproj.io/sync-wave" = "21" }
#     }
#     spec = {
#       project = "default"
#       source = {
#         repoURL        = "https://aws.github.io/eks-charts"
#         chart          = "aws-load-balancer-controller"
#         targetRevision = "3.8.0"
#         # targetRevision = "3.5.0"
#         helm = {
#           releaseName = "aws-load-balancer-controller"
#           valuesObject = {
#             clusterName = data.terraform_remote_state.infra.outputs.vpc_name
#             region      = data.terraform_remote_state.infra.outputs.region
#             vpcTags     = { Name = data.terraform_remote_state.infra.outputs.vpc_name }
#             serviceAccount = {
#               create = true
#               name   = "aws-load-balancer-controller"
#             }
#             controllerConfig = {
#               featureGates = {
#                 ALBGatewayAPI = true
#               }
#             }
#           }
#         }
#       }
#       destination = {
#         server    = "https://kubernetes.default.svc"
#         namespace = "kube-system"
#       }
#       syncPolicy = {
#         automated = {
#           prune    = true
#           selfHeal = true
#         }
#         retry = {
#           limit   = 5
#           backoff = { duration = "10s", factor = 2, maxDuration = "2m" }
#         }
#       }
#     }
#   })
# }