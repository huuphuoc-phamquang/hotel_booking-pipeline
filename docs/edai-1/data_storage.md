# Tối ưu lưu trữ

Lakehouse dùng Iceberg, data warehouse là tầng Gold trên PostgreSQL.

<a id="edai-1-20"></a>
## Lưu trữ Lakehouse (Iceberg)

`warehouse/storage/optimize.sql` gồm compaction (`rewrite_data_files`), sort order và expire snapshots. Catalog
`lake` là Iceberg JDBC catalog đặt trên chính PostgreSQL, không cần thêm service. Phần lakehouse của script chạy bằng
`spark-sql` trên GKE.

Compaction không có file nhỏ để gom, vì cách ghi của Iceberg đã giữ mỗi partition một file:

- `silver.stg_bookings` sau 13 ngày MERGE của DP2 có 14 file, trung bình 6,68 MB (5.063.524 dòng). MERGE của Iceberg
  (copy-on-write) viết lại cả partition ngày mỗi lần chạy, nên mỗi partition chỉ có một file và `rewrite_data_files`
  gom được 0 file.
- `silver.stg_quotes` do `silver_quotes.py` ghi cho một ngày (36.953.623 dòng) cũng chỉ ra 1 file 382,6 MB, dù job dùng
  1.500 partition shuffle. Mặc định `write.distribution-mode = hash` của Iceberg gom dữ liệu theo partition trước khi
  ghi, nên không sinh file nhỏ.

Lợi ích đo được nằm ở z-order:

| `silver.stg_quotes` | Trước | Sau zorder(`hotel_id`, `stay_date`), file 64 MB |
|---|---|---|
| Số file | 1 × 382,6 MB | 6 × 60,4 MB |
| File phải đọc cho query 201 khách sạn × 2 tuần ngày ở (theo min/max trong metadata) | 1/1 (cả bảng) | 2/6 |
| Thời gian query (lần thứ hai) | 0,73 s | 0,37 s |
| Kết quả | 32.688 quotes | 32.688 quotes |

Z-order xếp các dòng gần nhau theo cả `hotel_id` lẫn `stay_date`, nên khoảng min/max của từng file hẹp lại. Nhờ đó,
query lọc theo khách sạn và ngày ở bỏ qua được 4/6 file. Với dữ liệu cả năm (khoảng 105 GiB), số file bỏ qua được sẽ tăng
theo. `expire_snapshots` dọn các snapshot cũ hơn 7 ngày, với mốc tính lúc chạy (`current_timestamp() - INTERVAL 7 DAYS`).

![Iceberg trước và sau rewrite_data_files](../images/edai-1/iceberg-zorder.png)

*Chú thích: So sánh bảng `silver.stg_quotes` trước và sau `rewrite_data_files` với `zorder(hotel_id, stay_date)`: từ 1 file 382,6 MB tách thành 6 file ~60,4 MB, giúp query lọc khách sạn × 2 tuần chỉ đọc 2/6 file và giảm thời gian từ 0,73 s xuống 0,37 s.*

<a id="edai-1-21"></a>
## Lưu trữ Data Warehouse (PostgreSQL Gold)

`warehouse/schema/gold_schema.sql` tạo các index `fact_bookings(customer_key, booking_date)`,
`(hotel_key, booking_date)`, `(checkin_date)`, `booking_risk(hotel_id, stay_date, scored_date)` và partial unique index
`dim_hotel(hotel_id) WHERE is_current`. Các bảng `feat_*` dùng khoá chính (entity, `event_timestamp`).
`warehouse/storage/optimize.sql` thêm `(hotel_key, checkin_date)` và `dim_hotel(hotel_id, hotel_key)` cho query revenue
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

*Chú thích: `EXPLAIN ANALYZE` query doanh thu của khách sạn 23059 (nhận phòng 15/01–15/02) trên `gold.fact_bookings` 5,06 triệu dòng, chạy trong 1 transaction rồi `ROLLBACK`: 189,4 ms khi bỏ 2 index của `optimize.sql`, 94,9 ms khi có index.*
