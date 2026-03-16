import json
import os
from typing import List

import joblib
import numpy as np
from fastapi import FastAPI
from pydantic import BaseModel

app = FastAPI(title="Credit Risk Scorer", version="1.0.0")

MODEL_DIR = "/opt/ml/model"

model = joblib.load(os.path.join(MODEL_DIR, "model.joblib"))

with open(os.path.join(MODEL_DIR, "features.json")) as f:
    FEATURES: List[str] = json.load(f)

RISK_THRESHOLDS = {"low": 0.20, "medium": 0.50}


def classify_risk(probability: float) -> str:
    if probability < RISK_THRESHOLDS["low"]:
        return "LOW"
    elif probability < RISK_THRESHOLDS["medium"]:
        return "MEDIUM"
    return "HIGH"


class LoanApplication(BaseModel):
    loan_amnt: float          # Requested loan amount in USD
    annual_inc: float         # Borrower annual income in USD
    dti: float                # Debt-to-income ratio (%)
    delinq_2yrs: float        # Number of delinquencies in past 2 years
    inq_last_6mths: float     # Credit inquiries in last 6 months
    open_acc: float           # Number of open credit accounts
    pub_rec: float            # Number of derogatory public records
    revol_util: float         # Revolving line utilization rate (%)
    total_acc: float          # Total number of credit accounts
    credit_age_months: float  # Months since earliest credit line


class ScoringResponse(BaseModel):
    default_probability: float
    risk_label: str
    model_version: str = "1.0.0"


def application_to_array(application: LoanApplication) -> np.ndarray:
    return np.array([[getattr(application, f) for f in FEATURES]])


@app.get("/health")
def health_check():
    return {"status": "healthy"}


@app.post("/predict", response_model=ScoringResponse)
def predict(application: LoanApplication):
    X = application_to_array(application)
    prob = float(model.predict_proba(X)[0, 1])
    return ScoringResponse(
        default_probability=round(prob, 4),
        risk_label=classify_risk(prob),
    )
