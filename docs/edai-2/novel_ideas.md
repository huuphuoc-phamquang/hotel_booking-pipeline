# Novel ideas (edai-2)

Mỗi ý tưởng gồm bài toán đặt ra, giải pháp triển khai và kết quả kiểm chứng thực tế.

<a id="edai-2-56"></a>
## Idea 1: Đánh giá calibration và sai số quyết định K so với xác suất thật

Generator ghi lại xác suất huỷ thật $p$ của từng booking vào bucket `truth` (nằm ngoài landing). Khi đối chiếu (`join`) với `gold.booking_risk`, hệ thống đo được ngay Brier score, độ lệch calibration (reliability theo decile) và sai số số phòng bán vượt $K$ (so sánh $K$ tính từ xác suất model với $K$ tính từ $p$ thật) trước và sau khi retrain, không cần chờ 90 ngày chín nhãn.

1. **Thí nghiệm cục bộ (`notebooks/cancel_risk.ipynb`, đủ nhãn `2025-02` → `2025-08`):**

Lệch calibration v1 tăng từ 0,0009 trước drift lên 0,127 sau drift `2025-06-01`, sai số K trung bình từ 0,30 lên 1,62
phòng; v2 retrain đưa về 0,0008 và 0,36.

![Notebook ô 3: v1 trước drift](../images/edai-2/idea1-nb-v1.png)

![Notebook ô 5: sai số K của v1 trước drift](../images/edai-2/idea1-nb-v1-k.png)

![Notebook ô 6: v1 và v2 sau drift](../images/edai-2/idea1-nb-drift.png)

![Notebook ô 8: sai số K sau drift](../images/edai-2/idea1-nb-drift-k.png)

*Chú thích: Output đã lưu của các ô 3, 5, 6, 8 trong `notebooks/cancel_risk.ipynb`: lệch calibration và Brier so với $p$ thật (ô 3, 6), sai số K trên các ô hotel × đêm có ≥ 5 booking (ô 5, 8).*

Trước drift, xác suất dự báo lệch xác suất thật dưới `0,05` ở mọi decile trên biểu đồ reliability.

2. **Đối chiếu trực tiếp trên `gold.booking_risk` của cluster GKE:**
   Chấm **22.865 booking** (shard 0 của ngày `2025-01-12`) qua `booking-mcp` (`/v1/cancel-risk/batch`) → Feast online → KServe `cancel-risk` v1, ghi vào `gold.booking_risk` (`scored_date = 2025-01-13`, không thiếu dòng nào), rồi join với `p_cancel_true`:
   - `Mean p_model = 0,0900` vs `Mean p_true = 0,3288` → **lệch calibration = `0,2388`**, **Brier vs $p$ thật = `0,0913`**.
   - Qua 10 decile, `p_model` (`0,0047 → 0,2962`) và `p_true` (`0,2792 → 0,3949`) tăng đơn điệu đúng thứ tự rủi ro, nhưng v1 dự báo thấp toàn cục vì dữ liệu train chỉ có 13 ngày thiếu nhãn huỷ muộn.
   - Trên **446 ô** `(hotel_id, stay_date)` có ≥ 5 booking: `K thật TB = 2,747` vs `K model TB = 0,404` → **`|K model − K thật| TB = 2,343` phòng** (chỉ 4,7% ô khớp chính xác K). Phép đo chứng minh Idea 1 phát hiện ngay độ lệch calibration và tác động tới quyết định bán vượt chỉ sau 1 ngày chấm điểm.

![Bảng gold.booking_risk đã chấm trên cluster GKE](../images/edai-2/idea1-cluster-tables.png)

*Chú thích: Truy vấn SQL trên PostgreSQL cluster kiểm tra `22.865` booking ngày `2025-01-12` đã được chấm đầy đủ vào `gold.booking_risk` (`scored_date = 2025-01-13`).*

![Bảng đối chiếu calibration, 10 decile và sai số K trên cluster](../images/edai-2/idea1-cluster-eval.png)

*Chú thích: Bảng đối chiếu 10 decile giữa `p_model` và `p_true` trên cluster: `Mean p_model = 0,0900` vs `Mean p_true = 0,3288` (lệch calibration `0,2388`), kéo theo sai số K trung bình `2,343` phòng trên 446 ô.*

![Idea 1: Reliability và sai số K trên gold.booking_risk của cluster](../images/edai-2/idea1-cluster-calibration.png)

*Chú thích: Biểu đồ Reliability theo 10 decile và phân bố sai số K trên `gold.booking_risk` của cluster GKE: đường dự báo của v1 tăng đơn điệu nhưng nằm thấp hẳn dưới đường lý tưởng do thiếu nhãn huỷ muộn trong 13 ngày đầu.*

<a id="edai-2-57"></a>
## Idea 2 (edai-2): HITL cho bán vượt

Tool `propose_overbooking` tính K cho từng khách sạn × đêm bằng phân phối Poisson-binomial chính xác trên xác suất
huỷ trong `gold.booking_risk`, với ngưỡng c_spoil / (c_spoil + c_walk), rồi so với số phòng trong `gold.hotel_rooms`.
Tool này chỉ đề xuất. Việc ghi K bằng `apply_overbooking` nằm trong `requireApproval` của policy-agent
([`agents/agents-gke.yaml`](../../agents/agents-gke.yaml)), nên kagent dừng lời gọi cho tới khi người
duyệt bấm Approve hoặc Reject.

Kiểm chứng trên GKE: khi gọi `apply_overbooking(8528, 2025-01-29, 1)`, kagent tạm dừng ở trạng thái *Approval required* (`input-required` qua A2A) và chỉ ghi vào `gold.overbooking_limits` sau khi người quản lý bấm **Approve**. Toàn bộ logic tính `K` đã được kiểm thử biên và bất biến trong [`tests/serving/test_overbooking.py`](../../tests/serving/test_overbooking.py).

![Approval required cho apply_overbooking](../images/edai-2/kagent-hitl-approval.png)

*Chú thích: Giao diện kagent UI khi `policy-agent` gọi `apply_overbooking(8528, 2025-01-29, 1)`: dừng ở trạng thái "Approval required" chờ revenue manager duyệt.*

![Sau khi Approve, K được ghi](../images/edai-2/kagent-hitl-approved.png)

*Chú thích: Sau khi revenue manager bấm Approve, dòng `8528 | 2025-01-29 | 1` mới được ghi chính thức vào bảng `gold.overbooking_limits`.*
