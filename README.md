# iac-lab

빈 VM에서 센서 앱이 데이터를 저장할 때까지 명령 하나로 구축하고 복구 시간(RTO)을 잰다.

| 도구 | 맡은 일 |
|---|---|
| Lima | 로컬 VM 2대 (`lima.yaml`) |
| Ansible | OS 설정, k3s 설치 (`ansible/`) |
| Terraform | AWS 서버, 네트워크, 권한 (`terraform/aws/`)<br>네임스페이스, 비밀값, ArgoCD 설치 (`terraform/platform/`) |
| ArgoCD | 이 저장소의 `apps/sensor` 배포, 수동 변경 시 자동 복구 |

앱 흐름: 가짜 센서 → Mosquitto → Telegraf → InfluxDB → Grafana

## 실행

준비: `brew install lima terraform kubectl`, `uv tool install ansible-core`

```sh
./up.sh                                    # 구축
limactl delete -f k3s-server k3s-agent     # 삭제

./up.sh aws                                # AWS EC2에 구축 (유료, 시간당 약 $0.13)
./down-aws.sh                              # AWS 전부 삭제 후 잔여 확인

export KUBECONFIG=$PWD/.secrets/kubeconfig # 이 터미널에서만 실습 클러스터를 본다
terraform -chdir=terraform/platform plan   # 변경 없음이 정상
```

Grafana: http://localhost:30301/d/sensor (계정 admin). 비밀번호 확인:

```sh
kubectl -n sensor get secret sensor-secrets -o jsonpath='{.data.GRAFANA_PASSWORD}' | base64 -d
```

## RTO

빈 상태에서 1회 실행한 누적 시간 (2026-12-28, 각 1회 측정)

| 지점 | 로컬 VM 2대 (arm64) | AWS EC2 1대 (amd64, 시드니) |
|---|---|---|
| 서버 준비 | 11초 | 41초 |
| k3s 노드 Ready | 36초 | 106초 |
| ArgoCD 설치 | 92초 | 211초 |
| 센서 데이터가 DB에 저장됨 | **115초** | **247초** |

로컬은 VM 이미지가 캐시된 값이다. 이미지를 처음 받을 때는 VM 준비에만 253초가 걸렸다.

## AWS 구성

- 들어오는 포트는 관리자 IP의 SSH(22)뿐이다. k3s API와 Grafana는 SSH 터널로 접속한다.
- EC2는 액세스 키 없이 IAM 역할로 백업 버킷 하나만 쓴다. IMDSv2 hop limit 1로 파드가 이 역할을 가져가지 못하게 했다.
- NAT Gateway와 EKS는 비용 때문에 쓰지 않는다.

## CI

| 언제 | 하는 일 | AWS 권한 |
|---|---|---|
| PR | `fmt`, `validate`, `plan` | 읽기 전용 역할 |
| Actions → aws → Run workflow | `plan` 후 승인하면 `apply` 또는 `destroy` | 승인된 `aws` 환경에서만 쓰기 역할 |

- 액세스 키를 저장하지 않고 GitHub OIDC로 단기 자격 증명을 받는다. 역할은 저장소 고유 번호까지 확인한다.
- 상태 파일은 S3에 두고 잠금을 건다. 버킷, OIDC, 역할은 `terraform/bootstrap`에서 최초 1회 만들며 `destroy` 대상이 아니다.
- 저장소가 공개라 계정 번호와 관리자 IP는 Secrets로 가린다. 관리자 IP가 바뀌면 `ADMIN_CIDR`을 갱신한다.

## 한계

- 앱 비밀값은 로컬 tfstate에만 있다. `terraform/bootstrap`의 상태도 로컬 파일이다.
- `plan` 이후 승인 전에 바뀐 내용은 `apply`에 그대로 반영된다. 승인한 plan 파일을 넘기지 않기 때문이다.
- 센서 데이터 백업은 자동화하지 않았다. S3 업로드와 다운로드가 되는 것까지만 확인했고 복원은 시험하지 않았다.
