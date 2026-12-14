"""Compile training_pipeline, upload thành version mới của pipeline cancel-risk-training trên KFP, tạo 1 run và chờ xong.
Jenkins gọi sau khi build image train-base; tham số run truyền dạng key=value (vd since=2025-01-01 until=2025-06-01)."""
import argparse
import sys
import time

import kfp
from kfp import compiler

sys.path.insert(0, "ml/training")
from training_pipeline import training_pipeline  # noqa: E402

if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", required=True)
    ap.add_argument("--version", required=True)            # = commit, để biết run nào chạy code nào
    ap.add_argument("--run-id-file", default="run_id.txt")
    ap.add_argument("--timeout", type=int, default=3 * 3600)   # giây; distributed train 9 tháng dữ liệu ~1 giờ
    ap.add_argument("params", nargs="*")
    a = ap.parse_args()
    compiler.Compiler().compile(training_pipeline, "training_pipeline.yaml")
    client = kfp.Client(host=a.host)
    name = "cancel-risk-training"
    pid = client.get_pipeline_id(name)
    if pid is None:
        pid = client.upload_pipeline("training_pipeline.yaml", pipeline_name=name).pipeline_id
    ver = client.upload_pipeline_version("training_pipeline.yaml", pipeline_version_name=f"{a.version}-{int(time.time())}",
                                        pipeline_id=pid)   # KFP bắt tên version duy nhất: build lại cùng commit không 409
    exp = client.create_experiment("cancel-risk")
    run = client.run_pipeline(experiment_id=exp.experiment_id, job_name=f"train-{a.version}", pipeline_id=pid,
                              version_id=ver.pipeline_version_id, params=dict(p.split("=", 1) for p in a.params))
    # chờ run xong: stage sau của Jenkins đọc alias production, đọc sớm thì lấy model của lần train trước
    state = client.wait_for_run_completion(run.run_id, timeout=a.timeout).state
    open(a.run_id_file, "w").write(run.run_id)
    if state != "SUCCEEDED":
        sys.exit(f"KFP run {run.run_id} kết thúc ở trạng thái {state}")
