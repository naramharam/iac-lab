# iac-lab

빈 VM에서 센서 앱이 데이터를 저장할 때까지 명령 하나로 구축하고 복구 시간(RTO)을 잰다.

| 도구 | 맡은 일 |
|---|---|
| Lima | 로컬 VM 2대 (`lima.yaml`) |
| Ansible | OS 설정, k3s 설치 (`ansible/`) |
| Terraform | 네임스페이스, 비밀값, ArgoCD 설치 (`terraform/platform/`) |
| ArgoCD | 이 저장소의 `apps/sensor` 배포, 수동 변경 시 자동 복구 |

앱 흐름: 가짜 센서 → Mosquitto → Telegraf → InfluxDB → Grafana

## 실행

준비: `brew install lima terraform kubectl`, `uv tool install ansible-core`

```sh
./up.sh                                    # 구축
limactl delete -f k3s-server k3s-agent     # 삭제

export KUBECONFIG=$PWD/.secrets/kubeconfig # 이 터미널에서만 실습 클러스터를 본다
terraform -chdir=terraform/platform plan   # 변경 없음이 정상
```

Grafana: http://localhost:30301/d/sensor (계정 admin). 비밀번호 확인:

```sh
kubectl -n sensor get secret sensor-secrets -o jsonpath='{.data.GRAFANA_PASSWORD}' | base64 -d
```

## RTO

VM을 삭제한 뒤 `./up.sh` 1회 실행, 누적 시간 (2026-12-28, Mac arm64, 1회 측정, VM 이미지 캐시 있음)

| 지점 | 누적 |
|---|---|
| VM 준비 | 11초 |
| k3s 두 노드 Ready | 36초 |
| ArgoCD 설치 | 92초 |
| 센서 데이터가 DB에 저장됨 | **115초** |

VM 이미지를 처음 받을 때는 VM 준비에만 253초가 걸렸다.
비밀값은 로컬 tfstate에만 있고, 센서 데이터는 백업하지 않아 재구축하면 사라진다.
