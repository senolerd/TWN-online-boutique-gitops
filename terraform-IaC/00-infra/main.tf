# Update terraform.tfvars for new deployment environment 

module "vpc" {
  source              = "./modules/vpc"
  project_name        = var.project_name
  region              = var.region
  environment         = var.environment
  subnets             = var.subnets
  vpc_cidr            = var.vpc_cidr
}

module "eks" {
  depends_on                 = [module.vpc]
  source                     = "./modules/eks"
  project_name               = var.project_name
  environment                = var.environment
  region                     = var.region
  private_subnets            = module.vpc.private_subnets
  instance_types             = var.instance_types
  hosted_zone_name           = var.hosted_zone_name
}

resource "terraform_data" "gat_kubeconfig" {
  depends_on = [ module.eks ]
  provisioner "local-exec" {
    command     = "aws eks update-kubeconfig --region ${module.eks.eks_cluster_region} --name ${module.eks.eks_cluster_name} --kubeconfig eks-kubeconfig "
    working_dir = "${path.module}/../../"
  }
}