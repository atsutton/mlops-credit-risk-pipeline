#!/usr/bin/env bash
# ── Project Configuration ─────────────────────────────────────────────────────
# Edit these values before running standup.sh or teardown.sh.
#
# ACCOUNT_ID    Your 12-digit AWS account ID.
#               Find it with: aws sts get-caller-identity --profile YOUR_PROFILE
#
# BUCKET        A globally unique S3 bucket name. standup.sh creates it
#               automatically if it does not already exist.
#
# REGION        AWS region for all resources. Defaults to us-east-1.
#
# PROFILE       AWS CLI named profile (from ~/.aws/credentials).
#               Run `aws configure --profile YOUR_PROFILE` to create one.
#
# PROJECT       Prefix applied to all named AWS resources and the ECR repo.
#               Only change this if you want to rename the entire project.
#
# CLUSTER_NAME  EKS cluster name — must match the name in terraform/eks.tf.

ACCOUNT_ID=YOUR_ACCOUNT_ID
BUCKET=YOUR_BUCKET_NAME
REGION=us-east-1
PROFILE=YOUR_AWS_PROFILE
PROJECT=mlops-credit-risk
CLUSTER_NAME=mlops-credit-risk-cluster
