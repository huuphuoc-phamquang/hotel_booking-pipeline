# Novel ideas (edai-1)

Mỗi ý tưởng ghi lại vấn đề, cách giải quyết đã cài đặt và minh chứng đã chạy (ảnh chụp trong `docs/images/`).

<a id="edai-1-39"></a>
## Idea 1 (edai-1): Data contract + DLQ có lỗi cài sẵn

Contract viết bằng JSON Schema (`governance/contracts/booking_event.json`), không dùng Schema Registry.
Generator thêm 0,5% bản sao lỗi (giá âm, `hotel_id` = 0, thiếu `event_time`) và gắn nhãn `violation` trong event log.
`ContractCheck` của Flink chuyển event sai sang topic `booking_events_dlq`, kèm `reason` là trường vi phạm. Contract chạy
trước bước gán watermark, nên event có `event_time` sai không kịp kéo watermark lên và làm các event đúng bị coi là trễ.

`tests/ingestion/test_stream_e2e.py` chạy cục bộ trên Docker chuỗi replayer → Kafka → Flink → Postgres cho một ngày
replay. Số event trên `booking_events_dlq` theo từng `reason` (price, hotel_id, event_time) khớp đúng số bản lỗi
generator đã cài. `tests/ingestion/test_stream_gen.py` cho thấy contract bắt được mọi bản lỗi và không chặn event hợp lệ.

Trên GKE, cùng job Flink đẩy event vi phạm vào topic `booking_events_dlq`; mỗi message giữ nguyên event
gốc kèm `reason` là trường vi phạm (ảnh dưới đọc bằng `kafka-console-consumer`).

![DLQ trên GKE](../images/edai-1/flink-dlq.png)

*Chú thích: Output đọc trực tiếp từ Kafka topic `booking_events_dlq` bằng `kafka-console-consumer`: mỗi bản ghi lỗi được giữ nguyên JSON gốc kèm trường `reason` (`price`, `hotel_id`, `event_time`).*

<a id="edai-1-40"></a>
## Idea 2 (edai-1): Đối soát batch–stream có ground truth

Vì generator biết chính xác mọi event đã sinh, tổng mỗi phút của `gold.stream_bookings_1m` (cửa sổ 1 phút) cộng `gold.stream_late_bookings` (event trễ) phải khớp đúng số booking hợp lệ đã khử trùng trong phút đó. Luồng đối soát được kiểm thử end-to-end trên Docker (`tests/ingestion/test_stream_e2e.py`, `tests/ingestion/test_stream_gen.py`) và chạy đối soát theo ngày trên GKE giữa bản baseline, bản tối ưu với ground truth (`generator/stream_truth.py`).

Trên Docker, với mọi phút đã đóng (919 phút), `stream_bookings_1m` cộng `stream_late_bookings` khớp đúng
số booking do generator sinh; không phút nào lệch.

Trên GKE, bản tối ưu khớp truth ở ngày 12-31 và 01-01, ngày 01-02 thiếu 1 booking; baseline thừa đúng số bản gửi trùng.
Nhờ có truth, phép đối soát chỉ ra đúng lỗi nào nằm ở đâu: phần thừa của baseline bằng `dup`.

![Truth theo ngày](../images/edai-1/flink-truth.png)

![Đối soát bản tối ưu](../images/edai-1/flink-perday-opt.png)

*Chú thích: Truth từ `stream_truth.py` (trên) và đối soát bản tối ưu (dưới); ảnh baseline ở mục Flink của `processing_jobs.md`.*

