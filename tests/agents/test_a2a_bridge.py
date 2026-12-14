"""Test agents/gateway/a2a_bridge.py: HITL đi qua coordinator giữ đúng task, quyết định chỉ gửi qua tool riêng
resolve_policy_approval (coordinator đặt requireApproval) và về đúng bản policy-agent đang giữ task.

respx giả agentgateway; kiểm request bridge gửi (route, parts, taskId/contextId) và văn bản trả cho coordinator.
"""
import json
import re

import httpx
import pytest
import respx

import a2a_bridge

GW = a2a_bridge.GATEWAY_BASE
# đúng cấu trúc kagent trên GKE: yêu cầu duyệt là data part adk_request_confirmation bọc lời gọi gốc
CONFIRM = {"id": "adk-1", "name": "adk_request_confirmation", "args": {
    "originalFunctionCall": {"id": "c1", "name": "apply_overbooking",
                             "args": {"hotel_id": 8528, "stay_date": "2025-01-29", "k": 1}},
    "toolConfirmation": {"hint": "Tool 'apply_overbooking' requires approval before execution.", "confirmed": False}}}


def _task(state, app="kagent__NS__policy_agent", text="Đã áp dụng K=1"):
    parts = ([{"kind": "data", "data": CONFIRM, "metadata": {"kagent_type": "function_call"}}]
             if state == "input-required" else [{"kind": "text", "text": text}])
    return {"jsonrpc": "2.0", "id": "1", "result": {"id": "t-1", "contextId": "c-1", "metadata": {"kagent_app_name": app},
                                                    "status": {"state": state, "message": {"parts": parts}}}}


@pytest.fixture(autouse=True)
def _clear_pending():
    a2a_bridge.PENDING.clear()


async def _ask_until_pending(app):
    respx.post(f"{GW}/a2a/policy-agent/").mock(return_value=httpx.Response(200, json=_task("input-required", app)))
    out = await a2a_bridge.delegate_policy_agent("Áp dụng K=1 cho khách sạn 8528 đêm 2025-01-29")
    return out, re.search(r"mã=(\w+)", out)[1]


@respx.mock
async def test_input_required_returns_code_and_pending_call_not_ids():
    out, pid = await _ask_until_pending("kagent__NS__policy_agent")
    assert out.splitlines()[0] == (f'[CẦN DUYỆT] mã={pid}: chờ duyệt lời gọi apply_overbooking('
                                   '{"hotel_id": 8528, "stay_date": "2025-01-29", "k": 1})')
    assert "t-1" not in out and "c-1" not in out           # LLM không cần (và không được) chép UUID
    assert a2a_bridge.PENDING[pid][:3] == ("policy-agent-v1", "t-1", "c-1")


@respx.mock
async def test_completed_returns_text_only():
    respx.post(f"{GW}/a2a/policy-agent/").mock(return_value=httpx.Response(200, json=_task("completed", text="Huỷ free")))
    assert await a2a_bridge.delegate_policy_agent("Giá linh hoạt huỷ tới khi nào?") == "Huỷ free"
    assert not a2a_bridge.PENDING


@respx.mock
async def test_decision_goes_to_same_variant_and_task_then_clears():
    _, pid = await _ask_until_pending("kagent__NS__policy_agent_v2")
    route = respx.post(f"{GW}/a2a/policy-agent-v2/").mock(return_value=httpx.Response(200, json=_task("completed")))
    out = await a2a_bridge.resolve_policy_approval(pid, " Approve ")       # LLM viết hoa / thừa khoảng trắng vẫn nhận
    msg = json.loads(route.calls.last.request.content)["params"]["message"]
    assert (msg["taskId"], msg["contextId"]) == ("t-1", "c-1")
    assert msg["parts"] == [{"kind": "data", "data": {"decision_type": "approve"}}]
    assert out == "Đã áp dụng K=1" and pid not in a2a_bridge.PENDING


@respx.mock
async def test_bad_decision_or_unknown_code_not_sent():
    route = respx.post(url__regex=rf"{GW}/a2a/.*").mock(return_value=httpx.Response(200, json=_task("completed")))
    assert (await a2a_bridge.resolve_policy_approval("abc123", "yes")).startswith("decision chỉ nhận")
    assert (await a2a_bridge.resolve_policy_approval("abc123", "approve")).startswith("Không có lời gọi")
    assert not route.called


@respx.mock
async def test_jsonrpc_error_raises_instead_of_empty_answer():
    _, pid = await _ask_until_pending("kagent__NS__policy_agent")
    respx.post(f"{GW}/a2a/policy-agent-v1/").mock(return_value=httpx.Response(
        200, json={"jsonrpc": "2.0", "id": "1", "error": {"code": -32001, "message": "Task not found"}}))
    with pytest.raises(RuntimeError, match="Task not found"):
        await a2a_bridge.resolve_policy_approval(pid, "reject")
    assert pid in a2a_bridge.PENDING                       # lỗi thì giữ mã, người dùng thử lại được
