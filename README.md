# MLOps Credit Risk Pipeline

## Overview

A production-grade MLOps pipeline for credit risk assessment. Automates model training on Amazon SageMaker and serves real-time predictions through a FastAPI inference server running on Amazon EKS, with all infrastructure managed as code using Terraform.

**Business Use Case:** Predictive lending for Fintech. The model scores loan applications for default probability, enabling automated credit decisions at scale.

**Dataset:** [LendingClub / Credit Risk](https://www.kaggle.com/datasets/wordsforthewise/lending-club) — ~1.3M accepted loan records (2007–2018) after filtering.

---

## Quick Start

**Prerequisites:** AWS CLI v2, Terraform >= 1.5, kubectl, Docker, Python 3.9+, an AWS account with admin-level IAM permissions

```bash
# 1. Configure — edit config.sh and set your AWS account ID, bucket name, and CLI profile
vim config.sh

# 2. Download the LendingClub dataset from Kaggle and place it here:
#    data/accepted_2007_to_2018Q4.csv

# 3. Stand up everything (~25-35 minutes)
./standup.sh

# 4. Tear down when finished to avoid ongoing AWS charges (~$0.10/hr for EKS)
./teardown.sh
```

`standup.sh` provisions all infrastructure, trains the model, builds the container, deploys to EKS, and prints the endpoint URL when ready. It is idempotent — safe to re-run, and skips steps already completed.

See [docs/STEPS.md](docs/STEPS.md) for a full walkthrough: what the scripts do step-by-step, how to run each phase manually, and how to resume after teardown.

---

## Architecture

```
┌─────────────────────────────────────────────────────────────────┐
│                         AWS Account                             │
│                                                                 │
│   ┌─────────────────────────────────────────────────────────┐   │
│   │                   VPC (10.0.0.0/16)                     │   │
│   │                                                         │   │
│   │  ┌──────────────────┐    ┌──────────────────┐           │   │
│   │  │  Public Subnet 1 │    │  Public Subnet 2 │           │   │
│   │  │  (10.0.0.0/24)   │    │  (10.0.1.0/24)   │           │   │
│   │  │  [NAT Gateway]   │    │  [Load Balancer] │           │   │
│   │  └────────┬─────────┘    └──────────────────┘           │   │
│   │           │ (outbound route)                            │   │
│   │  ┌────────▼─────────┐    ┌──────────────────┐           │   │
│   │  │ Private Subnet 1 │    │ Private Subnet 2 │           │   │
│   │  │ (10.0.10.0/24)   │    │ (10.0.11.0/24)   │           │   │
│   │  │  [EKS Nodes]     │    │  [EKS Nodes]     │           │   │
│   │  └──────────────────┘    └──────────────────┘           │   │
│   └─────────────────────────────────────────────────────────┘   │
│                                                                 │
│   ┌─────────────────┐        ┌─────────────────────────────┐    │
│   │    SageMaker    │        │         Amazon EKS          │    │
│   │                 │        │                             │    │
│   │ ┌─────────────┐ │  model │ ┌─────────┐  ┌─────────┐    │    │
│   │ │  Notebook   │ │───────▶│ │  Pod 1  │  │  Pod 2  │    │    │
│   │ │  Instance   │ │artifact│ │FastAPI  │  │FastAPI  │    │    │
│   │ └─────────────┘ │        │ └────┬────┘  └────┬────┘    │    │
│   │ ┌─────────────┐ │        │      └──────┬─────┘         │    │
│   │ │  Training   │ │        │    ┌────────▼───────┐       │    │
│   │ │  (XGBoost)  │ │        │    │ LoadBalancer   │       │    │
│   │ └─────────────┘ │        │    │   Service      │       │    │
│   └────────┬────────┘        └────────────┬────────┘───────┘    │
│            │                              │                     │
│            ▼                              ▼                     │
│   ┌──────────────────────────────────────────────────────┐      │
│   │              S3 Bucket                               │      │
│   │         /model-artifacts/        /data/              │      │
│   └──────────────────────────────────────────────────────┘      │
└─────────────────────────────────────────────────────────────────┘
```

---

## Component Summary

| Component | Technology | Purpose |
|---|---|---|
| Infrastructure as Code | Terraform | Provisions all AWS resources repeatably |
| Container Orchestration | Amazon EKS | Hosts the persistent low-latency inference API |
| Model Training | Amazon SageMaker | Runs ephemeral, managed XGBoost training jobs |
| Container Registry | Amazon ECR | Stores the inference server Docker image |
| Networking | AWS VPC | Isolates and secures all resources |
| Artifact Storage | Amazon S3 | Stores model artifacts, training data, and Terraform state |
| Inference API | FastAPI + Uvicorn | Serves real-time risk scoring |
| ML Model | XGBoost Binary Classifier | Scores loan default probability |

---

## Repository Structure

```
mlops-credit-risk/
├── config.sh                    # Edit this — account ID, bucket name, region, profile
├── standup.sh                   # Deploy everything end-to-end
├── teardown.sh                  # Destroy all AWS resources
├── terraform/
│   ├── main.tf                  # Root module entry point
│   ├── variables.tf             # Input variable declarations
│   ├── outputs.tf               # Output values after apply
│   ├── vpc.tf                   # VPC, subnets, IGW, NAT Gateway, route tables
│   ├── eks.tf                   # EKS cluster and managed node group
│   ├── ecr.tf                   # ECR repository for inference container
│   ├── sagemaker.tf             # SageMaker notebook instance
│   ├── iam.tf                   # IAM roles and policies
│   └── backend.tf               # Terraform S3 backend and AWS provider config
├── model/
│   ├── train.py                 # XGBoost training script — loads LendingClub data, trains classifier
│   ├── inference.py             # FastAPI server with /health and /predict endpoints
│   ├── trigger_training_job.py  # Submits SageMaker XGBoost training job
│   ├── start.py                 # Container entrypoint — downloads model from S3, starts uvicorn
│   ├── Dockerfile               # Inference server image
│   └── requirements.txt         # Python dependencies for local dev and inference server
├── k8s/
│   └── model-deployment.yaml    # Kubernetes Deployment and LoadBalancer Service
├── data/
│   └── (place accepted_2007_to_2018Q4.csv here — see docs/STEPS.md)
└── docs/
    └── STEPS.md                 # Full deployment walkthrough
```

---

## Key Design Decisions

- **EKS nodes are in private subnets** to prevent direct internet exposure; outbound traffic routes through a NAT Gateway.
- **Terraform remote state is stored in S3** to enable team collaboration and to support the standup/teardown workflow without losing state between runs.
- **SageMaker handles ephemeral training** cost-efficiently; EKS handles persistent low-latency serving. The two are decoupled — the model artifact is passed via S3.
- **The inference container downloads its model at startup** from S3 via `start.py`. This means the Docker image is model-version-agnostic and does not need to be rebuilt when the model is retrained.
- **IAM roles follow least-privilege**: the SageMaker execution role only has access to the specific S3 bucket; the EKS node role only has S3 read access (for model download) and ECR read access.
- **`requirements.txt` is never sent to the SageMaker training container.** The XGBoost 1.7-1 framework container ships pinned versions of numpy/scipy/sklearn that are ABI-incompatible with newer versions. `train.py` has no local imports and uses only what the container already provides.

---

## Estimated AWS Cost

Running the full pipeline for a few hours costs approximately **$1–5**. The largest cost driver is the EKS control plane at **$0.10/hr**. Always run `./teardown.sh` when finished to avoid ongoing charges.
