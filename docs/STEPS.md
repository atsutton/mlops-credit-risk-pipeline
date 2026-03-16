# Deployment Guide

---

## Part 1 — Using the Scripts

The fastest way to run this project is with the two automation scripts at the project root. They handle every step end-to-end, skip work that has already been done, and are safe to re-run.

### Prerequisites

| Tool | Version | Install |
|---|---|---|
| AWS CLI | v2 | [docs.aws.amazon.com/cli](https://docs.aws.amazon.com/cli/latest/userguide/install-cliv2.html) |
| Terraform | >= 1.5.0 | [terraform.io/downloads](https://www.terraform.io/downloads) |
| kubectl | any recent | [kubernetes.io/docs](https://kubernetes.io/docs/tasks/tools/) |
| Docker | any recent | [docs.docker.com/get-docker](https://docs.docker.com/get-docker/) |
| Python | 3.9+ | system or pyenv |

You also need an AWS account with admin-level IAM permissions and a configured CLI profile:

```bash
aws configure --profile YOUR_AWS_PROFILE
# Enter: Access Key ID, Secret Access Key, region (us-east-1), output format (json)

aws sts get-caller-identity --profile YOUR_AWS_PROFILE
```

### Step 1: Configure

Edit `config.sh` at the project root and fill in your values:

```bash
ACCOUNT_ID=YOUR_ACCOUNT_ID    # 12-digit AWS account ID
BUCKET=YOUR_BUCKET_NAME       # globally unique — will be created if it doesn't exist
REGION=us-east-1
PROFILE=YOUR_AWS_PROFILE
```

### Step 2: Get the Dataset

The script handles this automatically if you have Kaggle credentials configured. Create a Kaggle API token at [kaggle.com/settings](https://www.kaggle.com/settings) → **Create New Token**, then:

```bash
mkdir -p ~/.kaggle
mv ~/Downloads/kaggle.json ~/.kaggle/kaggle.json
chmod 600 ~/.kaggle/kaggle.json
```

`standup.sh` will detect the credentials and download the dataset directly from Kaggle, then upload it to S3. No further action needed.

**No Kaggle account?** Download `accepted_2007_to_2018Q4.csv` manually from [the dataset page](https://www.kaggle.com/datasets/wordsforthewise/lending-club) and place it at `data/accepted_2007_to_2018Q4.csv`. The script will upload it to S3 on the next run.

After the first successful standup, the file lives in S3 and the local copy is no longer needed.

### Step 3: Stand Up

```bash
./standup.sh
```

This takes **25–35 minutes** end-to-end (EKS provisioning is the slowest step at ~15 minutes). All output is shown in the terminal and also written to `standup.log`.

What the script does automatically:

1. Verifies AWS credentials
2. Creates the S3 bucket (if needed) and enables versioning
3. Uploads training data to S3 (if not already there)
4. Creates a Python virtual environment in `model/.dev` and installs dependencies
5. Runs `terraform apply` to provision VPC, EKS, SageMaker, ECR, and IAM roles
6. Configures `kubectl` to point at the new EKS cluster
7. Builds the inference Docker image and pushes it to ECR
8. Submits the SageMaker training job (if no model artifact exists in S3)
9. Updates `k8s/model-deployment.yaml` with the resolved ECR URL and model S3 path
10. Deploys the inference server to EKS and waits for pods to be ready
11. Waits for the AWS load balancer to provision and prints the endpoint URL

When it finishes, you will see:

```
=========================================================
 Standup complete
=========================================================

 Load balancer: http://HOSTNAME.us-east-1.elb.amazonaws.com

 Health check:
   curl http://HOSTNAME.us-east-1.elb.amazonaws.com/health

 Prediction:
   curl -X POST http://HOSTNAME.us-east-1.elb.amazonaws.com/predict \
     -H 'Content-Type: application/json' \
     -d '{"loan_amnt":20000,"annual_inc":55000,...}'
```

### Step 4: Test the Endpoint

```bash
# Should return {"status": "healthy"}
curl http://LOAD_BALANCER_HOSTNAME/health

# Should return a default_probability and risk_label
curl -X POST http://LOAD_BALANCER_HOSTNAME/predict \
  -H "Content-Type: application/json" \
  -d '{
    "loan_amnt": 20000,
    "annual_inc": 55000,
    "dti": 28.5,
    "delinq_2yrs": 1,
    "inq_last_6mths": 3,
    "open_acc": 8,
    "pub_rec": 0,
    "revol_util": 72.4,
    "total_acc": 18,
    "credit_age_months": 84
  }'
```

Expected response:

```json
{
  "default_probability": 0.4821,
  "risk_label": "MEDIUM",
  "model_version": "1.0.0"
}
```

### Step 5: Tear Down

> **Cost warning:** The EKS control plane costs $0.10/hr. Always tear down when you are done.

```bash
./teardown.sh
```

This removes all Kubernetes resources, then runs `terraform destroy`. All output is written to `teardown.log`.

The S3 bucket is **not** deleted by the script — it preserves your Terraform state, training data, and model artifacts so you can resume cheaply. The script prints the command to delete it manually if you want a full clean slate.

### Resuming After Teardown

If you have torn down and want to stand up again:

- If the S3 bucket and its contents are intact, simply re-run `./standup.sh`. It will detect existing training data and model artifacts in S3 and skip those steps.
- If you deleted S3, you will need to re-place the CSV in `data/` so standup.sh can re-upload it, and the model will be retrained from scratch.

---

## Part 2 — Manual Walkthrough

This section covers every step the scripts perform, in order. Use it to understand what is happening under the hood or to run steps individually for debugging.

> In all commands below, replace `YOUR_ACCOUNT_ID` and `YOUR_BUCKET_NAME` with the values from your `config.sh`.

---

### Phase 1 — AWS & Terraform Foundation

#### Step 1: Configure AWS CLI

```bash
aws configure --profile YOUR_AWS_PROFILE
# Enter: Access Key ID, Secret Access Key, region (us-east-1), output format (json)

aws sts get-caller-identity --profile YOUR_AWS_PROFILE
```

#### Step 2: Create S3 Bucket

```bash
aws s3 mb s3://YOUR_BUCKET_NAME --region us-east-1 --profile YOUR_AWS_PROFILE

aws s3api put-bucket-versioning \
  --bucket YOUR_BUCKET_NAME \
  --versioning-configuration Status=Enabled \
  --profile YOUR_AWS_PROFILE
```

#### Step 3: Update Placeholder Values

Replace `YOUR_BUCKET_NAME` in `terraform/backend.tf` and `terraform/variables.tf`. Replace `YOUR_ACCOUNT_ID` in `model/trigger_training_job.py`. Both of these are handled automatically when using `standup.sh` with a properly configured `config.sh`.

#### Step 4: Download and Upload the Dataset

Place `accepted_2007_to_2018Q4.csv` in `data/`, then upload:

```bash
aws s3 cp data/accepted_2007_to_2018Q4.csv \
  s3://YOUR_BUCKET_NAME/data/train/accepted_2007_to_2018Q4.csv \
  --profile YOUR_AWS_PROFILE
```

---

### Phase 2 — Deploy Infrastructure with Terraform

#### Step 5: Initialize and Apply Terraform

```bash
cd terraform

terraform init
terraform plan   # review every resource before applying
terraform apply  # type 'yes' when prompted (~10-15 minutes)

terraform output
```

#### Step 6: Connect kubectl to the Cluster

```bash
aws eks update-kubeconfig \
  --region us-east-1 \
  --name mlops-credit-risk-cluster \
  --profile YOUR_AWS_PROFILE

kubectl get nodes
kubectl get pods -n kube-system
```

---

### Phase 3 — Train the Model with SageMaker

#### Step 7: Submit the Training Job

```bash
cd model
# Activate the virtual environment first
source .dev/bin/activate
python trigger_training_job.py
```

The XGBoost training job takes approximately 10–20 minutes. When complete, the model artifact (`.tar.gz`) will be in `s3://YOUR_BUCKET_NAME/model-artifacts/`.

#### Step 8: Verify the Model Artifact

```bash
aws s3 ls s3://YOUR_BUCKET_NAME/model-artifacts/ --recursive --profile YOUR_AWS_PROFILE
# Look for a path ending in /output/model.tar.gz
```

---

### Phase 3.5 — Build and Push the Inference Container

#### Step 8b: Get the ECR Repository URL

```bash
cd terraform
terraform output ecr_repository_url
# Example: YOUR_ACCOUNT_ID.dkr.ecr.us-east-1.amazonaws.com/mlops-credit-risk
```

#### Step 8c: Build and Push the Docker Image

```bash
cd ../model

aws ecr get-login-password --region us-east-1 --profile YOUR_AWS_PROFILE \
  | docker login --username AWS --password-stdin \
    YOUR_ACCOUNT_ID.dkr.ecr.us-east-1.amazonaws.com

docker build -t mlops-credit-risk .

docker tag mlops-credit-risk:latest \
  YOUR_ACCOUNT_ID.dkr.ecr.us-east-1.amazonaws.com/mlops-credit-risk:latest

docker push \
  YOUR_ACCOUNT_ID.dkr.ecr.us-east-1.amazonaws.com/mlops-credit-risk:latest
```

#### Step 8d: Update k8s/model-deployment.yaml

The `standup.sh` script does this automatically. To do it manually, edit `k8s/model-deployment.yaml` and set:

- `image:` to your ECR image URL
- `MODEL_S3_URI` to the full S3 path of your `model.tar.gz`

---

### Phase 4 — Deploy Inference Server to EKS

#### Step 9: Deploy to Kubernetes

```bash
cd ..
kubectl apply -f k8s/model-deployment.yaml

kubectl get pods -w   # watch pods start (Ctrl+C to stop)
kubectl get pods      # confirm both pods reach Running status
```

#### Step 10: Test the Endpoint

```bash
kubectl get service credit-risk-scorer-service
# Note the EXTERNAL-IP — it takes ~2 minutes to provision

curl http://LOAD_BALANCER_HOSTNAME/health

curl -X POST http://LOAD_BALANCER_HOSTNAME/predict \
  -H "Content-Type: application/json" \
  -d '{
    "loan_amnt": 20000,
    "annual_inc": 55000,
    "dti": 28.5,
    "delinq_2yrs": 1,
    "inq_last_6mths": 3,
    "open_acc": 8,
    "pub_rec": 0,
    "revol_util": 72.4,
    "total_acc": 18,
    "credit_age_months": 84
  }'
```

---

### Phase 5 — Teardown

> **Cost warning:** The EKS control plane costs $0.10/hr. Destroy all resources when done.

```bash
kubectl delete -f k8s/model-deployment.yaml

cd terraform
terraform destroy   # type 'yes' when prompted

aws eks list-clusters --region us-east-1 --profile YOUR_AWS_PROFILE
aws sagemaker list-notebook-instances --region us-east-1 --profile YOUR_AWS_PROFILE
```

The S3 bucket is not destroyed by `terraform destroy`. To delete it entirely:

```bash
aws s3 rb s3://YOUR_BUCKET_NAME --force --profile YOUR_AWS_PROFILE
```

> **WARNING:** This permanently deletes all state files, training data, and model artifacts.
