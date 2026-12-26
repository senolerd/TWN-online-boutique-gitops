variable "argocd-dir" {
  description = "ArgoCD apps yaml file landing directory created at platform module"
  type = string
}

# repoURL        = "https://github.com/senolerd/TWN-online-boutique-gitops.git"
# path           = "online-boutique-chart"
# targetRevision = "move_helm_to_jenkins"


variable "repourl" {
  type = string
  description = "Git Repo address for helm chart"
}

variable "repopath" {
  type = string
  description = "Git Repo path at the address of repourl for helm chart"
}

variable "reporevision" {
  type = string
  description = "Git Repo branch at the address of repourl for helm chart"
}