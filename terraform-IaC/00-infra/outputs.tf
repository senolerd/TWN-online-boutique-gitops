output "env" {
  value = var.environment
}

output "region" {
  value = var.region
}

output "vpc_id" {
  value = module.vpc.vpc_id
}

output "vpc_name" {
  value = module.vpc.vpc_name
}

output "eks_cluster_name" {
  value = module.eks.eks_cluster_name
}

output "eks_cluster_endpoint" {
  value = module.eks.eks_cluster_endpoint
}

output "eks_cluster_ca_data" {
  value = module.eks.eks_cluster_ca_data
}

output "eks_cluster_region" {
  value = module.eks.eks_cluster_region
}

output "hosted_zone_name" {
  value = var.hosted_zone_name
}

output "repo_url" {
  value = module.eks.repo_url
}

output "repo_path" {
  value = module.eks.repo_path
}

output "repo_revision" {
  value = var.repo_revision
}
