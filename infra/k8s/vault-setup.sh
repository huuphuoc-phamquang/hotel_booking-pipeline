#!/usr/bin/env bash
# Thiết lập Vault sau khi cài chart (infra/k8s/vault-values.yaml); chạy lại được (bỏ qua bước đã làm).
#   VAULT_INIT_FILE=<file ngoài repo> bash infra/k8s/vault-setup.sh
# 1. init (1 key share) lần đầu, ghi unseal key + root token ra VAULT_INIT_FILE; unseal sau mỗi lần pod khởi động lại
# 2. KV v2 tại secret/; secret của booking-mcp chuyển từ Kubernetes Secret booking-mcp-env sang secret/agents/booking-mcp
# 3. auth kubernetes: pod dùng ServiceAccount booking-mcp (namespace agents) chỉ đọc được đúng path của nó
# 4. Secret nền tảng cho Vault Secrets Operator: chép 1 lần từ Secret k8s cũ, role vso-<namespace> chỉ đọc path của nó
set -euo pipefail
export MSYS_NO_PATHCONV=1
INIT=${VAULT_INIT_FILE:?đặt VAULT_INIT_FILE tới file ngoài repo để giữ unseal key và root token}
json() { python -c "import json,sys; print(json.load(sys.stdin)$1)"; }
v() { kubectl -n vault exec -i vault-0 -- env VAULT_TOKEN="${ROOT:-}" vault "$@"; }

if [ "$(v status -format=json | json "['initialized']")" = False ]; then
  v operator init -key-shares=1 -key-threshold=1 -format=json > "$INIT"
  echo "đã init, khoá lưu ở $INIT"
fi
if [ "$(v status -format=json | json "['sealed']")" = True ]; then
  v operator unseal "$(json "['unseal_keys_b64'][0]" < "$INIT")" > /dev/null
fi
ROOT=$(json "['root_token']" < "$INIT")

v secrets list -format=json | grep -q '"secret/"' || v secrets enable -path=secret kv-v2
sec() { kubectl -n agents get secret booking-mcp-env -o jsonpath="{.data.$1}" | base64 -d; }
# chuyển 1 lần: sau khi xoá Secret booking-mcp-env, Vault là nơi duy nhất giữ các giá trị này
if kubectl -n agents get secret booking-mcp-env > /dev/null 2>&1; then
  v kv put secret/agents/booking-mcp \
    WAREHOUSE_DSN="$(sec WAREHOUSE_DSN)" FEAST_PG_HOST="$(sec FEAST_PG_HOST)" FEAST_PG_USER="$(sec FEAST_PG_USER)" \
    FEAST_PG_PASSWORD="$(sec FEAST_PG_PASSWORD)" OTEL_EXPORTER_OTLP_ENDPOINT="$(sec OTEL_EXPORTER_OTLP_ENDPOINT)" > /dev/null
fi

v auth list -format=json | grep -q '"kubernetes/"' || v auth enable kubernetes
v write auth/kubernetes/config kubernetes_host=https://kubernetes.default.svc > /dev/null
echo 'path "secret/data/agents/booking-mcp" { capabilities = ["read"] }' | v policy write booking-mcp - > /dev/null
v write auth/kubernetes/role/booking-mcp bound_service_account_names=booking-mcp \
  bound_service_account_namespaces=agents policies=booking-mcp ttl=1h > /dev/null

# 4. VSO (infra/k8s/vault-secrets.yaml): chép Secret k8s cũ vào Vault 1 lần (path đã có thì bỏ qua, Vault là nguồn
#    duy nhất từ đó); mỗi namespace 1 role cho ServiceAccount vso-auth, chỉ đọc đúng path của namespace đó
migrate() {   # <namespace> <Secret k8s> <path dưới secret/>
  v kv get "secret/$3" > /dev/null 2>&1 && return
  # cluster mới chưa có Secret cũ để chép: bỏ qua (set -e sẽ dừng cả script), ghi tay bằng vault kv put secret/<path>
  kubectl -n "$1" get secret "$2" > /dev/null 2>&1 || { echo "bỏ qua secret/$3: chưa có Secret $1/$2 để chép"; return; }
  kubectl -n "$1" get secret "$2" -o json \
    | python -c "import base64,json,sys; d=json.load(sys.stdin)['data']; print(json.dumps({'data': {k: base64.b64decode(x).decode() for k, x in d.items()}}))" \
    | v write "secret/data/$3" - > /dev/null
}
role() {      # <role> <namespace> <path dưới secret/>
  echo "path \"secret/data/$3\" { capabilities = [\"read\"] }" | v policy write "$1" - > /dev/null
  v write "auth/kubernetes/role/$1" bound_service_account_names=vso-auth \
    bound_service_account_namespaces="$2" policies="$1" ttl=1h > /dev/null
}
migrate data data-secrets platform/data
migrate kubeflow ml-warehouse ml/warehouse
migrate auth keycloak-clients auth/keycloak-clients
migrate gateway vllm-key gateway/llm-key
# Lakekeeper (infra/k8s/lakekeeper-values.yaml): sinh 1 lần, đổi ENCRYPTION_KEY là mất các credential catalog đã lưu
v kv get secret/platform/lakekeeper > /dev/null 2>&1 || v kv put secret/platform/lakekeeper \
  POSTGRES_DB=lakekeeper USERDB_USER=lakekeeper ENCRYPTION_KEY="$(python -c 'import secrets; print(secrets.token_hex(32))')" \
  POSTGRES_PASSWORD="$(python -c 'import secrets; print(secrets.token_hex(16))')" \
  USERDB_PASSWORD="$(python -c 'import secrets; print(secrets.token_hex(16))')" > /dev/null
role vso-data data 'platform/*'
role vso-kubeflow kubeflow ml/warehouse
role vso-ml ml ml/warehouse
role vso-auth auth auth/keycloak-clients
role vso-gateway gateway gateway/llm-key
echo "Vault sẵn sàng: secret/agents/booking-mcp + 5 path cho VSO (platform/data, platform/lakekeeper, ml/warehouse, auth/keycloak-clients, gateway/llm-key)"
