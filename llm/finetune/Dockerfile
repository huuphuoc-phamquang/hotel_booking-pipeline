# Image fine-tune LoRA qwen-booking, chạy trên node gpu-l4 (job.yaml). Build từ gốc repo:
#   docker build -f llm/finetune/Dockerfile -t REGISTRY/llm/finetune:TAG .
FROM pytorch/pytorch:2.5.1-cuda12.4-cudnn9-runtime
WORKDIR /app/llm/finetune
RUN pip install --no-cache-dir transformers==4.56.2 trl==0.23.0 peft==0.17.1 datasets==4.1.1 accelerate==1.10.1 \
    minio==7.2.20 numpy
# build_dataset.py nạp hàm limit từ ../../serving/mcp_server, giữ đúng bố cục thư mục như trong repo
COPY serving/mcp_server/overbooking.py /app/serving/mcp_server/overbooking.py
COPY llm/finetune/*.py ./
