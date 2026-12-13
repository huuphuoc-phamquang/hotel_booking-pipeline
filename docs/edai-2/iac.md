# Infrastructure as Code

Terraform dựng hạ tầng GKE; Ansible cấu hình VM.

<a id="edai-2-44"></a>
## Terraform dựng hạ tầng GKE và Cloud Services

`infra/terraform/modules/{network,gke,registry,budget}` và `infra/terraform/envs/dev` dựng VPC với Cloud NAT, GKE với node
private, pool CPU spot, pool GPU L4 (tối thiểu 0 node), Artifact Registry và cảnh báo ngân sách. Hạ tầng được dựng bằng
`terraform apply` trong `infra/terraform/envs/dev` (project `hotel-booking-edai2`, asia-southeast1).

Chạy lại `terraform apply` báo `No changes`: hạ tầng thật khớp code, không có thay đổi tay
ngoài Terraform. Output gồm cluster `booking-ai` và registry `asia-southeast1-docker.pkg.dev/hotel-booking-edai2/booking`.
State quản lý 13 tài nguyên và 2 data source (4 API, budget, VPC, subnet, router, Cloud NAT, cluster GKE, 2 node pool,
Artifact Registry).

Hai ảnh dưới chụp ở thời điểm đó. Sau này code thêm pool `spark-spot` (HCL hiện khai báo 3 node pool, 14 tài nguyên),
còn cluster đang chạy chỉ còn pool `cpu-spot`, nên plan hiện tại sẽ không còn `No changes`. VM `cicd-vm` và firewall
`booking-cicd-allow` (mục Ansible bên dưới) tạo ngoài Terraform.


![terraform apply](../images/edai-2/terraform-apply.png)

*Chú thích: Output chạy lại `terraform apply` trong `infra/terraform/envs/dev` báo `No changes`: chứng minh hạ tầng GKE thực tế khớp 100% với code Terraform.*

![terraform state list](../images/edai-2/terraform-state.png)

*Chú thích: Output `terraform state list` liệt kê đủ 13 tài nguyên và 2 data source (VPC, subnet, Cloud NAT, GKE cluster, các node pool, Artifact Registry, budget).*

<a id="edai-2-45"></a>
## Ansible cấu hình VM và triển khai dịch vụ CI/CD

Playbook `infra/ansible/site.yml` (role `common`, `docker`, `vault`, `jenkins`) chạy lên VM `cicd-vm`
(e2-medium spot, Ubuntu 22.04, subnet `booking-gke`; firewall `booking-cicd-allow` chỉ mở cổng 22, 8080, 8200 cho IP
của nhóm). Ansible chạy trong container `python:3.11-slim` trên laptop (ansible-core 2.18, collection `community.docker`,
`community.general` 11.x, bản cuối hỗ trợ ansible-core 2.18), SSH bằng key riêng nằm ngoài repo. Để chụp lần chạy đầu,
playbook chạy 2 lần liên tiếp trên một VM mới tạo cùng cấu hình (`ansible-test`, inventory vẫn đặt tên host `cicd-vm`).

Lần 1 cài gói cơ bản, bật firewall `ufw`, cài Docker, chạy container Vault (`hashicorp/vault:1.20`, storage file) và
Jenkins (`jenkins/jenkins:lts-jdk21`). Lần 2 không còn thay đổi nào (`changed=0`), chứng minh playbook có tính idempotent và dịch vụ Jenkins/Vault trên VM sẵn sàng hoạt động.

![Ansible lần 1 trên VM mới](../images/edai-2/ansible-run1.png)

![Ansible lần 1: handler và PLAY RECAP](../images/edai-2/ansible-run1-recap.png)

*Chú thích: Lần chạy đầu trên VM mới: `ok=20, changed=16, failed=0`, gồm 3 handler khởi động lại Docker, cài plugin và khởi động lại Jenkins.*

![Ansible lần 2: changed=0](../images/edai-2/ansible-run2.png)

*Chú thích: Chạy lại playbook lần thứ hai: `ok=17, changed=0, failed=0`, chứng minh playbook có tính idempotent.*

![Jenkins trên VM](../images/edai-2/jenkins-vm.png)

*Chú thích: Giao diện Jenkins LTS đang hoạt động trên máy ảo `cicd-vm` sau khi được Ansible cấu hình tự động.*

