data "aws_caller_identity" "current" {}

resource "kubectl_manifest" "online_boutique_ns" {
  yaml_body = yamlencode({
    apiVersion = "v1"
    kind       = "Namespace"
    metadata = {
      name       = "online-boutique"
    }
  })
}
  
resource "kubectl_manifest" "online_boutique_helm" {
  depends_on = [ helm_release.aws-lbc ]
  yaml_body = yamlencode({
    apiVersion = "argoproj.io/v1alpha1"
    kind       = "Application"
    metadata = {
      name       = "online-boutique"
      namespace  = "argocd"
      finalizers = ["resources-finalizer.argocd.argoproj.io"]
    }
    spec = {
      project = "default"
      destination = {
        server    = "https://kubernetes.default.svc"
        namespace = "online-boutique"
      }
      source = {
        repoURL        = "oci://${data.aws_caller_identity.current.account_id}.dkr.ecr.${data.terraform_remote_state.infra.outputs.region}.amazonaws.com"
        path           = "charts/online-boutique"
        targetRevision = "v0.10.7-20865a4-b83"
      }
      syncPolicy = {
        automated = {
          prune    = true
          selfHeal = true
        }
        syncOptions = [
          "CreateNamespace=true",
          "ServerSideApply=true"
        ]
      }
    }
  })
}


# resource "local_file" "boutique-helm-app" {
#   filename = "${data.terraform_remote_state.infra.outputs.argocd-dir}/apps/50-boutique-app-${data.terraform_remote_state.infra.outputs.env}.app.yaml"
#   content = yamlencode({
#     apiVersion = "argoproj.io/v1alpha1"
#     kind       = "Application"
#     metadata = {
#       name      = "boutique-helm-app-${data.terraform_remote_state.infra.outputs.env}-tf"
#       namespace = "argocd"
#       annotations = {
#         "argocd.argoproj.io/sync-wave" = "50"
#       }
#       finalizers = ["resources-finalizer.argocd.argoproj.io"]
#     }
#     spec = {
#       project = "default"
#       source = {
#         repoURL        = "https://github.com/senolerd/TWN-online-boutique-gitops.git"
#         path           = "boutique-helm"
#         targetRevision = "HEAD"
#       }
#       destination = {
#         namespace = "boutique-${data.terraform_remote_state.infra.outputs.env}" # prod
#         name      = "in-cluster"
#       }
#       syncPolicy = {
#         automated = {
#           prune    = true
#           selfHeal = true
#         }
#         syncOptions = [
#           "CreateNamespace=true",
#           "ServerSideApply=true"
#         ]
#       }
#     }
#   })
# }
