import argparse
import json
import os

import joblib
import numpy as np
import pandas as pd
import xgboost as xgb
from sklearn.metrics import classification_report, roc_auc_score
from sklearn.model_selection import train_test_split

FEATURES = [
    "loan_amnt",
    "annual_inc",
    "dti",
    "delinq_2yrs",
    "inq_last_6mths",
    "open_acc",
    "pub_rec",
    "revol_util",
    "total_acc",
    "credit_age_months",
]


def load_and_preprocess(data_dir: str) -> tuple:
    """Load LendingClub CSV and engineer features for credit risk modeling.

    Dataset: https://www.kaggle.com/datasets/wordsforthewise/lending-club
    Expected file: accepted_2007_to_2018Q4.csv placed under data_dir.
    """
    csv_path = os.path.join(data_dir, "accepted_2007_to_2018Q4.csv")
    print(f"Loading data from {csv_path} ...")

    needed = set(FEATURES + ["loan_status", "earliest_cr_line", "issue_d"])
    df = pd.read_csv(csv_path, low_memory=False, usecols=lambda c: c in needed)

    # Binary target: 1 = Default (Charged Off), 0 = Non-Default (Fully Paid)
    df = df[df["loan_status"].isin(["Fully Paid", "Charged Off"])].copy()
    df["target"] = (df["loan_status"] == "Charged Off").astype(int)

    # Derive credit age in months from earliest_cr_line and issue_d
    df["issue_d"] = pd.to_datetime(df["issue_d"], format="%b-%Y", errors="coerce")
    df["earliest_cr_line"] = pd.to_datetime(
        df["earliest_cr_line"], format="%b-%Y", errors="coerce"
    )
    df["credit_age_months"] = (
        (df["issue_d"] - df["earliest_cr_line"]) / np.timedelta64(1, "M")
    ).astype(float)

    df = df[FEATURES + ["target"]].dropna()

    X = df[FEATURES].astype(float)
    y = df["target"]
    print(
        f"Dataset size after filtering: {len(df):,} rows  |  "
        f"Default rate: {y.mean():.2%}"
    )
    return X, y


def train():
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--model-dir",
        type=str,
        default=os.environ.get("SM_MODEL_DIR", "/opt/ml/model"),
    )
    parser.add_argument(
        "--train",
        type=str,
        default=os.environ.get("SM_CHANNEL_TRAIN", "/opt/ml/input/data/train"),
    )
    parser.add_argument("--n-estimators", type=int, default=300)
    parser.add_argument("--max-depth", type=int, default=5)
    parser.add_argument("--learning-rate", type=float, default=0.05)
    # scale-pos-weight compensates for class imbalance (non-defaults >> defaults)
    parser.add_argument("--scale-pos-weight", type=float, default=3.0)
    args = parser.parse_args()

    X, y = load_and_preprocess(args.train)

    X_train, X_test, y_train, y_test = train_test_split(
        X, y, test_size=0.2, random_state=42, stratify=y
    )
    print(f"Train: {len(X_train):,} rows  |  Test: {len(X_test):,} rows")

    model = xgb.XGBClassifier(
        n_estimators=args.n_estimators,
        max_depth=args.max_depth,
        learning_rate=args.learning_rate,
        scale_pos_weight=args.scale_pos_weight,
        eval_metric="auc",
        random_state=42,
        tree_method="hist",
    )
    model.fit(
        X_train,
        y_train,
        eval_set=[(X_test, y_test)],
        verbose=50,
    )

    y_prob = model.predict_proba(X_test)[:, 1]
    auc = roc_auc_score(y_test, y_prob)
    print(f"\nTest ROC-AUC: {auc:.4f}")
    print(
        classification_report(
            y_test, model.predict(X_test), target_names=["Non-Default", "Default"]
        )
    )

    os.makedirs(args.model_dir, exist_ok=True)

    model_path = os.path.join(args.model_dir, "model.joblib")
    joblib.dump(model, model_path)

    # Persist feature names so the inference server stays in sync with training
    feature_path = os.path.join(args.model_dir, "features.json")
    with open(feature_path, "w") as f:
        json.dump(FEATURES, f)

    print(f"Model saved to {model_path}")
    print(f"Feature list saved to {feature_path}")


if __name__ == "__main__":
    train()
