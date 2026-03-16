import os
import sys
import tarfile

import boto3

MODEL_S3_URI = os.environ.get("MODEL_S3_URI", "")
MODEL_DIR = "/opt/ml/model"


def main():
    if not MODEL_S3_URI:
        print("ERROR: MODEL_S3_URI environment variable is not set.", file=sys.stderr)
        sys.exit(1)

    print(f"Downloading model from {MODEL_S3_URI} ...")
    without_scheme = MODEL_S3_URI.replace("s3://", "")
    bucket, key = without_scheme.split("/", 1)

    os.makedirs(MODEL_DIR, exist_ok=True)
    boto3.client("s3").download_file(bucket, key, "/tmp/model.tar.gz")

    with tarfile.open("/tmp/model.tar.gz", "r:gz") as tar:
        tar.extractall(MODEL_DIR)

    print(f"Model ready at {MODEL_DIR}")
    os.execvp(
        "uvicorn",
        ["uvicorn", "inference:app", "--host", "0.0.0.0", "--port", "8080"],
    )


if __name__ == "__main__":
    main()
