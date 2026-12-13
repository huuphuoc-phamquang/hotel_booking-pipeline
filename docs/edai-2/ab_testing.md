# A/B testing

A/B testing cho agent, LLM và model inference.

<a id="edai-2-52"></a>
## A/B test cho Agent với ModelConfig và Prompt khác nhau

policy-agent có hai bản chạy song song trong [`agents/agents-gke.yaml`](../../agents/agents-gke.yaml):

| | policy-agent (v1) | policy-agent-v2 |
|---|---|---|
| ModelConfig | `default-model-config` → `/v1` của gateway (90/10 `qwen-booking` / LoRA `qwen-booking-v1`) | `model-config-v2` → `/llm-v2/v1`, chỉ adapter `qwen-booking-v1` |
| Prompt | trả lời ngắn gọn | tối đa 3 câu, câu cuối ghi nguồn (tool, chunk_id) |
| Tool, HITL | 4 tool, `apply_overbooking` cần duyệt | giống v1 |

`agentgateway` ([`agents/gateway/agentgateway.yaml`](../../agents/gateway/agentgateway.yaml)) chia route `/a2a/policy-agent` **50/50** giữa hai bản (còn `/a2a/policy-agent-v2` gọi thẳng v2). Metric được Prometheus thu thập và trực quan hóa trên dashboard Grafana [`agent-ab`](../../observability/dashboards/agent-ab.json) (số request, tỉ lệ lỗi, latency p50/p95 và token theo từng bản/model).

[`tests/load/ab_agent.py`](../../tests/load/ab_agent.py) gửi 20 câu hỏi (xác suất huỷ, chính sách, bán vượt) qua
`/a2a/policy-agent/` và ghi bản trả lời theo `kagent_app_name`:

| Bản | Lượt | p50 | max | completed | tool lỗi | token output TB |
|---|---|---|---|---|---|---|
| policy-agent (v1) | 13 | 4,5 s | 13,7 s | 13 | 0 | 85 |
| policy-agent-v2 | 7 | 5,7 s | 17,5 s | 7 | 0 | 49 |

v2 trả lời ngắn hơn đúng như prompt (token output thấp hơn khoảng 42%) nhưng chậm hơn, vì adapter LoRA thêm chi phí
trên cùng vLLM (dashboard: thời gian gọi LLM p50 của `qwen-booking-v2` cao hơn `qwen-3b`). Mẫu 20 lượt còn nhỏ và tỉ
lệ chia thực tế là 13/7, nên kết quả chỉ mang tính định hướng; chưa đánh giá độ đúng nội dung câu trả lời.

![Dashboard Grafana A/B agent](../images/edai-2/grafana-agent-ab.png)

*Chú thích: Dashboard Grafana `agent-ab` so sánh song song 2 bản `policy-agent` (v1 vs v2) và 2 bản LLM (`qwen-3b` vs `qwen-booking-v2`) về số request, latency p50/p95 và lượng token.*


<a id="edai-2-53"></a>
## A/B test giữa các phiên bản LLM trên nền tảng inference

Phiên bản LLM mới được thử theo hai bước, không thay thẳng bản cũ.

**A/B offline** chạy qua router llm-d trên RTX 3060 bằng [`llm/finetune/ab_offline.py`](../../llm/finetune/ab_offline.py).
Một vLLM phục vụ cùng lúc Qwen2.5-1.5B gốc và 2 adapter LoRA: `qwen-booking-v1` (400 hội thoại tính K + 29 câu chính
sách và PII, 2 epoch) và `qwen-booking-v1b` (60 hội thoại K, 4 epoch). Cả 3 trả lời cùng 6 câu, temperature 0; đáp án K
lấy từ `overbooking.limit` và in kèm câu hỏi. Ở câu tính K, chỉ v1 đúng 1/2. Cả 3 bản đều bịa chính sách. Ở câu PII,
base từ chối cả 2 câu, v1b từ chối 1, v1 lặp lại số thẻ và bịa booking cho CCCD.

Quyết định: giữ v1, không promote v1b (kém hơn v1 ở phần tính K). Cả hai bản fine-tune đều bịa chính sách và kém base ở
phần từ chối PII: model 1,5B học khuôn câu trả lời chứ không học phép tính hay dữ kiện. Vì vậy K lấy từ tool
`propose_overbooking`, chính sách lấy qua RAG (`search_policy`), PII cần chặn ở lớp ngoài (`llm_metrics.py`, chưa nằm trên đường gọi của agent, xem observability.md); fine-tune chỉ
nên dùng để dạy cách gọi tool và giọng trả lời.

**A/B online** qua `agentgateway` trên GKE: route `/v1` ([`agents/gateway/agentgateway.yaml`](../../agents/gateway/agentgateway.yaml)) chia tỉ lệ **90/10** giữa bản gốc và adapter LoRA (hiện cấu hình `qwen-booking` / `qwen-booking-v1` sau khi chuyển sang router `llm-d`; lượt đo 1 giờ đầu chụp trên ảnh `agent-ab` chạy trước đó với tên `qwen-3b` / `qwen-booking-v2` trên vLLM); đổi tỉ lệ hay rút bản mới chỉ cần sửa gateway, còn token và latency p50 được so sánh trực tiếp trên dashboard `agent-ab`.

Trong 1 giờ đầu sau khi bật scrape, route `/v1` có 29 request thành công: 27 tới `qwen-3b` và 2 tới
`qwen-booking-v2` (khoảng 93/7, sát trọng số 90/10). Tính cả route `/llm-v2` của policy-agent-v2, `qwen-booking-v2`
nhận 15 request. Trên dashboard, thời gian gọi LLM p50 của `qwen-booking-v2` cao hơn `qwen-3b` (adapter LoRA thêm
chi phí trên cùng GPU); số mẫu của bản v2 còn ít nên chưa đủ để quyết định promote.

![A/B offline giữa base, v1 và v1b](../images/edai-2/llm-ab-offline.png)

![A/B offline giữa base, v1 và v1b (câu cuối)](../images/edai-2/llm-ab-offline-2.png)

*Chú thích: Output `ab_offline.py` qua llm-d: câu hỏi kèm đáp án K, trả lời của `qwen-base`, `qwen-booking-v1`, `qwen-booking-v1b`.*

![Dashboard agent-ab: token và thời gian gọi LLM theo model](../images/edai-2/grafana-agent-ab.png)

*Chú thích: Dashboard Grafana `agent-ab` so sánh song song 2 bản `policy-agent` (v1 vs v2) và 2 bản LLM (`qwen-3b` vs `qwen-booking-v2`) về số request, latency p50/p95 và lượng token.*
