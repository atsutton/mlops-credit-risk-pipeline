variable "aws_region" {
  description = "AWS region for all resources"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Prefix for all resource names"
  type        = string
  default     = "mlops-credit-risk"
}

variable "environment" {
  description = "Deployment environment"
  type        = string
  default     = "dev"
}

variable "aws_profile" {
  description = "AWS CLI named profile"
  type        = string
  default     = ""
}

variable "s3_bucket_name" {
  description = "S3 bucket for model artifacts and data"
  type        = string
}

variable "eks_cluster_version" {
  description = "Kubernetes version for EKS"
  type        = string
  default     = "1.29"
}

variable "eks_node_instance_type" {
  description = "EC2 instance type for EKS worker nodes"
  type        = string
  default     = "t3.medium"
}

variable "eks_desired_node_count" {
  type    = number
  default = 2
}

variable "eks_min_node_count" {
  type    = number
  default = 1
}

variable "eks_max_node_count" {
  type    = number
  default = 3
}
