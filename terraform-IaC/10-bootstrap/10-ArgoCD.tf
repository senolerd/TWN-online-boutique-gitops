resource "helm_release" "argocd" {
  name       = "argocd"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argo-cd"
  # version = "10.9.2"
  version          = "10.20.13"
  namespace        = "argocd"
  create_namespace = true
  wait             = true
  wait_for_jobs    = true
  timeout          = 600
  values = [yamlencode({
    configs = {
      params = {
        "server.insecure" = true
      }
    }
  })]
}
