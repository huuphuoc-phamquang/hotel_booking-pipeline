-- Index cho data warehouse (PostgreSQL, schema gold): psql -f warehouse/storage/warehouse_index.sql
-- Rubric edai-1 › Data Storage › How to optimize your data storage (warehouse): indexing.
-- Proof: docs/edai-1/data_storage.md ghi EXPLAIN ANALYZE trước và sau khi tạo index.

-- Query hay chạy: số đêm đã bán của 1 khách sạn trong tháng (dashboard revenue management). Lọc theo hotel_id qua
-- dim_hotel: SCD2 cho mỗi lần đổi giá 1 hotel_key, lọc 1 hotel_key sẽ bỏ sót booking của các phiên bản khác.
EXPLAIN ANALYZE
SELECT h.hotel_id, sum(f.nights) AS room_nights, sum(f.amount) AS revenue
FROM gold.fact_bookings f JOIN gold.dim_hotel h USING (hotel_key)
WHERE h.hotel_id = 1024 AND f.checkin_date BETWEEN '2025-03-01' AND '2025-03-31' AND f.status = 'confirmed'
GROUP BY h.hotel_id;

-- B-tree composite index: cột lọc bằng (=) đặt trước, cột lọc khoảng đặt sau
CREATE INDEX IF NOT EXISTS idx_fact_bookings_hotel_checkin
    ON gold.fact_bookings (hotel_key, checkin_date);

-- Index hotel_key -> hotel_id của dim (join ở query trên); partial unique index dòng hiện hành đã có ở gold_schema.sql
CREATE INDEX IF NOT EXISTS idx_dim_hotel_id ON gold.dim_hotel (hotel_id, hotel_key);

ANALYZE gold.fact_bookings;
