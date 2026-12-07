# Data generator

Generator tái lập được (cùng seed cho cùng dữ liệu), sinh lỗi dữ liệu offline, lỗi streaming, data drift và
bảng nhãn.

## Đặc tính dữ liệu đo được

`python -m generator.profile_data` (chạy trong thư mục `ingestion/`) chỉ là lệnh đo nhanh cấu hình trước khi sinh dữ
liệu đầy đủ: script lấy mẫu đủ 16 shard của 12 ngày cách nhau 30 ngày, rải đều các mùa trong năm, rồi ngoại suy ra cả
năm. Với `quotes_per_cell` 580 và `conversion` 0,01267, dung lượng ước lượng đạt khoảng 108,2 GB; khi triển khai trên
GKE, job `offline-generator` đã sinh thật đủ 395 ngày vào bucket `landing` trên MinIO với dung lượng đo thực tế là
**112 GiB**. Khi sửa `config.yaml`, cần chạy lại lệnh và chụp lại ảnh.

![Output profile_data 12 ngày: dung lượng, phễu, skew](../images/edai-1/generator-profile-1.png)

![Output profile_data 12 ngày: khách, trần AUC, event trễ](../images/edai-1/generator-profile-2.png)

*Chú thích: Output `python -m generator.profile_data` (`config_sha256 94e5c466f09d`): dung lượng ngoại suy cả năm 108,2 GB, look-to-book 1,12%, tỉ lệ huỷ 32,9% → 47,4% sau drift, trần AUC của input cancel-risk 0,681 / 0,698.*

![Cấu hình skew trong generator/config.yaml](../images/edai-1/generator-config-skew.png)

*Chú thích: Đoạn cấu hình `skew` trong `generator/config.yaml`: `hotel_zipf_a: 0.8`, `hot_city_share: 0.7` (70% khách sạn ở 3 thành phố lớn) và các mùa cao điểm Tết, 30/4, hè.*

![Cấu hình concept drift và covariate drift trong generator/config.yaml](../images/edai-1/generator-config-drift.png)

*Chú thích: Đoạn cấu hình `label.drift` và `covariate_drift` trong `generator/config.yaml` tại mốc `2025-06-01`: hệ số `lead_time` tăng từ `0.8` lên `1.4` và `lead_scale: 1.5`.*

### Kết quả kiểm chứng drift trực tiếp từ `generator/profile_data.py`

> Kết quả dưới đây lấy trực tiếp từ output lệnh `python -m generator.profile_data 15,200` (so sánh ngày `15` trước drift và ngày `200` sau mốc drift `2025-06-01`, đủ 16 shard; số cả năm = mẫu × 182, `config_sha256 94e5c466f09d`).
>
> Lần chạy này dùng để so phân phối trước và sau drift, không dùng để đo dung lượng. Ngày 200 thuộc mùa hè cao điểm, nên
> cột dung lượng (ngoại suy từ 2 ngày) cao hơn thực tế. Dung lượng cả năm lấy theo bảng đầu mục, vốn dựa trên 12 ngày rải
> đều các mùa (khoảng 108,2 GB), và đã được sinh thật đủ 395 ngày trên MinIO (`112 GiB`).

![Output profile_data 15,200: so sánh trước và sau drift](../images/edai-1/generator-profile-drift.png)

*Chú thích: Output `python -m generator.profile_data 15,200`: tỉ lệ huỷ 32,8% → 47,0%, lead time trung bình 17,9 → 27,3 ngày sau mốc drift; trần AUC của input cancel-risk 0,681 → 0,698.*

<a id="edai-1-5"></a>
## Mô phỏng lệch phân phối (Data Skew)

Lượt xem và booking lệch theo phân phối Zipf của khách sạn (`hotel_zipf_a`); 70% khách sạn tập trung ở
3 thành phố. Mùa cao điểm tính theo `stay_date` (Tết, 30/4, hè, cả năm 2026), còn sự kiện chỉ tác động từ
`announce_date`, khiến độ lệch nặng nhất dồn vào các cặp (`hotel_id`, `stay_date`) nóng.

Để kiểm chứng độ phân tán sau khi sinh dữ liệu, [cardinality.py](../../ingestion/generator/cardinality.py) thống kê cardinality trên mẫu ngày 2025-07-15: quotes lấy shard 0 (2.379.119 dòng; mỗi shard giữ 1/16 số khách sạn nên `hotel_id` có 3.125 giá trị), còn bookings lấy đủ 16 shard trên landing (409.892 dòng).

Cardinality bằng số giá trị khác nhau chia số dòng; mức high từ 50% trở lên, low dưới 1%. `idempotency_key` thấp
hơn `booking_id` 1,95% chính là phần bản gửi trùng.

![Output cardinality.py ngày 2025-07-15](../images/edai-1/cardinality.png)

*Chú thích: Output `python -m generator.cardinality 195`: cardinality từng cột của quotes (shard 0) và bookings (đủ 16 shard), cùng phân phối lượt xem theo ô (`hotel_id`, `room_type`, `stay_date`).*

Các cột high cardinality (`quote_id`, `booking_id`, `idempotency_key`, `customer_id`) không dùng làm khoá partition, vì
mỗi giá trị sẽ thành một thư mục nhỏ. Dữ liệu partition theo ngày (`dt`, `days(quoted_at)`), còn key Kafka là
`hotel_id`. `customer_id` đo trên 1 ngày nên gần 100%. Tính cả năm, tỉ lệ này thấp hơn nhiều vì khách đặt lại (trung bình
4,6 booking/khách, trung vị 3 với khách có đặt, xem bảng Khách ở trên).

`hotel_id` có cardinality thấp nhưng lệch mạnh. Trên trục log–log, số dòng theo hạng khách sạn là một đường thẳng
(Zipf): khách sạn đứng đầu có khoảng 10⁶ lượt xem/ngày, khách sạn cuối khoảng 10². Trong shard 0, ô (`hotel_id`,
`room_type`, `stay_date`) trung vị có 2 lượt xem, p99 có 55, ô nóng nhất có 2.723. Đây là khoá join gây skew ở
`silver_quotes`.

![Skew theo khách sạn và theo ô](../images/edai-1/skew-hotel.png)

*Chú thích: Biểu đồ phân phối lệch (Zipf) theo hạng khách sạn trên trục log–log và theo từng ô (`hotel_id, room_type, stay_date`): khách sạn đứng đầu nhận ~10⁶ lượt xem/ngày, ô nóng nhất có 2.723 lượt xem/shard/ngày.*

<a id="edai-1-6"></a>
## Mô phỏng thay đổi lược đồ (Schema Evolution)

Từ 2025-07-01, bảng `landing/bookings` chuyển sang schema v2 (`anomalies.schema_v2_date`,
`apply_schema_version` trong `generator/offline_gen.py`): thêm cột `channel`, đổi `room_type` thành `room_category`. Cột
`cancellation_policy` có ở cả hai phiên bản, nên thay đổi schema không ảnh hưởng tới công thức nhãn.

| Cột | v1 (trước 2025-07-01) | v2 (từ 2025-07-01) |
|---|---|---|
| `booking_id`, `idempotency_key`, `customer_id`, `hotel_id` | BIGINT | BIGINT |
| `room_type` → `room_category` | `room_type` STRING | `room_category` STRING (đổi tên, cùng giá trị) |
| `channel` | không có | STRING: `mobile` / `web` / `channel_manager` (thêm mới) |
| `created_at`, `checkin` | TIMESTAMP | TIMESTAMP |
| `nights` | BIGINT | BIGINT |
| `cancellation_policy`, `price` | STRING, DOUBLE | STRING, DOUBLE |

Mẫu 12 ngày của `profile_data` (bảng Đặc tính dữ liệu ở trên) có 2.359.953 dòng v1 và 2.284.456 dòng v2. Tính cả năm,
landing có khoảng 181 ngày v1 và 214 ngày v2. Nếu đọc cả hai phiên bản cùng lúc mà không xử lý, Parquet báo thiếu cột
hoặc tách thành hai cột khác tên cho cùng một ý nghĩa. Silver xử lý bằng `mergeSchema`, gộp
`coalesce(room_category, room_type)` và thêm `channel` null cho dữ liệu v1 (`processing/spark/silver_bookings.py`, mục
Handle schema evolution ở `processing_jobs.md`).

<a id="edai-1-7"></a>
## Mô phỏng các lỗi dữ liệu offline khác (trùng lặp, null, giá trị âm)

2% booking bị gửi hai lần với cùng `idempotency_key`. Mỗi bản thừa có `booking_id` mới và `created_at`
lệch 1–3 giây, nên khoá chính không trùng dù vẫn là cùng một lần đặt. Ở nhánh stream, khoảng 0,5% bản sao của
`booking_created` vi phạm data contract (giá âm, `hotel_id` không tồn tại, thiếu `event_time`).

`profile_data` đo trên mẫu 12 ngày cho tỉ lệ double submit **1,99%** dòng thừa trên mỗi booking (config 2%).
Ngày 2025-07-15, `idempotency_key` có 401.912 giá trị khác nhau trên 409.892 dòng (bảng cardinality ở mục Simulate skew).
Silver dedup theo `idempotency_key`, giữ dòng có `created_at` nhỏ nhất.

Vi phạm data contract đo bằng `python -m generator.stream_profile 195` trên ngày 2025-07-15, đủ 16 shard: thiếu
`event_time` 707, `hotel_id` = 0 là 640, giá âm 692, tổng 2.039 event (0,497% `booking_created`, config 0,5%); output ở
ảnh `stream_profile` của mục Late Arrivals.

Trên GKE, các event này vào topic `booking_events_dlq` kèm `reason` (Idea 1 ở `novel_ideas.md`).

<a id="edai-1-8"></a>
## Lưu trữ dữ liệu sinh ra vào Bronze Zone (MinIO)

Generator ghi Parquet nén zstd lên MinIO landing theo `dt=`/`shard=`, kèm manifest sha256, cho các bảng
append-only: quotes, bookings, cancellations, payments. Xác suất huỷ thật `p_cancel_true` nằm ở bucket riêng
`truth/p_cancel/`, ngoài landing, và pipeline không đọc. Quote là dữ liệu gốc, nên dung lượng trên 100GB đến từ quotes
(`demand.quotes_per_cell`) thay vì tăng số booking. Trên GKE, Indexed Job `offline-generator` (`infra/k8s/generator.yaml`)
chạy 8 pod song song, mỗi pod một khoảng ngày.

Chạy trên GKE. Job `offline-generator` hoàn thành 8/8 pod trong 70 phút, trải trên 3 node
`cpu-spot`. Bucket `landing` đạt **111 GiB, 42.830 object**, vượt mốc 100 GB.

Pod số 0 khởi động lại một lần. Nguyên nhân là 8 pod cùng tạo bucket `landing`, pod chậm hơn nhận lỗi
`BucketAlreadyOwnedByYou` rồi chạy lại bình thường. Bản sửa trong `generator/offline_gen.py` bỏ qua đúng lỗi này.

![8 pod generator chạy song song](../images/edai-1/generator-pods-running.png)

*Chú thích: Trạng thái 8 pod của Indexed Job `offline-generator` chạy song song trên cụm GKE (`cpu-spot`), mỗi pod phụ trách sinh một dải ngày riêng.*

![Job hoàn thành 8/8](../images/edai-1/generator-job-complete.png)

*Chú thích: Indexed Job `offline-generator` hoàn thành `8/8` (`Complete`) với thời gian chạy 70 phút.*

![Dung lượng bucket landing](../images/edai-1/generator-landing-size.png)

*Chú thích: Kiểm tra dung lượng bucket `landing` trên MinIO của GKE: đạt tổng cộng 111 GiB với 42.830 object, vượt mốc 100 GB.*

<a id="edai-1-9"></a>
## Mô phỏng dữ liệu đến trễ (Late Arrivals)

Generator tạo ba nguồn event trễ:

- 30% booking từ mobile offline trễ 5–20 phút; một phần vượt watermark 10 phút cộng lateness 5 phút nên rơi ra side output.
- Webhook thanh toán trễ 1–15 phút.
- 1% booking qua channel manager trễ 1–4 giờ.

Replay chỉ phát event có `ingest_time` trong cửa sổ. Generator lùi 150 ngày để có event huỷ của các booking tạo trước
cửa sổ; mỗi `idempotency_key` huỷ đúng một lần. Event log gom mỗi ngày ingest thành một file đã sắp theo `ingest_time`,
nên replay chỉ mở vài file cùng lúc. Lần chạy đầu sinh khoảng 2.900 partition song song bằng `GEN_WORKERS` process, thay
cho cách sinh tuần tự mất khoảng 3 giờ. Độ trễ đo bằng `python -m generator.stream_profile 195 <file png>`
trên event của mọi booking tạo ngày 2025-07-15, đủ 16 shard (1.009.407 event).

Độ trễ bằng `ingest_time` − `event_time`, so với watermark 10 phút và allowedLateness 5 phút của Flink:

![Output stream_profile: độ trễ và lỗi stream theo nguồn](../images/edai-1/stream-profile.png)

*Chú thích: Output `python -m generator.stream_profile 195` trên toàn bộ 1.009.407 event của ngày 2025-07-15 (không ngoại suy): độ trễ theo nguồn, event gửi lặp và vi phạm data contract.*

Với booking, 10,03% event mobile và toàn bộ event channel manager trễ quá watermark + lateness, nên nhánh tumbling
1 phút đẩy chúng ra side output. Event trễ 10–15 phút vẫn được cửa sổ nhận lại nhờ allowedLateness. Webhook không đi qua
cửa sổ (chỉ dedup), nên độ trễ của nó không làm mất event.

![Độ trễ event theo nguồn](../images/edai-1/stream-delay.png)

*Chú thích: Biểu đồ phân phối độ trễ (`ingest_time - event_time`) đo bằng `stream_profile.py` trên 1.009.407 event: web và huỷ gần như 0 phút, mobile 5–20 phút, webhook 1–15 phút, còn channel manager trễ 1–4 giờ.*

<a id="edai-1-10"></a>
## Mô phỏng lỗi dữ liệu streaming (sai định dạng, thiếu trường)

1,5% callback thanh toán bị gửi lặp (at-least-once). Bản gửi lại giữ nguyên `event_id` như webhook thật
và tới sau bản gốc 1–30 giây. Tỉ lệ đo bằng `python -m generator.stream_profile 195` trên ngày 2025-07-15, đủ 16 shard:
6.104 callback gửi lại (1,52%, config 1,5%) và 7.980 booking double submit (1,99%, config 2%).

![Output stream_profile: lỗi stream](../images/edai-1/stream-profile.png)

*Chú thích: Bảng "Lỗi stream" trong output `stream_profile 195`: callback gửi lặp cùng `event_id`, double submit cùng `idempotency_key` và vi phạm contract.*

Nếu đếm thẳng, các khoản thanh toán gửi lại bị đếm hai lần. Flink giữ lần đầu theo `event_id` bằng keyed state
(`DedupByEventId`); timer xoá state khi watermark vượt `event_time` + 5 giờ. Double submit có `event_id` khác nhau, nên
Flink dedup theo `idempotency_key` trước khi đếm booking, cùng quy tắc với Silver.
