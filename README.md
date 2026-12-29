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
./up.sh && ./restore.sh                    # 재구축 후 마지막 백업 복원 (로컬만)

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

## 백업과 복원

5분마다 CronJob이 InfluxDB 전체를 VM 밖 폴더(`.secrets/backup`)에 백업하고 24시간치를 보관한다.
`restore.sh`는 현재 클러스터보다 먼저 만들어진 백업 중 최신을 고른다. 새 클러스터가 만든 거의 빈 백업으로 덮어쓰는 실수를 막기 위해서다.

VM 2대를 모두 삭제한 뒤 복구한 결과 (2026-12-28, 로컬, 1회 측정)

| 항목 | 결과 |
|---|---|
| RTO: 재구축 시작 → 복원 완료 | 108초 (복원 자체는 3초, 데이터 80건) |
| RPO: 백업 이후 잃은 데이터 | 약 70초치. 주기가 5분이므로 최악은 5분 남짓 |
| 데이터 검증 | 백업 시점까지의 개수와 합계가 삭제 전과 일치 |

복구하는 동안에는 수집도 멈추므로 그래프에는 총 189초의 빈 구간이 생겼다.

## SLO와 알림

**SLO:** 센서 데이터가 들어온 1분 구간의 비율 99% (최근 24시간, Grafana 첫 화면에 표시)

| 알림 (Discord) | 조건 | 훈련 결과 (2026-12-29, 로컬) |
|---|---|---|
| 센서 데이터 끊김 | 센서별 마지막 데이터가 1분 초과 | 센서를 멈춘 뒤 85초, 93초에 감지 (2회) |
| 백업 지연 | 마지막 백업 성공 후 약 15분 | 백업을 멈춘 뒤 마지막 성공에서 15분 21초에 감지 |

- 파드 상태가 아니라 데이터가 들어오는지를 본다. 센서를 멈췄을 때 ArgoCD는 계속 정상으로 표시했지만 알림은 울렸다.
- 데이터가 없거나 DB를 조회할 수 없는 경우도 장애로 처리한다.
- 웹훅은 `.secrets/platform.tfvars`에 `discord_webhook = "..."`로 적고 `./up.sh`를 실행한다. 이미 떠 있는 Grafana는 `kubectl -n sensor rollout restart deploy/grafana`로 다시 읽힌다.

장애 훈련 회고: [구독 토픽 오타로 수집 중단](docs/postmortem-2026-12-29.md)

노트북에서 돌리므로 맥이 잠들면 SLO도 떨어진다(첫날 밤 7.7%). 이 수치는 서비스 성과가 아니라 측정이 동작한다는 확인이다.

## AWS 구성

- 들어오는 포트는 관리자 IP의 SSH(22)뿐이다. k3s API와 Grafana는 SSH 터널로 접속한다.
- EC2는 액세스 키 없이 IAM 역할로 백업 버킷 하나만 쓴다. IMDSv2 hop limit 1로 파드가 이 역할을 가져가지 못하게 했다.
- NAT Gateway와 EKS는 비용 때문에 쓰지 않는다.

## CI

| 언제 | 하는 일 | AWS 권한 |
|---|---|---|
| PR | `fmt`, `validate`, `plan` | 읽기 전용 역할 |
| PR | `tests/pipeline.sh`: 센서 → DB까지 실제로 띄워 데이터 도착 확인 | 없음 |
| Actions → aws → Run workflow | `plan` 후 승인하면 `apply` 또는 `destroy` | 승인된 `aws` 환경에서만 쓰기 역할 |

- 액세스 키를 저장하지 않고 GitHub OIDC로 단기 자격 증명을 받는다. 역할은 저장소 고유 번호까지 확인한다.
- 상태 파일은 S3에 두고 잠금을 건다. 버킷, OIDC, 역할은 `terraform/bootstrap`에서 최초 1회 만들며 `destroy` 대상이 아니다.
- 저장소가 공개라 계정 번호와 관리자 IP는 Secrets로 가린다. 관리자 IP가 바뀌면 `ADMIN_CIDR`을 갱신한다.

## 한계

- 알림을 보내는 Grafana가 같은 클러스터에 있어, 클러스터 전체가 죽으면 알림도 오지 않는다.
- 앱 비밀값은 로컬 tfstate에만 있다. `terraform/bootstrap`의 상태도 로컬 파일이다.
- `plan` 이후 승인 전에 바뀐 내용은 `apply`에 그대로 반영된다. 승인한 plan 파일을 넘기지 않기 때문이다.
- 자동 백업은 로컬에서만 VM 밖에 저장된다. AWS에서는 백업이 EC2 디스크에만 남으며 S3 자동 업로드는 아직 없다.
