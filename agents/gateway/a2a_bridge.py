"""MCP bridge cho coordinator-agent gọi data-agent và policy-agent qua A2A của agentgateway.

Thay vì kagent gọi thẳng pod agent con trong cluster (bỏ qua gateway), coordinator-agent gọi tool MCP
`delegate_data_agent` / `delegate_policy_agent` -> agentgateway (/mcp-a2a) -> a2a-bridge ->
agentgateway (/a2a/<agent>/) kèm JWT của coordinator-agent và OTel traceparent.
HITL: policy-agent dừng ở input-required thì bridge giữ (agent, task_id, context_id) dưới 1 mã ngắn và trả mã đó.
Quyết định chỉ gửi được qua tool riêng resolve_policy_approval, mà coordinator-agent đặt requireApproval: kagent buộc
người bấm duyệt trước khi tool chạy, LLM không tự duyệt được. Bridge gửi {decision_type} vào đúng task qua route riêng
của bản giữ task (/a2a/policy-agent-v1|v2), không qua route chia 50/50.
"""
import json
import os
import secrets
import uuid
from contextlib import asynccontextmanager

import httpx
from fastapi import FastAPI
from mcp.server.fastmcp import FastMCP
from mcp.server.transport_security import TransportSecuritySettings
from opentelemetry import trace

GATEWAY_BASE = os.environ.get("GATEWAY_BASE", "http://agentgateway.gateway.svc.cluster.local:3000").rstrip("/")
COORDINATOR_AUTH = os.environ.get("COORDINATOR_AUTH", "")

mcp = FastMCP(
    "coordinator-a2a",
    stateless_http=True,
    streamable_http_path="/",
    transport_security=TransportSecuritySettings(enable_dns_rebinding_protection=False),
)
http = httpx.AsyncClient(timeout=60.0)

# task đang chờ duyệt: mã ngắn -> (bản policy-agent giữ task, task_id, context_id, lời gọi chờ duyệt)
# shortcut: nằm trong RAM của 1 replica a2a-bridge, pod restart thì mất mã (hỏi lại từ đầu); nhiều replica thì cần Redis
PENDING: dict[str, tuple[str, str, str, str]] = {}


def _extract_a2a_text(res: dict) -> str:
    """Rút văn bản trả lời từ Task A2A (artifacts, nếu không có thì status.message)."""
    parts: list[str] = []
    for art in res.get("artifacts") or []:
        parts += [p["text"] for p in art.get("parts") or [] if p.get("text")]
    if not parts:
        msg = (res.get("status") or {}).get("message") or {}
        parts = [p["text"] for p in msg.get("parts") or [] if p.get("text")]
    return "\n".join(parts).strip() or str(res)


def _pending_call(res: dict) -> str | None:
    """Lời gọi tool đang chờ duyệt: kagent gửi yêu cầu duyệt dạng data part function_call, không có text."""
    msgs = [(res.get("status") or {}).get("message") or {}] + list(reversed(res.get("history") or []))
    for p in (p for m in msgs for p in reversed(m.get("parts") or [])):
        call = p.get("data") if p.get("kind") == "data" else None
        if (p.get("metadata") or {}).get("kagent_type") == "function_call" and isinstance(call, dict) and call.get("name"):
            call = (call.get("args") or {}).get("originalFunctionCall") or call   # ADK bọc lời gọi gốc khi xin duyệt
            return f"{call.get('name')}({json.dumps(call.get('args') or {}, ensure_ascii=False)})"
    return None


def _variant(res: dict) -> str:
    """Bản policy-agent đã trả lời (metadata kagent_app_name của kagent, bản v2 có hậu tố v2)."""
    app = ((res.get("metadata") or {}).get("kagent_app_name") or "").replace("_", "-")
    return "policy-agent-v2" if app.endswith("v2") else "policy-agent-v1"


async def _call_a2a(route: str, parts: list[dict], task_id: str | None = None, context_id: str | None = None) -> dict:
    """message/send tới agentgateway (/a2a/<route>/) kèm JWT của coordinator-agent; trả Task A2A (result).
    JSON-RPC báo lỗi bằng HTTP 200 + trường error (vd taskId không còn): nâng thành exception thay vì trả {}."""
    message = {"role": "user", "messageId": str(uuid.uuid4()), "parts": parts}
    if task_id:
        message["taskId"] = task_id
    if context_id:
        message["contextId"] = context_id
    body = {"jsonrpc": "2.0", "id": str(uuid.uuid4()), "method": "message/send", "params": {"message": message}}
    headers = {"Content-Type": "application/json"}
    if COORDINATOR_AUTH:
        headers["Authorization"] = COORDINATOR_AUTH
    resp = await http.post(f"{GATEWAY_BASE}/a2a/{route}/", json=body, headers=headers)
    resp.raise_for_status()
    payload = resp.json()
    if payload.get("error"):
        raise RuntimeError(f"A2A {route}: {payload['error'].get('message', payload['error'])}")
    return payload.get("result") or {}


def _answer(res: dict, agent: str) -> str:
    """Task dừng ở input-required (requireApproval của kagent): cất (agent, task_id, context_id) dưới mã ngắn, trả mã
    và lời gọi chờ duyệt; nếu chỉ trả văn bản thì coordinator kết thúc và lệnh duyệt mở task mới."""
    if (res.get("status") or {}).get("state") != "input-required":
        return _extract_a2a_text(res)
    call = _pending_call(res) or _extract_a2a_text(res)
    pid = secrets.token_hex(3)
    PENDING[pid] = (agent, res.get("id"), res.get("contextId"), call)
    return (f"[CẦN DUYỆT] mã={pid}: chờ duyệt lời gọi {call}\n"
            f"Gọi resolve_policy_approval(pending_id='{pid}', decision='approve' hoặc 'reject') theo ý người dùng; "
            "hệ thống sẽ hỏi người dùng bấm duyệt trước khi chạy.")


@mcp.tool()
async def delegate_data_agent(question: str) -> str:
    """Chuyển câu hỏi về lịch sử khách hàng và nhu cầu khách sạn tới data-agent qua A2A Gateway."""
    return _extract_a2a_text(await _call_a2a("data-agent", [{"kind": "text", "text": question}]))


@mcp.tool()
async def delegate_policy_agent(question: str) -> str:
    """Chuyển câu hỏi về xác suất huỷ, chính sách hoàn tiền hoặc overbooking tới policy-agent qua A2A Gateway.
    Kết quả [CẦN DUYỆT] kèm mã: dùng resolve_policy_approval với mã đó."""
    res = await _call_a2a("policy-agent", [{"kind": "text", "text": question}])   # route A/B 50/50
    return _answer(res, _variant(res))


@mcp.tool()
async def resolve_policy_approval(pending_id: str, decision: str) -> str:
    """Gửi quyết định approve / reject của người dùng cho lời gọi policy-agent đang chờ duyệt (mã từ [CẦN DUYỆT]).
    coordinator-agent đặt requireApproval cho tool này: kagent dừng chờ người bấm duyệt trước khi tool chạy."""
    decision = decision.strip().lower()
    if decision not in ("approve", "reject"):
        return "decision chỉ nhận 'approve' hoặc 'reject'."
    pending = PENDING.get(pending_id.strip())
    if pending is None:
        return f"Không có lời gọi nào chờ duyệt với mã {pending_id!r} (đã xử lý, sai mã, hoặc bridge đã khởi động lại)."
    agent, task_id, context_id, _ = pending
    res = await _call_a2a(agent, [{"kind": "data", "data": {"decision_type": decision}}], task_id, context_id)
    if (res.get("status") or {}).get("state") != "input-required":
        PENDING.pop(pending_id.strip(), None)
    return _answer(res, agent)


@asynccontextmanager
async def lifespan(app: FastAPI):
    async with mcp.session_manager.run():
        yield
    await http.aclose()


app = FastAPI(title="a2a-bridge", lifespan=lifespan)
app.mount("/mcp", mcp.streamable_http_app())


@app.get("/healthz")
async def healthz() -> dict:
    return {"status": "ok"}


if os.environ.get("OTEL_EXPORTER_OTLP_ENDPOINT"):
    from opentelemetry.exporter.otlp.proto.grpc.trace_exporter import OTLPSpanExporter
    from opentelemetry.instrumentation.fastapi import FastAPIInstrumentor
    from opentelemetry.instrumentation.httpx import HTTPXClientInstrumentor
    from opentelemetry.sdk.resources import Resource
    from opentelemetry.sdk.trace import TracerProvider
    from opentelemetry.sdk.trace.export import BatchSpanProcessor

    provider = TracerProvider(resource=Resource.create({"service.name": "a2a-bridge"}))
    provider.add_span_processor(BatchSpanProcessor(OTLPSpanExporter()))
    trace.set_tracer_provider(provider)
    FastAPIInstrumentor.instrument_app(app, excluded_urls="healthz")
    HTTPXClientInstrumentor().instrument_client(http)
