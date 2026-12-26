resource "kubectl_manifest" "monitoring_ns" {
  yaml_body = yamlencode({
    apiVersion = "v1"
    kind       = "Namespace"
    metadata = {
      name       = "monitoring"
    }
  })
}

resource "kubectl_manifest" "prometheus-helm-operator-app" {
  depends_on = [ helm_release.argocd, helm_release.aws-lbc, kubectl_manifest.gateway_api_crds, kubectl_manifest.monitoring_ns ]
  yaml_body = yamlencode({
    apiVersion = "argoproj.io/v1alpha1"
    kind       = "Application"
    metadata = {
      name      = "prometheus-app-${data.terraform_remote_state.infra.outputs.env}-tf"
      namespace = "argocd"
      annotations = {
        "argocd.argoproj.io/sync-wave" = "50"
      }
      finalizers = [ "resources-finalizer.argocd.argoproj.io" ]
    }
    spec = {
      project = "default"
      source = {
        repoURL        = "https://prometheus-community.github.io/helm-charts"
        chart          = "kube-prometheus-stack"
        targetRevision = "92.3.0"
      }
      destination = {
        namespace = "monitoring"
        name      = "in-cluster"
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
  wait = true
  wait_for_rollout = true
}

# resource "local_file" "prometheus-helm-operator-app" {
#   filename = "${var.argocd-dir}/platform/50-prometheus-app-${data.terraform_remote_state.infra.outputs.env}.app.yaml"
#   content = yamlencode({
#     apiVersion = "argoproj.io/v1alpha1"
#     kind       = "Application"
#     metadata = {
#       name      = "prometheus-app-${data.terraform_remote_state.infra.outputs.env}-tf"
#       namespace = "argocd"
#       annotations = {
#         "argocd.argoproj.io/sync-wave" = "50"
#       }
#       finalizers = [ "resources-finalizer.argocd.argoproj.io" ]
#     }
#     spec = {
#       project = "default"
#       source = {
#         repoURL        = "https://prometheus-community.github.io/helm-charts"
#         chart          = "kube-prometheus-stack"
#         targetRevision = "92.3.0"
#       }
#       destination = {
#         namespace = "monitoring"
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


#############################################################################
resource "kubectl_manifest" "prometheus-ui-targetGroupConfiguration" {
  depends_on = [ helm_release.aws-lbc, kubectl_manifest.gateway_api_crds, kubectl_manifest.monitoring_ns ]
  yaml_body = yamlencode({
    apiVersion = "gateway.k8s.aws/v1beta1"
    kind       = "TargetGroupConfiguration"
    metadata = {
      name        = "prometheus-tgc"
      namespace   = "monitoring"
      annotations = { "argocd.argoproj.io/sync-wave" = "51" }
    }
    spec = {
      targetReference = { name = "prometheus-app-${data.terraform_remote_state.infra.outputs.env}-tf-grafana" }
      defaultConfiguration = {
        targetType        = "ip"
        healthCheckConfig = { healthCheckPath = "/healthz" }
      }
    }
  })
}

# resource "local_file" "prometheus-ui-targetGroupConfiguration" {
#   filename = "${var.argocd-dir}/platform/51-prometheus-tgc.yaml"
#   content = yamlencode({

#     apiVersion = "gateway.k8s.aws/v1beta1"
#     kind       = "TargetGroupConfiguration"
#     metadata = {
#       name        = "prometheus-tgc"
#       namespace   = "monitoring"
#       annotations = { "argocd.argoproj.io/sync-wave" = "51" }

#     }
#     spec = {
#       targetReference = { name = "prometheus-app-${data.terraform_remote_state.infra.outputs.env}-tf-grafana" }
#       defaultConfiguration = {
#         targetType        = "ip"
#         healthCheckConfig = { healthCheckPath = "/healthz" }
#       }
#     }
#   })
# }

#############################################################################
resource "kubectl_manifest" "prometheus-HTTPRoute" {
  depends_on = [ helm_release.aws-lbc, kubectl_manifest.gateway_api_crds, kubectl_manifest.monitoring_ns ]
  wait = true
  wait_for_rollout = true 
  yaml_body = yamlencode({
    apiVersion = "gateway.networking.k8s.io/v1"
    kind       = "HTTPRoute"
    metadata = {
      name        = "grafana-${data.terraform_remote_state.infra.outputs.env}"
      annotations = { "argocd.argoproj.io/sync-wave" = "52" }
      namespace = "monitoring"
    }
    spec = {
      hostnames = ["grafana.${data.terraform_remote_state.infra.outputs.hosted_zone_name}"]
      parentRefs = [
        {
          group = "gateway.networking.k8s.io"
          kind  = "Gateway"
          name  = "public-gw",
        namespace = "kube-system" }
      ]
      rules = [
        {
          matches = [{ path = { type = "PathPrefix", value = "/" } }]
          backendRefs = [{
            name   = "prometheus-app-${data.terraform_remote_state.infra.outputs.env}-tf-grafana"
            port   = 80
            group  = ""
            kind   = "Service"
            weight = 1
          }]
        }
      ]
    }
  })
}

# resource "local_file" "prometheus-HTTPRoute" {
#   filename = "${var.argocd-dir}/platform/52-grafana-httproute.yaml"
#   content = yamlencode({

#     apiVersion = "gateway.networking.k8s.io/v1"
#     kind       = "HTTPRoute"
#     metadata = {
#       name        = "grafana-${data.terraform_remote_state.infra.outputs.env}"
#       annotations = { "argocd.argoproj.io/sync-wave" = "52" }
#       namespace = "monitoring"
#     }
#     spec = {
#       hostnames = ["grafana.${data.terraform_remote_state.infra.outputs.hosted_zone_name}"]
#       parentRefs = [
#         {
#           group = "gateway.networking.k8s.io"
#           kind  = "Gateway"
#           name  = "public-gw",
#         namespace = "kube-system" }
#       ]
#       rules = [
#         {
#           matches = [{ path = { type = "PathPrefix", value = "/" } }]
#           backendRefs = [{
#             name   = "prometheus-app-${data.terraform_remote_state.infra.outputs.env}-tf-grafana"
#             port   = 80
#             group  = ""
#             kind   = "Service"
#             weight = 1
#           }]
#         }
#       ]
#     }
#   })
# }
