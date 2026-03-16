terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  backend "s3" {
    # bucket and region cannot use variables — they are passed at init time:
    #   terraform init -backend-config="bucket=YOUR_BUCKET" -backend-config="region=us-east-1"
    # standup.sh and teardown.sh do this automatically from config.sh.
    key     = "state/terraform.tfstate"
    encrypt = true
  }
}

provider "aws" {
  region  = var.aws_region
  profile = var.aws_profile
}
