// CI/CD cho model cancel-risk: training pipeline (KFP) -> image KServe model-inside-image -> deploy + rescore.
// Training pipeline (test component -> build image train -> compile KFP -> upload + tạo run qua
// KFP API), Inference engine (kéo model alias production từ MLflow -> build image -> apply InferenceService).
// KServe chạy RawDeployment: không canary theo %, model mới thay thẳng (rollback = trả alias production về version cũ trên MLflow rồi chạy lại job với TRAIN=false).
pipeline {
  agent { kubernetes { yamlFile 'ci/pod-template.yaml'; defaultContainer 'tools' } }
  parameters {
    booleanParam(name: 'TRAIN', defaultValue: true, description: 'Chạy training_pipeline trên KFP')
    string(name: 'SINCE', defaultValue: '2025-01-01')
    string(name: 'UNTIL', defaultValue: '2025-10-01')
  }
  environment {
    REGISTRY = "asia-southeast1-docker.pkg.dev/${env.GCP_PROJECT}/booking"
    TAG      = "${env.GIT_COMMIT.take(7)}"
  }
  stages {
    stage('Test component') {
      when { expression { params.TRAIN } }   // TRAIN=false (deploy lại model có sẵn / rollback): không cần train
      steps {
        sh 'pip install -q xgboost==3.2.0 scikit-learn==1.5.2 pandas pyarrow joblib fsspec "pyiceberg[sql-sqlite,pyarrow]==0.12.0" "kfp>=2" pytest'
        sh 'PYTHONPATH=ml/training pytest tests/ml/test_data_version.py tests/ml/test_train_xgb_dist.py -q'
      }
    }
    stage('Build image train-base') {
      when { expression { params.TRAIN } }
      steps {
        withVault([vaultSecrets: [[path: 'secret/ci/registry', secretValues: [[envVar: 'REG_KEY', vaultKey: 'json_key']]]]]) {
          sh 'set +x; printenv REG_KEY | docker login -u _json_key_base64 --password-stdin https://asia-southeast1-docker.pkg.dev'
          sh 'docker build -f ml/training/Dockerfile -t $REGISTRY/ml/train-base:$TAG . && docker push $REGISTRY/ml/train-base:$TAG'
        }
      }
    }
    stage('Compile + run KFP') {
      when { expression { params.TRAIN } }
      steps {
        // component dùng BASE_IMAGE = env TRAIN_BASE_IMAGE lúc compile: run chạy đúng image của commit này.
        // kfp_run.py chờ run xong (fail nếu run lỗi), nên stage sau mới đọc alias production của lần train này.
        withVault([vaultSecrets: [[path: 'secret/ci/kfp', secretValues: [[envVar: 'KFP_HOST', vaultKey: 'host']]]]]) {
          sh 'TRAIN_BASE_IMAGE=$REGISTRY/ml/train-base:$TAG python ci/kfp_run.py --host "$KFP_HOST" --version $TAG --run-id-file run_id.txt since=$SINCE until=$UNTIL'
        }
        echo "KFP run ${readFile('run_id.txt').trim()} xong (evaluate_and_register gắn alias production nếu qua cổng)"
      }
    }
    stage('Build image KServe') {
      steps {
        withVault([vaultSecrets: [[path: 'secret/ci/mlflow', secretValues: [[envVar: 'MLFLOW_TRACKING_URI', vaultKey: 'uri']]]]]) {
          sh 'pip install -q mlflow scikit-learn==1.5.2 xgboost==3.2.0 joblib && python ci/fetch_model.py --alias production > model_version.txt'
        }
        // chưa có alias production (chưa model nào qua cổng promote): model_version.txt rỗng, không build/deploy
        withVault([vaultSecrets: [[path: 'secret/ci/registry', secretValues: [[envVar: 'REG_KEY', vaultKey: 'json_key']]]]]) {
          sh '''
            set +x
            V=$(cat model_version.txt); [ -n "$V" ] || { echo "chưa có model production, bỏ qua"; exit 0; }
            printenv REG_KEY | docker login -u _json_key_base64 --password-stdin https://asia-southeast1-docker.pkg.dev
            docker build -f serving/kserve/Dockerfile --build-arg MODEL_VERSION=$V -t $REGISTRY/ml/cancel-risk:v$V . && docker push $REGISTRY/ml/cancel-risk:v$V
          '''
        }
      }
    }
    stage('Deploy model') {
      steps {
        // KServe RawDeployment (cluster không có Knative Serving): không chia traffic theo %, đổi image = rolling update
        // của Deployment. Model production không đổi (lần train không qua cổng) thì giữ nguyên, không rescore.
        sh '''
          V=$(cat model_version.txt); [ -n "$V" ] || exit 0
          IMG=$REGISTRY/ml/cancel-risk:v$V
          # kiểm cả 2: lần trước cancel-risk xong mà cancel-risk-bulk timeout thì chạy lại vẫn phải cập nhật bulk
          CUR=$(for s in cancel-risk cancel-risk-bulk; do kubectl -n ml get isvc $s -o jsonpath='{.spec.predictor.containers[0].image}'; echo; done | sort -u)
          if [ "$CUR" = "$IMG" ]; then echo "cancel-risk và cancel-risk-bulk đã chạy v$V, bỏ qua deploy"; exit 0; fi
          for s in cancel-risk cancel-risk-bulk; do
            # JSON patch (không phải merge): merge patch thay cả mảng containers, mất args
            kubectl -n ml patch isvc $s --type json -p "[
              {\"op\": \"replace\", \"path\": \"/spec/predictor/containers/0/image\", \"value\": \"$IMG\"}]"
            kubectl -n ml wait isvc/$s --for=condition=Ready --timeout=300s
          done
          # booking đang giữ phòng còn điểm của bản cũ: chấm lại bằng bản mới qua cancel-risk-bulk (không logger)
          # DAGS_ARE_PAUSED_AT_CREATION=True (airflow-values.yaml): unpause trước, không thì run nằm chờ mãi
          kubectl -n data exec deploy/airflow-scheduler -c scheduler -- airflow dags unpause rescore_active
          kubectl -n data exec deploy/airflow-scheduler -c scheduler -- airflow dags trigger rescore_active
        '''
      }
    }
  }
}
