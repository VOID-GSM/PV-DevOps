terraform {
  required_version = ">= 1.15"
  required_providers {
    aws     = { source = "hashicorp/aws", version = "~> 6.23" }
    archive = { source = "hashicorp/archive", version = "~> 2.7" }
    random  = { source = "hashicorp/random", version = "~> 3.7" }
  }

  backend "s3" {
    bucket       = "pv-tfstate-959589243103"
    key          = "pv/terraform.tfstate"
    region       = "ap-northeast-2"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region              = local.region
  allowed_account_ids = ["959589243103"]

  default_tags {
    tags = {
      Project   = local.project
      ManagedBy = "terraform"
    }
  }
}
