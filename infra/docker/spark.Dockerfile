# Image Spark cho DP1/DP2 và bài skew (Airflow SparkSubmitOperator, master k8s://). Build từ gốc repo:
#   docker build -f infra/docker/spark.Dockerfile -t REGISTRY/data/spark-booking:TAG .
# Catalog Iceberg `lake` = REST catalog Lakekeeper (REST client có sẵn trong iceberg-spark-runtime), dữ liệu trên MinIO
# qua s3a; cấu hình ở orchestration/dags/spark_conf.py, khoá MinIO/Postgres từ Connection. JDBC vẫn dùng cho Gold.
FROM apache/spark:3.5.6-scala2.12-java17-python3-ubuntu
USER root
# curl -f + sha1 của Maven: ADD <url> từng để lại jar 0 byte mà build vẫn qua (lỗi chỉ lộ khi job chạy)
RUN set -e; cd /opt/spark/jars; M=https://repo1.maven.org/maven2; \
    for j in org/apache/iceberg/iceberg-spark-runtime-3.5_2.12/1.9.2/iceberg-spark-runtime-3.5_2.12-1.9.2.jar \
             org/apache/hadoop/hadoop-aws/3.3.4/hadoop-aws-3.3.4.jar \
             com/amazonaws/aws-java-sdk-bundle/1.12.262/aws-java-sdk-bundle-1.12.262.jar \
             org/postgresql/postgresql/42.7.7/postgresql-42.7.7.jar; do \
      f=$(basename $j); curl -fsSL -o $f $M/$j; \
      echo "$(curl -fsSL $M/$j.sha1)  $f" | sha1sum -c -; chmod 644 $f; \
    done
COPY processing/spark/ /opt/jobs/
# silver_bookings.ensure_tables đọc DDL Silver từ file này (cạnh job)
COPY warehouse/storage/lakehouse.sql /opt/jobs/lakehouse.sql
USER spark
