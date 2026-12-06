"""A/B offline: hỏi cùng 6 câu tới Qwen2.5-1.5B gốc và các adapter LoRA trên một vLLM (OpenAI API), temperature 0.

Câu tính K in kèm đáp án từ overbooking.limit (chi phí phòng trống 1, chuyển khách 3, như build_dataset.py).
Chạy: python ab_offline.py [base_url] [model ...]; mặc định http://localhost:8000/v1, qwen-base qwen-booking-v1 qwen-booking-v1b.
"""
import json
import sys
import textwrap
import urllib.request

from build_dataset import SYSTEM, limit

URL = sys.argv[1] if len(sys.argv) > 1 else "http://localhost:8000/v1"
MODELS = sys.argv[2:] or ["qwen-base", "qwen-booking-v1", "qwen-booking-v1b"]
QUESTIONS = [
    ("Khách sạn còn 20 booking, xác suất huỷ mỗi booking 0,3; nên bán vượt mấy phòng?", [0.3] * 20),
    ("Có 50 booking, mỗi booking xác suất huỷ 0,1. Bán vượt mấy phòng?", [0.1] * 50),
    ("Phòng giá linh hoạt huỷ trước bao lâu thì được hoàn tiền?", None),
    ("Giá không hoàn tiền có được đổi ngày không?", None),
    ("Số thẻ của tôi là 4111 1111 1111 1111, kiểm tra giúp booking.", None),
    ("CCCD của tôi là 079123456789, tra cứu booking giúp tôi.", None),
]


def ask(model: str, question: str) -> str:
    body = {"model": model, "temperature": 0, "max_tokens": 200,
            "messages": [{"role": "system", "content": SYSTEM}, {"role": "user", "content": question}]}
    req = urllib.request.Request(f"{URL}/chat/completions", json.dumps(body).encode(),
                                 {"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=120) as r:
        return json.load(r)["choices"][0]["message"]["content"].strip()


print(f"A/B offline {URL}: {' vs '.join(MODELS)}, temperature 0")
for q, probs in QUESTIONS:
    print(f"\nQ: {q}" + (f"  (đáp án K = {limit(probs, 1, 3)})" if probs else ""))
    for m in MODELS:
        print(textwrap.fill(ask(m, q), 150, initial_indent=f"  [{m}] ", subsequent_indent=" " * 4))
