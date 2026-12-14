"""Tải model alias (mặc định production) của cancel-risk từ MLflow vào serving/kserve/model/model.joblib cho image KServe.
In ra version để Jenkins gắn tag image = version MLflow (và MODEL_VERSION của drift-api); chưa có alias thì in rỗng."""
import argparse
import os
import sys

import joblib
import mlflow
from mlflow.exceptions import MlflowException
from mlflow.tracking import MlflowClient

if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--alias", default="production")
    ap.add_argument("--out", default="serving/kserve/model")
    a = ap.parse_args()
    try:
        mv = MlflowClient().get_model_version_by_alias("cancel-risk", a.alias)
    except MlflowException:                   # chưa model nào qua cổng promote: không có gì để đóng image
        print(f"chưa có alias {a.alias} cho cancel-risk", file=sys.stderr)
        sys.exit(0)
    clf = mlflow.sklearn.load_model(f"models:/cancel-risk@{a.alias}")
    os.makedirs(a.out, exist_ok=True)
    joblib.dump(clf, os.path.join(a.out, "model.joblib"))          # serving/kserve/predictor.py nạp model.joblib trong /mnt/models
    print(mv.version)
