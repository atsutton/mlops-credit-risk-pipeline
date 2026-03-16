#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=config.sh
source "$SCRIPT_DIR/config.sh"

LOG_FILE="$SCRIPT_DIR/teardown.log"

# Tee all output (stdout + stderr) to log file, overwriting on each run
exec > >(tee "$LOG_FILE") 2>&1

log() { echo ""; echo "==> $*"; }
ok()  { echo "    [ok] $*"; }
info(){ echo "    $*"; }

# ── Step 1: Remove Kubernetes resources ───────────────────────────────────────
log "Checking EKS cluster..."
if aws eks describe-cluster \
     --name "$CLUSTER_NAME" \
     --region "$REGION" \
     --profile "$PROFILE" &>/dev/null; then
  info "Cluster found — updating kubeconfig..."
  aws eks update-kubeconfig \
    --region "$REGION" \
    --name "$CLUSTER_NAME" \
    --profile "$PROFILE"
  info "Deleting Kubernetes resources..."
  kubectl delete deployment credit-risk-scorer --ignore-not-found
  kubectl delete service credit-risk-scorer-service --ignore-not-found
  ok "Kubernetes resources removed."
else
  info "EKS cluster not found — skipping kubectl step."
fi

# ── Step 2: Terraform destroy ─────────────────────────────────────────────────
log "Destroying Terraform infrastructure..."
cd "$SCRIPT_DIR/terraform"

TF_BACKEND_ARGS=(-backend-config="bucket=$BUCKET" -backend-config="region=$REGION")
TF_VAR_ARGS=(-var "s3_bucket_name=$BUCKET" -var "aws_region=$REGION" -var "aws_profile=$PROFILE")

terraform init -input=false -reconfigure "${TF_BACKEND_ARGS[@]}"

# Import any resources that exist in AWS but are missing from Terraform state
# before destroying, so terraform destroy removes them instead of leaving
# orphaned resources that would break the next standup.
import_if_missing() {
  local address="$1"
  local id="$2"
  if ! terraform state list 2>/dev/null | grep -qx "$address"; then
    info "Importing orphaned resource before destroy: $address"
    terraform import -input=false "${TF_VAR_ARGS[@]}" "$address" "$id" 2>&1 || true
  fi
}

import_if_missing "aws_iam_role.sagemaker_execution" \
  "${PROJECT}-sagemaker-execution-role"
import_if_missing "aws_iam_role_policy_attachment.sagemaker_full_access" \
  "${PROJECT}-sagemaker-execution-role/arn:aws:iam::aws:policy/AmazonSageMakerFullAccess"
import_if_missing "aws_iam_role_policy.sagemaker_s3_access" \
  "${PROJECT}-sagemaker-execution-role:${PROJECT}-sagemaker-s3-policy"
import_if_missing "aws_sagemaker_notebook_instance.main" \
  "${PROJECT}-notebook"

terraform destroy -auto-approve -input=false "${TF_VAR_ARGS[@]}"
ok "All Terraform-managed resources destroyed."
cd "$SCRIPT_DIR"

# ── Done ───────────────────────────────────────────────────────────────────────
echo ""
echo "========================================================="
echo " Teardown complete"
echo "========================================================="
echo ""
echo " The S3 bucket and its contents were NOT deleted."
echo " This preserves:"
echo "   - Terraform state files"
echo "   - Training data (accepted_2007_to_2018Q4.csv)"
echo "   - Model artifacts"
echo ""
echo " To permanently delete all S3 contents and remove the bucket, run:"
echo ""
echo "   aws s3 rb s3://$BUCKET --force --profile $PROFILE"
echo ""
echo " WARNING: This is irreversible. You will need to re-upload the"
echo " LendingClub dataset and retrain the model to stand the project up again."
echo ""
