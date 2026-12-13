"""Symbolic execution (hypothesis-crosshair) cho overbooking.limit: bất biến 0 <= K <= số booking đang giữ phòng.

CrossHair tự sinh đầu vào (danh sách xác suất, 2 chi phí) thay vì chỉ lấy mẫu ngẫu nhiên; numpy là C extension nên
CrossHair cụ thể hoá giá trị ở đó, phần Python quanh numpy vẫn được khám phá.
Chạy: pip install "hypothesis[crosshair]" && pytest tests/serving/test_overbooking_crosshair.py
"""
import pytest

pytest.importorskip("hypothesis_crosshair_provider")
pytest.importorskip("crosshair")                  # provider cài dở (thiếu crosshair-tool) thì backend không có
from hypothesis import given, settings  # noqa: E402
from hypothesis import strategies as st  # noqa: E402

from overbooking import limit  # noqa: E402


@settings(backend="crosshair", max_examples=15, deadline=None)
@given(st.lists(st.floats(0, 1), max_size=40), st.floats(0.01, 10), st.floats(0.01, 10))
def test_limit_bounded_by_bookings(probs, c_spoil, c_walk):
    assert 0 <= limit(probs, c_spoil, c_walk) <= len(probs)
