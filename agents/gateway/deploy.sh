#!/usr/bin/env bash
# Dựng Keycloak + agentgateway rồi cấp JWT cho kagent. Chạy từ gốc repo, kubectl trỏ cluster GKE:
#   LLM_URL=https://<tunnel>.trycloudflare.com VLLM_KEY=<khoá vLLM> VAULT_TOKEN=<token ghi secret/> agents/gateway/deploy.sh
# Chạy lại khi tunnel đổi URL hoặc khi token sắp hết hạn (30 ngày): client secret giữ nguyên, token cấp mới.
# Secret keycloak-clients, vllm-key ghi vào Vault; VSO (infra/k8s/vault-secrets.yaml) đồng bộ ra Secret k8s cùng tên.
set -euo pipefail
export MSYS_NO_PATHCONV=1
: "${LLM_URL:?thiếu LLM_URL}" "${VLLM_KEY:?thiếu VLLM_KEY}" "${VAULT_TOKEN:?thiếu VAULT_TOKEN}"
CLIENTS="kagent data-agent policy-agent coordinator-agent"
vkv() { kubectl -n vault exec -i vault-0 -- env VAULT_TOKEN="$VAULT_TOKEN" vault kv "$@"; }

kubectl apply -f infra/k8s/keycloak.yaml -f infra/k8s/agentgateway.yaml --dry-run=client -o name >/dev/null   # kiểm cú pháp trước
kubectl create namespace auth --dry-run=client -o yaml | kubectl apply -f -
if ! vkv get secret/auth/keycloak-clients >/dev/null 2>&1; then
  args=(KC_BOOTSTRAP_ADMIN_PASSWORD="$(openssl rand -hex 16)")
  for c in $CLIENTS; do
    args+=("$(echo "$c" | tr a-z- A-Z_)_SECRET=$(openssl rand -hex 24)")
  done
  vkv put secret/auth/keycloak-clients "${args[@]}" >/dev/null
fi
kubectl -n auth wait --for=create secret/keycloak-clients --timeout=120s   # chờ VSO đồng bộ lần đầu
kubectl apply -f infra/k8s/keycloak.yaml
kubectl -n auth rollout status deploy/keycloak --timeout=300s

kubectl apply -f infra/k8s/agentgateway.yaml
vkv put secret/gateway/llm-key key="$VLLM_KEY" >/dev/null   # VSO cập nhật vllm-key rồi tự restart agentgateway
host=${LLM_URL#https://}; host=${host%%/*}
kubectl -n gateway create configmap agentgateway-config \
  --from-literal=config.yaml="$(sed "s/LLM_HOST/$host/g" agents/gateway/agentgateway.yaml)" --dry-run=client -o yaml | kubectl apply -f -
kubectl -n gateway rollout restart deploy/agentgateway
kubectl -n gateway rollout status deploy/agentgateway --timeout=180s

# Cấp token qua port-forward; issuer vẫn là tên service nhờ KC_HOSTNAME
kubectl -n auth port-forward svc/keycloak 18080:8080 >/dev/null 2>&1 & pf=$!
trap 'kill $pf' EXIT
sleep 3
token() {
  local v; v=$(echo "$1" | tr a-z- A-Z_)_SECRET
  local secret; secret=$(kubectl -n auth get secret keycloak-clients -o jsonpath="{.data.$v}" | base64 -d)
  curl -sf -d grant_type=client_credentials -d client_id="$1" -d client_secret="$secret" \
    http://localhost:18080/realms/agents/protocol/openid-connect/token | python -c "import json,sys;print(json.load(sys.stdin)['access_token'])"
}
apply_secret() { kubectl -n "${4:-kagent}" create secret generic "$1" --from-literal="$2=$3" --dry-run=client -o yaml | kubectl apply -f -; }
apply_secret llm-api api_key "$(token kagent)"                        # ModelConfig: Bearer <JWT> tới /v1 của gateway
apply_secret mcp-token-data Authorization "Bearer $(token data-agent)"
apply_secret mcp-token-policy Authorization "Bearer $(token policy-agent)"
# coordinator: RemoteMCPServer /mcp-a2a (kagent) và a2a-bridge gọi /a2a/<agent>/ (agents) dùng cùng 1 JWT
coord="Bearer $(token coordinator-agent)"
apply_secret mcp-token-coordinator Authorization "$coord"
kubectl create namespace agents --dry-run=client -o yaml | kubectl apply -f -
apply_secret mcp-token-coordinator Authorization "$coord" agents
# a2a-bridge và các agent kagent đọc token qua env (OPENAI_API_KEY <- Secret llm-api) chỉ lúc pod khởi động:
# token mới thì phải restart, không thì gọi gateway bị 401 khi token cũ hết hạn
if kubectl -n agents get deploy/a2a-bridge >/dev/null 2>&1; then kubectl -n agents rollout restart deploy/a2a-bridge; fi
for a in data-agent policy-agent policy-agent-v2 coordinator-agent; do
  if kubectl -n kagent get deploy/$a >/dev/null 2>&1; then kubectl -n kagent rollout restart deploy/$a; fi
done
echo "xong: gateway http://agentgateway.gateway.svc.cluster.local:3000 -> $host"
