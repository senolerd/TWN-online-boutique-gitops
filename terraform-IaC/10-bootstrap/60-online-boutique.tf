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
  depends_on = [ helm_release.argocd, helm_release.aws-lbc, kubectl_manifest.gateway_api_crds,  kubectl_manifest.online_boutique_ns ]
  wait = true
  wait_for_rollout = true 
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
        repoURL        = "https://github.com/senolerd/TWN-online-boutique-gitops.git"
        path           = "online-boutique-chart"
        targetRevision = "move_helm_to_jenkins"
        # repoURL        = "oci://${data.aws_caller_identity.current.account_id}.dkr.ecr.${data.terraform_remote_state.infra.outputs.region}.amazonaws.com/charts"
        # path           = "online-boutique"
        # targetRevision = "0.10.7-20865a4-b83"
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
#         namespace = "online-boutique" # prod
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
