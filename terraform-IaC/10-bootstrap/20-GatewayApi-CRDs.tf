data "http" "gateway_api_crds" {
  url = "https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.6.0/standard-install.yaml"
}

data "kubectl_file_documents" "gateway_api_crds" {
  content = data.http.gateway_api_crds.response_body
}

resource "kubectl_manifest" "gateway_api_crds" {
  depends_on = [ helm_release.argocd ]
  for_each          = data.kubectl_file_documents.gateway_api_crds.manifests
  yaml_body         = each.value
  server_side_apply = true
  force_conflicts   = true
  wait = true // waits finalizers to complete the objects deletion
  wait_for_rollout = true
}



# resource "local_file" "gateway-api-crds-app" {
#   filename = "${var.argocd-dir}/platform/20-gateway-api-crds.app.yaml"
#   content = yamlencode({
#     apiVersion = "argoproj.io/v1alpha1"
#     kind       = "Application"
#     metadata = {
#       name        = "gateway-api-crds-tf"
#       namespace   = "argocd"
#       annotations = { "argocd.argoproj.io/sync-wave" = "20" }
#     }
#     spec = {
#       project = "default"
#       source = {
#         repoURL        = "https://github.com/kubernetes-sigs/gateway-api.git"
#         path           = "config/crd/standard"
#         targetRevision = "v1.7.1"
#       }
#       destination = {
#         server    = "https://kubernetes.default.svc"
#         namespace = "kube-system"
#       }
#       syncPolicy = {
#         automated = {
#           prune    = false
#           selfHeal = true
#         }
#         syncOptions = ["ServerSideApply=true"]
#         retry = {
#           limit = 5
#           backoff = {
#             duration = "10s",
#             factor   = 2,
#           maxDuration = "2m" }
#         }
#       }

#     }
#   })
# }
