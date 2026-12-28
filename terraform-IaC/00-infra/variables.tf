variable "project_name" { type = string }
variable "region" { type = string }
variable "vpc_cidr" { type = string }

variable "environment" {
  description = "dev or prod"
  type = string
  default = "prod"
}

variable "subnets" {
  type = map(object({
    cidr      = string
    az        = string
    is_public = bool
  }))
}

variable "instance_types" { 
  description = "List of map image types that can be used by nodegroup creation"
  type = map(list(string))
}

variable "hosted_zone_name" {
  description = "Domain name that hosted from AWS account holder"
  type = string
  default = "did-you-forgot-to-change-me.com"
}

// Those variables below are for 10-bootstrap layer. I put them here for practicality purpose.
variable "repo_url" {
  type = string
  description = "Git Repo address for helm chart"
}

variable "chart_name" {
  type = string
  description = "Chart directory path for helm chart"
}

variable "repo_revision" {
  type = string
  description = "Git Repo branch at the address of repourl for helm chart"
}
