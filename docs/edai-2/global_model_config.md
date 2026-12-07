# Global model config

Một `ModelConfig` dùng chung cho mọi agent.

<a id="edai-2-7"></a>
## Global ModelConfig dùng chung cho các agent

kagent 0.9.12 cài bằng Helm với [`infra/k8s/kagent-values.yaml`](../../infra/k8s/kagent-values.yaml), tạo sẵn `ModelConfig` dùng chung `default-model-config`. Thay vì gọi thẳng `llm-d`, mọi agent đều trỏ về route `/v1` của `agentgateway` và xác thực bằng JWT do Keycloak cấp (khởi tạo qua `agents/gateway/deploy.sh`; khoá LLM chỉ lưu ở gateway).

Cả 3 agent ([`agents/agents-gke.yaml`](../../agents/agents-gke.yaml)) dùng chung `ModelConfig` này; `agentgateway` ([`agents/gateway/agentgateway.yaml`](../../agents/gateway/agentgateway.yaml)) chia tải **90/10** giữa bản gốc và adapter LoRA (hiện cấu hình `qwen-booking` / `qwen-booking-v1` qua `llm-d`, đổi model chỉ cần sửa tại gateway). Log route `llm` chụp ở lượt kiểm tra trước (khi còn chạy `qwen-3b` / `qwen-booking-v2` trên vLLM) ghi nhận **13 request hợp lệ (`200`)** chia đúng tỉ lệ (`12` tới `qwen-3b`, `1` tới `qwen-booking-v2`) và **6 request sai/thiếu token bị chặn (`401`)**.


![Log agentgateway: request LLM có JWT, chia 90/10 theo model](../images/edai-2/agentgateway-llm-log.png)

*Chú thích: Log route `llm` của `agentgateway`: ghi nhận 13 request hợp lệ có `jwt.sub=kagent` chia đúng tỷ lệ ~90/10 (`12` tới `qwen-3b`, `1` tới `qwen-booking-v2`) và 6 request sai token trả `401`.*
