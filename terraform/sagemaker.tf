resource "aws_sagemaker_notebook_instance" "main" {
  name          = "${var.project_name}-notebook"
  role_arn      = aws_iam_role.sagemaker_execution.arn
  instance_type = "ml.t3.medium"
  volume_size   = 20

  direct_internet_access = "Enabled"

  tags = {
    Name        = "${var.project_name}-notebook"
    Environment = var.environment
  }
}
