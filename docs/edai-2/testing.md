# Validation & verification

Unit test, phân lớp tương đương và giá trị biên (EP/BVA), mutation test, property-based test và load test.

<a id="edai-2-28"></a>
## Unit test với Test Coverage > 90%

`tests/serving/test_server.py` và `tests/serving/test_cancel_risk.py` kiểm Web API của `booking-mcp` bằng fixture, monkeypatch và respx (giả Feast và KServe); `tests/serving/test_overbooking.py` kiểm hàm tính `K`.

Chạy kiểm thử trong container (`python:3.12-slim`): `54` test đạt (`15,99 s`), tổng coverage `95,26%` (`serving/mcp_server/server.py` `95%`, `serving/mcp_server/overbooking.py` `100%`; trên Jenkins Build #19 toàn bộ suite đạt `79` test pass, coverage `96%`–`100%`).

![Unit test và EP/BVA đạt 54/54 test, coverage 95,26%](../images/edai-2/pytest-coverage.png)

*Chú thích: Kết quả chạy pytest trong container `python:3.12-slim`: `54/54` test đạt trong `15,99 s`, tổng coverage đạt `95,26%` (`overbooking.py` 100%, `server.py` 95%).*

<a id="edai-2-29"></a>
## Thiết kế test theo Equivalence Partitioning & Boundary Value Analysis

Test tham số hoá theo các lớp tương đương và giá trị biên: xác suất trong `[0, 1]` trả về từ KServe, `booking_id`, và `K` (`p = 0` hoặc `1`, không có booking, chi phí `≤ 0`). `tests/serving/test_overbooking.py` dùng Hypothesis để đối chiếu `K` với định nghĩa trực tiếp.

Các test `tests/serving/test_overbooking.py` đều đạt trong lần chạy `54/54` ở trên (ảnh kết quả mục `#edai-2-28`) và trên Jenkins Build #19.
Chạy riêng `pytest tests/serving/test_overbooking.py -v`: 19/19 test đạt, mỗi lớp tương đương và giá trị biên là một case của
`parametrize` ([`test_overbooking.py`](../../tests/serving/test_overbooking.py#L26-L48)).

![EP/BVA: các lớp tương đương và giá trị biên trong parametrize](../images/edai-2/ep-bva-parametrize.png)

*Chú thích: Đoạn mã `@pytest.mark.parametrize` trong `tests/serving/test_overbooking.py` thiết kế các ca kiểm thử theo Phân lớp tương đương (EP) và Giá trị biên (BVA).*

![EP/BVA: 19 case parametrize của test_overbooking.py](../images/edai-2/ep-bva-pytest.png)

*Chú thích: Kết quả chạy `pytest tests/serving/test_overbooking.py -v`: toàn bộ `19/19` test case EP/BVA và oracle đều đạt `PASSED`.*

<a id="edai-2-30"></a>
## Kiểm thử đột biến (Mutation Testing) với mutmut

Jenkins chạy mutmut chỉ trên các file thay đổi; `ci/check_mutation_score.py` chặn build khi score dưới
80%.

Mutmut chạy cục bộ trong container `python:3.12-slim` với `requirements-dev.txt`, chỉ mutate
`serving/mcp_server/overbooking.py` (file có logic thay đổi gần nhất); đây là lần chạy cục bộ. Trong 46 mutant,
test giết 40 và để sống 6, **mutation score đạt 87,0%** (ngưỡng 80%). Cả 6 mutant sống sót không làm đổi hành vi của `limit`:

- 2 mutant chỉ đổi chuỗi thông báo của `ValueError`.
- 2 mutant đổi epsilon `1e-12` thành `-1e-12` hoặc `2e-12`; mức chênh này quá nhỏ để làm đổi K.
- Mutant `len(probs) + 2` lấy thêm phần tử cuối của `below` (bằng 1). Hai chi phí đều dương nên `ratio` < 1, phần tử này
  không thoả điều kiện và kết quả giữ nguyên.
- Mutant thay `<=` bằng `<` chỉ khác khi `P(N < k)` bằng đúng `ratio + 1e-12`; bộ test không có trường hợp nào như vậy.

![mutmut trên overbooking.py: score 87,0%](../images/edai-2/mutmut-overbooking.png)

*Chú thích: Kết quả chạy `mutmut` cục bộ trên `serving/mcp_server/overbooking.py`: trong `46` mutant (lỗi giả) được sinh ra, bộ test giết `40` và chỉ để sống `6` — đạt **mutation score 87,0%** (vượt ngưỡng 80%).*

Trên Jenkins Build #26, stage `Test` chỉ mutate file thay đổi từ build thành công gần nhất (`serving/mcp_server/overbooking.py`):
41/47 mutant bị diệt, 6 sống, mutation score 87,2%, qua ngưỡng 80%.

![Jenkins: mutmut chỉ chạy trên file thay đổi](../images/edai-2/jenkins-mutmut-start.png)

*Chú thích: Console log Jenkins Build #26 cho thấy stage `Test` tự động phát hiện đúng file thay đổi từ commit trước (`serving/mcp_server/overbooking.py`) để chạy `mutmut` có chọn lọc.*

![Jenkins: mutation score 87,2% trên 47 mutant](../images/edai-2/jenkins-mutmut-score.png)

*Chú thích: Console log Jenkins Build #26 xác nhận kết quả `mutmut`: `41/47` mutant bị diệt (`6` sống), đạt **mutation score 87,2%** và vượt qua cổng kiểm tra `check_mutation_score.py --min 0.8`.*

<a id="edai-2-31"></a>
## Kiểm thử tính bất biến (Idempotency) với Hypothesis

Hypothesis kiểm hai property: `test_predict_tool_idempotent` (tool MCP) và `test_cancel_risk_idempotent`
(REST). Cùng một booking gọi hai lần phải cho cùng kết quả.

Chạy kiểm thử (`pytest tests/ -k idempotent`): cả 2 property test đều vượt qua **50 ví dụ sinh ngẫu nhiên mỗi test** với **0 lỗi** (giả lập Feast và KServe bằng `respx`).

![Hypothesis: 2 test idempotent](../images/edai-2/hypothesis-idempotent.png)

*Chú thích: Kết quả chạy `pytest tests/ -k idempotent --hypothesis-show-statistics`: cả 2 property test (`test_predict_tool_idempotent`, `test_cancel_risk_idempotent`) vượt qua `50` ví dụ sinh ngẫu nhiên mỗi test, 0 lỗi.*

Ngoài ra, kiểm thử symbolic execution bằng `hypothesis-crosshair` (`@settings(backend="crosshair", max_examples=15)`) cho hàm `limit` trong [`serving/mcp_server/overbooking.py`](../../serving/mcp_server/overbooking.py) đạt **15/15 ví dụ, 0 lỗi phản chứng** (`0 <= K <= rooms`).

![Hypothesis với backend CrossHair trên overbooking.limit](../images/edai-2/crosshair-hypothesis.png)

*Chú thích: Kiểm chứng bằng Symbolic Execution (`hypothesis-crosshair`) trên `overbooking.limit`: vượt qua `15/15` ví dụ với 0 phản chứng cho bất biến `0 <= K <= rooms`.*

<a id="edai-2-32"></a>
## Kiểm thử tải (Load Test) Web API với Locust

[`tests/load/locustfile.py`](../../tests/load/locustfile.py) chạy trên GKE (**100 user**, tăng 10 user/s, **5 phút**, 1 replica `booking-mcp`), gửi tải vào `POST /v1/cancel-risk` (đọc Feast online → gọi KServe) và `/healthz`; báo cáo SLA xuất tại [locust_sla_report.html](locust_sla_report.html).

| Endpoint | Request | Lỗi | RPS | p50 | p95 | p99 | Max |
|---|---|---|---|---|---|---|---|
| `POST /v1/cancel-risk` | 17.511 | 0 | 58,4 | 1.100 ms | 2.400 ms | 3.600 ms | 5.342 ms |
| `GET /healthz` | 3.548 | 0 | 11,8 | 4 ms | 14 ms | 110 ms | 497 ms |
| Tổng | 21.059 | 0 | 70,3 | 1.000 ms | 2.400 ms | 3.400 ms | 5.342 ms |

Toàn bộ **21.059 request** hoàn tất với **0% lỗi** (đỉnh ~80 req/s trên Grafana, không có lỗi 5xx). Trace Jaeger chỉ ra nút cổ chai nằm ở hai lần đọc Feast online (~98% latency, trong khi KServe chỉ mất ~7,5 ms), định hướng tối ưu bằng tăng replica, connection pool và index bảng online.

![Locust: thống kê request và latency](../images/edai-2/locust-report.png)

*Chú thích: Báo cáo Locust load test (100 user, 5 phút, 1 replica `booking-mcp`): xử lý `21.059` request (`70,3 RPS`) với **0% lỗi** (`POST /v1/cancel-risk` p50 `1.100 ms`, p95 `2.400 ms`).*

![Grafana: booking-mcp trong lúc load test](../images/edai-2/grafana-locust.png)

*Chú thích: Dashboard Grafana quan sát `booking-mcp` trong lúc chịu tải Locust: lưu lượng đạt đỉnh ~`80 req/s` và panel lỗi `5xx` hoàn toàn trống (không có lỗi).*

