resource "kubectl_manifest" "online_boutique_ns" {
  yaml_body = yamlencode({
    apiVersion = "v1"
    kind       = "Namespace"
    metadata = {
      name       = data.terraform_remote_state.infra.outputs.chart_name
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
      name       = data.terraform_remote_state.infra.outputs.chart_name
      namespace  = "argocd"
      finalizers = ["resources-finalizer.argocd.argoproj.io"]
    }
    spec = {
      project = "default"
      destination = {
        server    = "https://kubernetes.default.svc"
        namespace = data.terraform_remote_state.infra.outputs.chart_name
      }
      source = {
        repoURL        = data.terraform_remote_state.infra.outputs.repo_url
        path           = "${data.terraform_remote_state.infra.outputs.chart_name}-chart"
        targetRevision = data.terraform_remote_state.infra.outputs.repo_revision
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

output "Grafana_Address" {
  value = "https://grafana.${data.terraform_remote_state.infra.outputs.hosted_zone_name}"
}

output "ArgoCD_Address" {
  value = "https://argocd.${data.terraform_remote_state.infra.outputs.hosted_zone_name}"
}
