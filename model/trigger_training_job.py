import os

import boto3
import sagemaker
from sagemaker.xgboost.estimator import XGBoost

# Configuration is read from environment variables exported by standup.sh.
# To run manually, set them first:
#   export MLOPS_BUCKET=your-bucket-name
#   export MLOPS_REGION=us-east-1
S3_BUCKET = os.environ.get("MLOPS_BUCKET")
REGION = os.environ.get("MLOPS_REGION", "us-east-1")

if not S3_BUCKET:
    raise ValueError(
        "MLOPS_BUCKET environment variable is not set.\n"
        "Run via standup.sh, or set it manually:\n"
        "  export MLOPS_BUCKET=your-bucket-name"
    )

# Derive the account ID from active AWS credentials — no hardcoding needed.
boto_session = boto3.Session(region_name=REGION)
ACCOUNT_ID = boto_session.client("sts").get_caller_identity()["Account"]
ROLE_ARN = f"arn:aws:iam::{ACCOUNT_ID}:role/mlops-credit-risk-sagemaker-execution-role"

S3_DATA_URI = f"s3://{S3_BUCKET}/data/train/"
S3_OUTPUT_URI = f"s3://{S3_BUCKET}/model-artifacts/"

session = sagemaker.Session(boto_session=boto_session)

xgb_estimator = XGBoost(
    entry_point="train.py",
    # source_dir is intentionally omitted. When set to "./", SageMaker uploads
    # requirements.txt to the container and pip-installs it, which overwrites
    # the container's pinned scipy/numpy/sklearn with newer versions that are
    # ABI-incompatible with its compiled Fortran extensions — crashing at import.
    # train.py has no local imports; the XGBoost 1.7-1 container already
    # provides everything it needs (numpy 1.24.1, pandas 1.2.4, sklearn 0.24.1,
    # xgboost 1.7.4, joblib). requirements.txt is for local dev and inference only.
    role=ROLE_ARN,
    instance_type="ml.m5.xlarge",
    instance_count=1,
    framework_version="1.7-1",
    py_version="py3",
    sagemaker_session=session,
    hyperparameters={
        "n-estimators": 300,
        "max-depth": 5,
        "learning-rate": 0.05,
        "scale-pos-weight": 3.0,  # compensates for class imbalance
    },
    output_path=S3_OUTPUT_URI,
)

print("Submitting XGBoost training job...")
xgb_estimator.fit({"train": S3_DATA_URI})

print(f"\nTraining complete. Model artifact: {xgb_estimator.model_data}")
