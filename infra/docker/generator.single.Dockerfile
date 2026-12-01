# Bản 1 stage để so kích thước với infra/docker/generator.Dockerfile (multistage): python:3.12 đầy đủ + build-essential sẵn trong image.
# docker build -f infra/docker/generator.single.Dockerfile -t booking-generator:single .   (từ gốc repo)
FROM python:3.12
WORKDIR /app
COPY ingestion/requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY ingestion/generator/ ./generator/
ENTRYPOINT ["python", "-m", "generator.offline_gen"]
