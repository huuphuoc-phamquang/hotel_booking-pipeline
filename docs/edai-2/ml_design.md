# Repository & low-level ML design

README, tài liệu kỹ thuật và sơ đồ kiến trúc tổng thể của hệ thống.

<a id="edai-2-55"></a>
## README.md và tài liệu kiến trúc

[`README.md`](../../README.md) ở gốc repo trình bày bài toán nghiệp vụ (dự báo cancellation để tối ưu overbooking có người duyệt), cấu trúc repository, luồng dữ liệu theo ngày và liên kết tới các tài liệu chi tiết trong thư mục `docs/`. Toàn bộ file mã nguồn đều có docstring mô tả ở đầu file.

Sơ đồ kiến trúc tổng thể [`booking-overbooking.drawio`](../architecture/booking-overbooking.drawio) được thiết kế theo chuẩn mỗi thành phần chính là một deployable unit, phân biệt rõ từng luồng bằng màu sắc và đánh số riêng: Agent (`1→12`), Batch (`1→9`), Streaming (`1→4`), RAG (`1→3`), CI code (`1→2`) và ML (`1→10`).

![Sơ đồ kiến trúc tổng thể booking-overbooking](../architecture/booking-overbooking.png)

*Chú thích: Sơ đồ kiến trúc tổng thể dạng deployable units, tách biệt bằng màu sắc và đánh số 6 luồng: Agent (1→12), Batch (1→9), Streaming (1→4), RAG (1→3), CI code (1→2) và ML (1→10).*

## Design Patterns trong mã nguồn

| Pattern | Vị trí | Vai trò |
|---|---|---|
| **Repository** | [`_online`](../../serving/mcp_server/server.py#L148-L169) & `model_rows` trong `serving/mcp_server/server.py` | Gom toàn bộ truy vấn Feast online store (`booking_attributes`, `customer_booking_stats`, `hotel_demand`) và ghép đúng thứ tự `MODEL_INPUTS` về một nơi duy nhất, tránh lặp logic giữa REST API, batch API và MCP tool. |
| **Adapter** | [`_predict`](../../serving/mcp_server/server.py#L172-L178) trong `serving/mcp_server/server.py` | Chuyển đổi payload/response chuẩn KServe V1 (`{"instances": ...}` → `{"predictions": [[p0, p1]], "model_version": ...}`) thành `(list[float], model_version)` cho lớp nghiệp vụ. |
| **Facade** | [`predict_cancellation`](../../serving/mcp_server/server.py#L190-L198) (`@mcp.tool`) trong `serving/mcp_server/server.py` | Gói trọn luồng Feast online store → KServe inference → metric/trace thành một tool đơn giản (`booking_id -> CancelRisk`) cho agent sử dụng. |
| **Strategy** | [`dsl.If(distributed == True)`](../../ml/training/training_pipeline.py#L235-L251) trong `ml/training/training_pipeline.py` | Hoán đổi chiến lược huấn luyện một node (`train`) hoặc phân tán nhiều worker (`train_distributed` qua Kubeflow Trainer) nhưng vẫn giữ cùng đầu ra `Model` cho bước `evaluate_and_register`. |

![Repository: _online và model_rows trong server.py](../images/edai-2/pattern-repository.jpg)

*Chú thích: Ảnh chụp hàm `_online` và `model_rows` trong `serving/mcp_server/server.py` minh hoạ **Repository Pattern** gom truy vấn Feast về một nơi duy nhất.*

![Adapter: _predict trong server.py](../images/edai-2/pattern-adapter.png)

*Chú thích: Ảnh chụp hàm `_predict` trong `serving/mcp_server/server.py` minh hoạ **Adapter Pattern** chuyển đổi JSON chuẩn KServe V1 sang `(probs, model_version)`.*

![Facade: predict_cancellation trong server.py](../images/edai-2/pattern-facade.png)

*Chú thích: Ảnh chụp tool `predict_cancellation` trong `serving/mcp_server/server.py` minh hoạ **Facade Pattern** đóng gói toàn bộ luồng Feast → KServe → metric.*

![Strategy: dsl.If trong training_pipeline.py](../images/edai-2/pattern-strategy.jpg)

*Chú thích: Ảnh chụp nhánh `dsl.If(distributed == True)` trong `ml/training/training_pipeline.py` minh hoạ **Strategy Pattern** hoán đổi train đơn và train phân tán.*

