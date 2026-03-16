#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=config.sh
source "$SCRIPT_DIR/config.sh"

VENV_DIR="$SCRIPT_DIR/model/.dev"
ECR_BASE="$ACCOUNT_ID.dkr.ecr.$REGION.amazonaws.com"
LOG_FILE="$SCRIPT_DIR/standup.log"

# Tee all output (stdout + stderr) to log file, overwriting on each run
exec > >(tee "$LOG_FILE") 2>&1

log() { echo ""; echo "==> $*"; }
ok()  { echo "    [ok] $*"; }
info(){ echo "    $*"; }

# ── Step 1: Verify AWS credentials ────────────────────────────────────────────
log "Verifying AWS credentials..."
aws sts get-caller-identity --profile "$PROFILE" --output table \
  || { echo "ERROR: AWS credentials not configured. Run: aws configure --profile $PROFILE" >&2; exit 1; }
ok "Credentials valid."

# ── Step 2: Ensure S3 bucket exists ───────────────────────────────────────────
log "Checking S3 bucket: $BUCKET"
if ! aws s3 ls "s3://$BUCKET" --profile "$PROFILE" &>/dev/null; then
  info "Bucket not found — creating..."
  aws s3 mb "s3://$BUCKET" --region "$REGION" --profile "$PROFILE"
  aws s3api put-bucket-versioning \
    --bucket "$BUCKET" \
    --versioning-configuration Status=Enabled \
    --profile "$PROFILE"
  ok "Bucket created with versioning enabled."
else
  ok "Bucket exists."
fi

# ── Step 3: Python virtual environment ────────────────────────────────────────
log "Checking Python virtual environment..."
if [ ! -d "$VENV_DIR" ]; then
  info "Creating virtual environment at model/.dev ..."
  python3 -m venv "$VENV_DIR"
fi

if ! "$VENV_DIR/bin/python" -c "import fastapi, xgboost, boto3" 2>/dev/null; then
  info "Installing Python dependencies..."
  "$VENV_DIR/bin/pip" install --quiet --upgrade pip
  "$VENV_DIR/bin/pip" install --quiet -r "$SCRIPT_DIR/model/requirements.txt"
  ok "Dependencies installed."
else
  ok "Python environment ready."
fi

if ! "$VENV_DIR/bin/python" -c "import kaggle" 2>/dev/null; then
  "$VENV_DIR/bin/pip" install --quiet kaggle
fi

# ── Step 4: Verify training data is in S3 (upload or download as needed) ───────
TRAIN_KEY="data/train/accepted_2007_to_2018Q4.csv"
LOCAL_CSV="$SCRIPT_DIR/data/accepted_2007_to_2018Q4.csv"
log "Checking training data..."
if aws s3 ls "s3://$BUCKET/$TRAIN_KEY" --profile "$PROFILE" &>/dev/null; then
  ok "Training data found in S3."
elif [ -f "$LOCAL_CSV" ]; then
  info "Uploading data/accepted_2007_to_2018Q4.csv to S3..."
  aws s3 cp "$LOCAL_CSV" "s3://$BUCKET/$TRAIN_KEY" --profile "$PROFILE"
  ok "Training data uploaded."
elif [ -f "${HOME}/.kaggle/kaggle.json" ]; then
  info "Downloading dataset from Kaggle (this may take a few minutes)..."
  mkdir -p "$SCRIPT_DIR/data"
  "$VENV_DIR/bin/kaggle" datasets download \
    wordsforthewise/lending-club \
    --file accepted_2007_to_2018Q4.csv \
    --path "$SCRIPT_DIR/data" \
    --unzip
  info "Uploading to S3..."
  aws s3 cp "$LOCAL_CSV" "s3://$BUCKET/$TRAIN_KEY" --profile "$PROFILE"
  ok "Training data downloaded from Kaggle and uploaded to S3."
else
  echo "" >&2
  echo "ERROR: Training data not found in S3 or locally, and no Kaggle credentials found." >&2
  echo "" >&2
  echo "To enable automatic download, create a Kaggle API token:" >&2
  echo "  1. Go to https://www.kaggle.com/settings and click 'Create New Token'" >&2
  echo "  2. Save kaggle.json to ~/.kaggle/kaggle.json" >&2
  echo "  3. chmod 600 ~/.kaggle/kaggle.json" >&2
  echo "  4. Re-run standup.sh" >&2
  echo "" >&2
  echo "Or download manually from Kaggle and place at: data/accepted_2007_to_2018Q4.csv" >&2
  exit 1
fi

# ── Step 5: Terraform init + apply ────────────────────────────────────────────
log "Deploying infrastructure with Terraform..."
cd "$SCRIPT_DIR/terraform"

TF_BACKEND_ARGS=(-backend-config="bucket=$BUCKET" -backend-config="region=$REGION")
TF_VAR_ARGS=(-var "s3_bucket_name=$BUCKET" -var "aws_region=$REGION" -var "aws_profile=$PROFILE")

terraform init -input=false -reconfigure "${TF_BACKEND_ARGS[@]}"

# Import any resources that exist in AWS but are missing from Terraform state.
# This handles the case where a previous partial teardown left orphaned resources.
# If import fails (resource doesn't exist in AWS), we ignore the error and let
# terraform apply create it.
import_if_missing() {
  local address="$1"
  local id="$2"
  if ! terraform state list 2>/dev/null | grep -qx "$address"; then
    info "Importing orphaned resource: $address"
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

terraform apply -auto-approve -input=false "${TF_VAR_ARGS[@]}"
ECR_REPO_URL=$(terraform output -raw ecr_repository_url)
ok "Infrastructure deployed."
info "ECR repository: $ECR_REPO_URL"
cd "$SCRIPT_DIR"

# ── Step 6: Update kubeconfig ─────────────────────────────────────────────────
log "Connecting kubectl to EKS cluster..."
aws eks update-kubeconfig \
  --region "$REGION" \
  --name "$CLUSTER_NAME" \
  --profile "$PROFILE"
ok "kubectl configured."

# ── Step 7: Build and push Docker image ───────────────────────────────────────
log "Checking ECR for existing Docker image..."
IMAGE_EXISTS=$(aws ecr describe-images \
  --repository-name "$PROJECT" \
  --region "$REGION" \
  --profile "$PROFILE" \
  --query 'imageDetails[?contains(imageTags, `latest`)].imageTags[0]' \
  --output text 2>/dev/null || true)

if [ -z "$IMAGE_EXISTS" ] || [ "$IMAGE_EXISTS" = "None" ]; then
  info "Image not found in ECR — building and pushing..."
  aws ecr get-login-password --region "$REGION" --profile "$PROFILE" \
    | docker login --username AWS --password-stdin "$ECR_BASE"
  cd "$SCRIPT_DIR/model"
  docker build -t "$PROJECT" .
  docker tag "$PROJECT:latest" "$ECR_REPO_URL:latest"
  docker push "$ECR_REPO_URL:latest"
  cd "$SCRIPT_DIR"
  ok "Docker image pushed to ECR."
else
  ok "Docker image already in ECR — skipping build."
fi

# ── Step 8: Train model if no artifact exists ─────────────────────────────────
log "Checking for model artifact in S3..."
MODEL_KEY=$(aws s3 ls "s3://$BUCKET/model-artifacts/" --recursive --profile "$PROFILE" \
  | awk '{print $4}' | grep '/output/model\.tar\.gz' | head -1 || true)

if [ -z "$MODEL_KEY" ]; then
  info "No model artifact found — submitting training job (~10-20 minutes)..."
  cd "$SCRIPT_DIR/model"
  MLOPS_BUCKET="$BUCKET" MLOPS_REGION="$REGION" "$VENV_DIR/bin/python" trigger_training_job.py
  cd "$SCRIPT_DIR"

  MODEL_KEY=$(aws s3 ls "s3://$BUCKET/model-artifacts/" --recursive --profile "$PROFILE" \
    | awk '{print $4}' | grep '/output/model\.tar\.gz' | head -1)
fi

MODEL_S3_URI="s3://$BUCKET/$MODEL_KEY"
ok "Model artifact: $MODEL_S3_URI"

# ── Step 9: Generate k8s manifest and deploy ──────────────────────────────────
log "Deploying to EKS..."
# Substitute runtime values into the template without modifying the committed file.
DEPLOY_MANIFEST=$(mktemp /tmp/model-deployment-XXXXXX.yaml)
sed \
  -e "s|YOUR_ACCOUNT_ID|$ACCOUNT_ID|g" \
  -e "s|YOUR_REGION|$REGION|g" \
  -e "s|YOUR_MODEL_S3_URI|$MODEL_S3_URI|" \
  "$SCRIPT_DIR/k8s/model-deployment.yaml" > "$DEPLOY_MANIFEST"
kubectl apply -f "$DEPLOY_MANIFEST"
rm -f "$DEPLOY_MANIFEST"
info "Waiting for pods to be ready (timeout: 5 minutes)..."
kubectl rollout status deployment/credit-risk-scorer --timeout=300s
ok "Pods are running."

# ── Step 11: Get load balancer URL ────────────────────────────────────────────
log "Waiting for load balancer to provision (timeout: 3 minutes)..."
LB_HOSTNAME=""
for i in $(seq 1 18); do
  LB_HOSTNAME=$(kubectl get service credit-risk-scorer-service \
    -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null || true)
  [ -n "$LB_HOSTNAME" ] && break
  info "  attempt $i/18 — waiting 10s..."
  sleep 10
done

echo ""
echo "========================================================="
echo " Standup complete"
echo "========================================================="
if [ -n "$LB_HOSTNAME" ]; then
  echo ""
  echo " Load balancer: http://$LB_HOSTNAME"
  echo ""
  echo " Health check:"
  echo "   curl http://$LB_HOSTNAME/health"
  echo ""
  echo " Prediction:"
  echo "   curl -X POST http://$LB_HOSTNAME/predict \\"
  echo "     -H 'Content-Type: application/json' \\"
  echo "     -d '{\"loan_amnt\":20000,\"annual_inc\":55000,\"dti\":28.5,\"delinq_2yrs\":1,"
  echo "          \"inq_last_6mths\":3,\"open_acc\":8,\"pub_rec\":0,\"revol_util\":72.4,"
  echo "          \"total_acc\":18,\"credit_age_months\":84}'"
else
  echo ""
  echo " Load balancer not yet provisioned. Check status with:"
  echo "   kubectl get service credit-risk-scorer-service"
fi
echo ""
