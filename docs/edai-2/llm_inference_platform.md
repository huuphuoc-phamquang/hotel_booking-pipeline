# LLM inference platform

Nền tảng LLM chạy llm-d (router chọn pod vLLM theo prefix cache) trên Kubernetes có GPU, kèm model tự fine-tune, `agentgateway` và kết quả benchmark.

<a id="edai-2-3"></a>
## Triển khai LLM inference platform (llm-d trên Kubernetes GPU Cluster)

Nền tảng phục vụ mô hình LLM được triển khai trên Kubernetes cluster (K3s) tích hợp GPU vật lý **NVIDIA GeForce RTX 3060 12 GB**. Hệ thống cấu hình NVIDIA Container Toolkit (`nvidia-ctk`), Container Device Interface (CDI) và Kubernetes `RuntimeClass/nvidia` cùng NVIDIA Device Plugin (`nvdp`) để cấp phát trực tiếp GPU tài nguyên (`nvidia.com/gpu: 1`) cho các Pod tính toán.

Trong namespace `llm` chạy 2 thành phần của llm-d ([`llm/llm-d/`](../../llm/llm-d/)):

- Model server `Deployment/llmd-vllm`: vLLM v0.9.2 phục vụ `Qwen2.5-1.5B-Instruct` (tên `qwen-base`, giữ thêm tên cũ
  `qwen-booking` cho `agentgateway`) kèm 2 adapter LoRA `qwen-booking-v1`, `qwen-booking-v1b`, bật prefix caching;
  chiếm 10.349 / 12.288 MiB VRAM.
- Router `llm-d` (chart `llm-d-router-standalone`): EPP chọn pod trong `InferencePool` theo prefix cache và lượng việc
  đang xử lý; Envoy sidecar nhận request OpenAI ở cổng 8081. `agentgateway` trên GKE gọi router qua tunnel Cloudflare
  (NodePort 30800).

![llm-d trên K3s RTX 3060](../images/edai-2/llmd-pods.png)

*Chú thích: `InferencePool llm-d`, router `llm-d-epp` (envoy-proxy + epp) và model server `llmd-vllm` đều Ready; `vllm-booking` cũ đã scale về 0.*

![Chat completion qua llm-d](../images/edai-2/llmd-chat-completion.png)

*Chú thích: `/v1/models` qua router trả cả model gốc và 2 adapter; `qwen-base` và `qwen-booking-v1` đều trả `HTTP 200`.*

![Agent Workbench gọi inference trực tiếp qua agentgateway tới vLLM trên RTX 3060](../images/edai-2/vllm-workbench-rtx3060.jpg)

*Chú thích: Agent Workbench gọi thành công tới `vllm-booking` trên RTX 3060 thông qua `agentgateway` (chụp khi còn chạy `vllm-booking`, trước khi chuyển sang llm-d): trạng thái `completed` trong `8,9 giây` (`934/132` tokens).*

<a id="edai-2-4"></a>
## Fine-tune custom LLM model (LoRA SFT)

Bộ script trong `llm/finetune/` gồm `build_dataset.py` (dựng 429 hội thoại từ `agents/policies/*.md`, giá trị `K` từ `overbooking.limit` và các mẫu từ chối PII) và `train_lora.py` (fine-tune LoRA `r=16`, `bf16` vừa GPU 8GB rồi gộp adapter để vLLM nạp trực tiếp).

Trên GKE (1 GPU L4 spot, 2 epoch, 407 mẫu train / 22 mẫu eval), job đã fine-tune 2 phiên bản và đẩy lên MinIO (`upload.py`):
v1 Qwen2.5-1.5B (6 phút 35 giây, `s3://models/qwen2.5-1.5b-booking-sft/`) và v2 Qwen2.5-3B (12 phút,
`s3://models/qwen2.5-3b-booking-sft/`); loss và eval của từng bản nằm trong log bên dưới.

Loss eval tiệm cận loss train cho thấy cả hai phiên bản đều hội tụ tốt và không bị overfit; bản gộp được lưu trên MinIO và adapter LoRA được nạp trực tiếp lên vLLM để phục vụ A/B testing.

![Log fine-tune v1 (Qwen2.5-1.5B)](../images/edai-2/finetune-v1-log.png)

*Chú thích: Log quá trình fine-tune LoRA v1 (`Qwen2.5-1.5B-Instruct`) trên GKE GPU L4 Spot trong 6 phút 35 giây: train loss giảm từ `1,77` xuống `0,41`, eval loss `0,401`, token accuracy `0,840`.*

![Log fine-tune v2 (Qwen2.5-3B)](../images/edai-2/finetune-v2-log.png)

*Chú thích: Log fine-tune LoRA v2 (`Qwen2.5-3B-Instruct`) trong 12 phút trên GPU L4 Spot: train loss giảm từ `1,86` xuống `0,41`, eval loss `0,397`, token accuracy `0,845`.*

<a id="edai-2-5"></a>
## Thiết lập Agent Gateway, bảo mật và policy

`agentgateway` v1.6.0 chạy standalone trong namespace `gateway` ([`infra/k8s/agentgateway.yaml`](../../infra/k8s/agentgateway.yaml), [`agents/gateway/agentgateway.yaml`](../../agents/gateway/agentgateway.yaml), [`agents/gateway/deploy.sh`](../../agents/gateway/deploy.sh)), làm điểm vào duy nhất cho cả LLM (`/v1`), MCP (`/mcp`) và A2A (`/a2a/<agent>`), kết hợp Keycloak 26.3 (`realm agents`) cấp JWT riêng cho từng agent.

| Policy | Thiết lập | Lý do |
|---|---|---|
| `jwtAuth` (`mode: strict`) | Kiểm tra issuer, audience `agentgateway`, JWKS từ Keycloak | Định danh từng agent, tự xác thực bằng JWKS; bắt buộc có token. |
| `backendAuth.key` | Nạp khoá vLLM từ Secret `vllm-key` | Agent chỉ cầm JWT, lộ token agent không làm lộ khoá vLLM. |
| `backendTLS` | TLS tới vLLM | Bảo vệ kết nối tới vLLM chạy qua Cloudflare tunnel HTTPS. |
| `localRateLimit` | Bucket 50, nạp 10 req/s trên `/v1` | Tránh agent lặp tool vô hạn làm nghẽn GPU. |
| `mcpAuthorization` | Phân quyền tool theo claim `role` | Nguyên tắc quyền tối thiểu giữa `data-agent` và `policy-agent`. |
| `a2a` + `urlRewrite` | `/a2a/<agent>/` → `/` | Nhận diện telemetry A2A và ẩn địa chỉ nội bộ của pod agent. |

Kiểm thử bằng [`agents/gateway/check.sh`](../../agents/gateway/check.sh): thiếu token hoặc token giả bị trả `401`; với token hợp lệ của `data-agent` chỉ thấy `get_booking_features` và bị chặn nếu gọi `predict_cancellation` (`Unknown tool`); `/a2a` trả `200` khi có token.

![Kiểm security & policy của agentgateway](../images/edai-2/agentgateway-check.png)

*Chú thích: Kết quả chạy `agents/gateway/check.sh`: gọi không token hoặc token giả bị trả `401`; `data-agent` chỉ thấy `get_booking_features` và bị chặn `Unknown tool` khi gọi `predict_cancellation`; route `/a2a` trả `200` khi có JWT.*

<a id="edai-2-6"></a>
## Benchmark và tối ưu model server

Benchmark được thực hiện với công cụ `vllm bench serve` (workload 768 token đầu vào gồm 256 token tiền tố chung + 512 token ngẫu nhiên, 128 token đầu ra, không phát sinh lỗi):

### 1. Thử nghiệm trên laptop GPU RTX 2000 Ada 8 GB (so sánh cấu hình)

Ba cấu hình: 1. baseline tắt prefix caching; 2. bật prefix caching; 3. prefix caching với `gpu-memory-utilization 0.86`,
`max-num-seqs 64`. Bật prefix caching giúp tăng throughput 43% và giảm TTFT trung bình 30% (TTFT p99 giảm 41%) ở concurrency 64. Cấu hình 3 cải thiện thêm TTFT ở concurrency 16 (327 → 251 ms).

![vllm bench serve: 3 cấu hình × 4 mức concurrency](../images/edai-2/vllm-bench.png)

*Chú thích: Kết quả terminal chạy `vllm bench serve` so sánh 3 cấu hình × 4 mức concurrency (`1, 4, 16, 64`): bật prefix caching giúp tăng throughput +43% và giảm TTFT −30% ở mức tải 64.*

### 2. Thử nghiệm trên Kubernetes GPU Node (NVIDIA GeForce RTX 3060 12 GB)

Khi triển khai trên cụm Kubernetes với GPU RTX 3060 12 GB (cấu hình vLLM bật prefix caching), hệ thống tận dụng thêm 4 GB VRAM để cấp phát dung lượng KV cache lớn hơn:

![vllm bench serve trên RTX 3060, 4 mức concurrency](../images/edai-2/vllm-bench-rtx3060.png)

*Chú thích: Số đọc từ các file `llm/bench/rtx3060-prefix-c*.json` do `vllm bench serve` ghi ra (prefix caching bật, concurrency `1, 4, 16, 64`, không request nào lỗi).*

Ở mức tải cao (concurrency 64), throughput đạt mốc **10,27 req/s** và **1.276,7 token/giây** (vượt trội hơn 8% so với bản 8GB do băng thông bộ nhớ 192-bit và dung lượng KV cache rộng hơn), thời gian sinh mỗi token (TPOT) ở các mức tải nhẹ chỉ từ 12,7 – 13,7 ms. Toàn bộ file JSON kết quả benchmark được lưu tại [`llm/bench/rtx3060-prefix-c*.json`](../../llm/bench/).

### 3. Qua router llm-d (RTX 3060)

Cùng workload, đi qua router llm-d với 1 pod vLLM. P99 TTFT giảm nhẹ ở concurrency 16 (970 → 940 ms) và 64
(4.009 → 3.620 ms). Throughput lại thấp hơn ở mọi mức (concurrency 64: 10,27 → 9,42 req/s), TPOT tăng (concurrency 1:
12,7 → 22,8 ms), do request đi thêm qua Envoy và EPP mà chỉ có 1 pod nên EPP chưa có gì để chọn. Ngoài ra pod mới nạp
thêm adapter v1b và bật tool parser. Lợi ích định tuyến theo prefix cache của llm-d chỉ có khi có từ 2 pod vLLM trở lên;
RTX 3060 12 GB chỉ chạy được 1 pod.

![vllm bench serve qua llm-d](../images/edai-2/llmd-bench.png)

*Chú thích: `vllm bench serve` qua `llm-d-epp:8081`, concurrency 1/4/16/64, không request nào lỗi; JSON kết quả ở [`llm/bench/llmd-c*.json`](../../llm/bench/).*
