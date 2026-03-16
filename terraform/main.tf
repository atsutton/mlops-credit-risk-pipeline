# This file serves as the root module entry point.
# All resources are defined in their respective files:
#   vpc.tf        - VPC, subnets, IGW, NAT Gateway, route tables
#   iam.tf        - IAM roles and policies for EKS and SageMaker
#   eks.tf        - EKS cluster and managed node group
#   sagemaker.tf  - SageMaker notebook instance
#   outputs.tf    - Output values
#   variables.tf  - Input variable declarations
#   backend.tf    - Terraform backend and provider configuration
