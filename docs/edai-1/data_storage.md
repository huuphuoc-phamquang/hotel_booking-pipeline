# Tối ưu lưu trữ

Lakehouse dùng Iceberg, data warehouse là tầng Gold trên PostgreSQL.

<a id="edai-1-20"></a>
## Lưu trữ Lakehouse (Iceberg)

`warehouse/storage/lakehouse.sql` gồm compaction (`rewrite_data_files`), sort order và expire snapshots. Catalog
`lake` là Iceberg REST catalog Lakekeeper (`infra/k8s/lakekeeper-values.yaml`) với Postgres riêng; dữ liệu và metadata
bảng nằm trên MinIO. Phần lakehouse của script chạy bằng `spark-sql` trên GKE.

Compaction không có file nhỏ để gom:

- `silver.stg_bookings` sau 11 ngày MERGE của DP2 (2025-01-01 → 01-11) có 12 file, trung bình 6,94 MB (4.265.976 dòng).
  Mỗi partition ngày đúng một file; partition 01-12 chỉ có 1.482 booking có `created_at` qua nửa đêm của ngày 01-11.
  MERGE của Iceberg (copy-on-write) viết lại cả partition ngày mỗi lần chạy, nên không có file nhỏ để
  `rewrite_data_files` gom.
- `silver.stg_quotes` do `silver_quotes.py` ghi cho một ngày (36.953.623 dòng) chỉ ra 3 file, trung bình 126,5 MB, dù
  job dùng 1.500 partition shuffle. Mặc định `write.distribution-mode = hash` của Iceberg gom dữ liệu theo partition
  trước khi ghi, nên không sinh file nhỏ.

![File theo partition của silver.stg_bookings](../images/edai-1/iceberg-bookings-files.png)

*Chú thích: Output `spark-sql` trên GKE: số file, số dòng và kích thước của từng partition `created_at_day` trong `silver.stg_bookings` sau 11 ngày DP2, cùng dòng tổng.*

Lợi ích đo được nằm ở z-order. `rewrite_data_files` với `zorder(hotel_id, stay_date)` và file đích 64 MB ghi lại 3 file
của `silver.stg_quotes` thành 6 file, trung bình 62,6 MB. Với query 201 khách sạn (`hotel_id` 1000–1200) × 2 tuần ngày ở
(01/03–14/03), số file phải đọc theo min/max giảm từ 3/3 xuống 1/6. Thời gian query lần thứ hai giảm từ 1,26 s xuống
0,60 s, kết quả vẫn là 957 quotes.

Z-order xếp các dòng gần nhau theo cả `hotel_id` lẫn `stay_date`, nên khoảng min/max của từng file hẹp lại. Nhờ đó,
query lọc theo khách sạn và ngày ở bỏ qua được 5/6 file. Với dữ liệu cả năm (khoảng 105 GiB), số file bỏ qua được sẽ tăng
theo. `expire_snapshots` dọn các snapshot cũ hơn 7 ngày, với mốc tính lúc chạy (`current_timestamp() - INTERVAL 7 DAYS`).

![Iceberg trước và sau rewrite_data_files](../images/edai-1/iceberg-zorder.png)

*Chú thích: Output `spark-sql` trên GKE: `silver.stg_quotes` trước và sau `rewrite_data_files` với `zorder(hotel_id, stay_date)` (3 file → 6 file), số file phải đọc theo min/max (3 → 1) và query lặp 2 lần mỗi bên.*

<a id="edai-1-21"></a>
## Lưu trữ Data Warehouse (PostgreSQL Gold)

`warehouse/schema/gold_schema.sql` tạo các index `fact_bookings(customer_key, booking_date)`,
`(hotel_key, booking_date)`, `(checkin_date)`, `booking_risk(hotel_id, stay_date, scored_date)` và partial unique index
`dim_hotel(hotel_id) WHERE is_current`. Các bảng `feat_*` dùng khoá chính (entity, `event_timestamp`).
`warehouse/storage/warehouse_index.sql` thêm `(hotel_key, checkin_date)` và `dim_hotel(hotel_id, hotel_key)` cho query revenue
management. Phần data warehouse của script chạy trên GKE (`gold.fact_bookings` 5,06 triệu dòng).

Query đo là query của dashboard revenue management: số đêm và doanh thu của một khách sạn theo khoảng ngày
nhận phòng (khách sạn 23059, đông nhất; nhận phòng 15/01–15/02).

Trước khi có 2 index, Postgres quét tuần tự `dim_hotel` và lấy mọi booking của khách sạn (138.510 dòng) rồi mới lọc
`checkin_date`; sau khi có index, Index Only Scan tìm phiên bản khách sạn trong 0,045 ms, Bitmap Index Scan lấy đúng
100.361 dòng trong khoảng ngày và chỉ còn lọc `status`. Thời gian thực thi giảm từ 189,4 ms xuống 94,9 ms (nhanh gấp 2 lần).

Index composite đặt cột lọc bằng (`hotel_key`) trước và cột lọc khoảng (`checkin_date`) sau. Nhờ vậy, Postgres lấy
đúng các dòng trong khoảng ngày nhận phòng thay vì mọi booking của khách sạn. Cả hai lần đo đều đặt
`max_parallel_workers_per_gather = 0`, vì `/dev/shm` 64MB mặc định của pod Postgres không đủ cho query song song trên
bảng lớn.

![EXPLAIN ANALYZE trước khi có index](../images/edai-1/dw-explain-before.png)

![EXPLAIN ANALYZE sau khi có index](../images/edai-1/dw-explain-after.png)

*Chú thích: `EXPLAIN ANALYZE` query doanh thu của khách sạn 23059 (nhận phòng 15/01–15/02) trên `gold.fact_bookings` 5,06 triệu dòng, chạy trong 1 transaction rồi `ROLLBACK`: 189,4 ms khi bỏ 2 index của `warehouse_index.sql`, 94,9 ms khi có index.*
