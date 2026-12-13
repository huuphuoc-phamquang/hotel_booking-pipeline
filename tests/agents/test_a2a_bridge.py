"""Test agents/gateway/a2a_bridge.py: HITL đi qua coordinator giữ đúng task, lượt duyệt về đúng bản policy-agent.

respx giả agentgateway; kiểm request bridge gửi (route, parts, taskId/contextId) và văn bản trả cho coordinator.
"""
import json

import httpx
import respx

import a2a_bridge

GW = a2a_bridge.GATEWAY_BASE


def _task(state, app="kagent__NS__policy_agent", text="Cần duyệt apply_overbooking(8528, 2025-01-29, k=2)"):
    msg = {"parts": [{"kind": "text", "text": text}]}
    return {"result": {"id": "t-1", "contextId": "c-1", "status": {"state": state, "message": msg},
                       "metadata": {"kagent_app_name": app}}}


@respx.mock
async def test_input_required_keeps_task_and_variant():
    respx.post(f"{GW}/a2a/policy-agent/").mock(return_value=httpx.Response(200, json=_task("input-required",
                                                                                           "kagent__NS__policy_agent_v2")))
    out = await a2a_bridge.delegate_policy_agent("Áp dụng bán vượt 2 phòng cho khách sạn 8528 đêm 2025-01-29")
    assert out.startswith("[CẦN DUYỆT] agent=policy-agent-v2 task_id=t-1 context_id=c-1")


@respx.mock
async def test_input_required_shows_pending_tool_call():
    # đúng cấu trúc kagent trên GKE: yêu cầu duyệt là data part adk_request_confirmation bọc lời gọi gốc
    call = {"id": "adk-1", "name": "adk_request_confirmation", "args": {
        "originalFunctionCall": {"id": "c1", "name": "apply_overbooking",
                                 "args": {"hotel_id": 8528, "stay_date": "2025-01-29", "k": 1}},
        "toolConfirmation": {"hint": "Tool 'apply_overbooking' requires approval before execution.", "confirmed": False}}}
    task = {"result": {"id": "t-1", "contextId": "c-1", "metadata": {"kagent_app_name": "kagent__NS__policy_agent"},
                       "status": {"state": "input-required", "message": {"parts": [
                           {"kind": "data", "data": call, "metadata": {"kagent_type": "function_call"}}]}}}}
    respx.post(f"{GW}/a2a/policy-agent/").mock(return_value=httpx.Response(200, json=task))
    out = await a2a_bridge.delegate_policy_agent("Áp dụng K=1 cho khách sạn 8528 đêm 2025-01-29")
    assert out.splitlines()[:2] == [
        "[CẦN DUYỆT] agent=policy-agent-v1 task_id=t-1 context_id=c-1",
        'Chờ duyệt lời gọi apply_overbooking({"hotel_id": 8528, "stay_date": "2025-01-29", "k": 1})']


@respx.mock
async def test_completed_returns_text_only():
    respx.post(f"{GW}/a2a/policy-agent/").mock(return_value=httpx.Response(200, json=_task("completed", text="Huỷ free")))
    assert await a2a_bridge.delegate_policy_agent("Giá linh hoạt huỷ tới khi nào?") == "Huỷ free"


@respx.mock
async def test_decision_goes_to_same_variant_and_task():
    route = respx.post(f"{GW}/a2a/policy-agent-v2/").mock(
        return_value=httpx.Response(200, json=_task("completed", text="Đã áp dụng K=2")))
    out = await a2a_bridge.delegate_policy_agent(decision="approve", agent="policy-agent-v2", task_id="t-1",
                                                 context_id="c-1")
    msg = json.loads(route.calls.last.request.content)["params"]["message"]
    assert (msg["taskId"], msg["contextId"]) == ("t-1", "c-1")
    assert msg["parts"] == [{"kind": "data", "data": {"decision_type": "approve"}}]
    assert out == "Đã áp dụng K=2"


@respx.mock
async def test_bad_decision_args_not_sent():
    route = respx.post(url__regex=rf"{GW}/a2a/.*").mock(return_value=httpx.Response(200, json=_task("completed")))
    for kw in ({"decision": "yes", "agent": "policy-agent-v1", "task_id": "t", "context_id": "c"},
               {"decision": "approve", "agent": "data-agent", "task_id": "t", "context_id": "c"},
               {"decision": "reject", "agent": "policy-agent-v1", "task_id": "", "context_id": "c"}):
        assert (await a2a_bridge.delegate_policy_agent(**kw)).startswith("Thiếu hoặc sai")
    assert not route.called
