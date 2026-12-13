-- Lakehouse (Iceberg trên MinIO, catalog Lakekeeper), chạy bằng Spark SQL: spark-sql -f warehouse/storage/lakehouse.sql
-- Rubric edai-1 › Data Storage › How to optimize your data storage (lakehouse): partitioning + compaction + z-order.
-- Phần DDL (namespace + 2 bảng) cũng được silver_bookings.py / silver_quotes.py chạy trước khi ghi, nên cluster mới
-- không cần bước tạo bảng riêng. Index của warehouse (PostgreSQL) ở warehouse/storage/warehouse_index.sql.
-- Proof: docs/edai-1/data_storage.md.

-- ===== Lakehouse (Spark SQL + Iceberg) =====

-- 1) Partitioning: Silver phân vùng theo ngày tạo booking -> query lọc theo ngày chỉ đọc vài partition
CREATE NAMESPACE IF NOT EXISTS lake.silver;   -- REST catalog (Lakekeeper) không tự tạo namespace như JDBC catalog
CREATE TABLE IF NOT EXISTS lake.silver.stg_bookings (
    booking_id           BIGINT,
    idempotency_key      BIGINT,
    customer_id          BIGINT,
    hotel_id             BIGINT,
    city                 STRING,
    stars                BIGINT,
    room_category        STRING,
    cancellation_policy  STRING,
    channel              STRING,
    created_at           TIMESTAMP,
    checkin              TIMESTAMP,
    nights               BIGINT,
    price                DOUBLE,
    status               STRING,
    cancelled_at         TIMESTAMP
) USING iceberg
PARTITIONED BY (days(created_at));

-- Silver quotes (bảng >= 100GB, processing/spark/silver_quotes.py): lượt xem giá + số phòng mở bán của ô
CREATE TABLE IF NOT EXISTS lake.silver.stg_quotes (
    quote_id      BIGINT,
    quoted_at     TIMESTAMP,
    hotel_id      BIGINT,
    room_type     STRING,
    stay_date     TIMESTAMP,
    nights        BIGINT,
    rate_plan     STRING,
    price         DOUBLE,
    available     BOOLEAN,
    booked        BOOLEAN,
    rooms         INT
) USING iceberg
PARTITIONED BY (days(quoted_at));

-- 2) Compaction + z-order trong 1 lần ghi lại: mỗi ngày 16 shard + các lần chạy lại sinh nhiều file nhỏ -> gom thành
--    file 64MB, đồng thời sắp theo z-order (hotel_id, checkin) vì query hay lọc cùng lúc khách sạn và ngày nhận phòng
--    -> min/max stats chặt hơn, bỏ được nhiều file hơn. Chạy riêng binpack rồi sort thì dữ liệu bị ghi lại 2 lần.
--    rewrite-all: mỗi partition ngày chỉ 1–3 file (MERGE copy-on-write, distribution-mode hash) nên ngưỡng mặc định
--    min-input-files = 5 không bao giờ đạt và lệnh không làm gì; đổi lại mỗi lần chạy ghi lại cả bảng (chạy khi cần).
CALL lake.system.rewrite_data_files(
    table      => 'silver.stg_bookings',
    strategy   => 'sort',
    sort_order => 'zorder(hotel_id, checkin)',
    options    => map('target-file-size-bytes', '67108864', 'rewrite-all', 'true')
);

-- Bảng lớn nhất (stg_quotes ~104GB/năm): sắp theo khoá join của bài skew
CALL lake.system.rewrite_data_files(
    table      => 'silver.stg_quotes',
    strategy   => 'sort',
    sort_order => 'zorder(hotel_id, stay_date)',
    options    => map('target-file-size-bytes', '67108864', 'rewrite-all', 'true')
);

-- 3) Dọn snapshot cũ để không giữ file rác sau compaction: giữ 7 ngày gần nhất (mốc tính lúc chạy, không viết cứng)
CALL lake.system.expire_snapshots(table => 'silver.stg_bookings', older_than => current_timestamp() - INTERVAL 7 DAYS);
CALL lake.system.expire_snapshots(table => 'silver.stg_quotes', older_than => current_timestamp() - INTERVAL 7 DAYS);

-- Kiểm tra hiệu quả: số file và kích thước trung bình
SELECT count(*) AS num_files, avg(file_size_in_bytes) / 1024 / 1024 AS avg_mb
FROM lake.silver.stg_bookings.files;
