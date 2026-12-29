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
./up.sh && ./restore.sh                    # 재구축 후 마지막 백업 복원 (AWS는 둘 다 뒤에 aws)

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

5분마다 CronJob이 InfluxDB 전체를 서버의 `/var/backups/sensor`에 백업하고 24시간치를 보관한다.
서버가 사라져도 남도록, 로컬은 이 폴더를 VM 밖(`.secrets/backup`)에 두고 AWS는 systemd 타이머가 30초 뒤 S3에 올린다.
`restore.sh`는 현재 클러스터보다 먼저 만들어진 백업 중 최신을 고른다. 새 클러스터가 만든 거의 빈 백업으로 덮어쓰는 실수를 막기 위해서다.

서버를 없앤 뒤 복구한 결과 (각 1회 측정)

| 항목 | 로컬 (VM 2대 삭제) | AWS (EC2 강제 종료, S3에서 복원) |
|---|---|---|
| RTO: 재구축 시작 → 복원 완료 | 108초 | 310초 |
| RPO: 백업 이후 잃은 데이터 | 약 70초치 | 약 120초치 |
| 백업에 담긴 데이터 | 삭제 전과 일치 (80건) | 마지막 한 주기 4건을 빼고 일치 (128/132건) |

- 빠진 4건은 백업 2초 전에 나온 값이다. Telegraf가 최대 10초 모아서 쓰므로 백업 시점에는 DB에 없었다.
- 따라서 최악의 RPO는 백업 주기 5분 + 업로드 대기 30초 + 쓰기 지연 10초, 약 6분이다.
- 복구하는 동안에는 수집도 멈춘다. 그래프의 빈 구간은 로컬 189초, AWS 563초(EC2가 완전히 종료되기를 기다린 약 2분 포함)였다.

## SLO와 알림

**SLO:** 센서 데이터가 들어온 1분 구간의 비율 99% (최근 24시간, Grafana 첫 화면에 표시)

| 알림 (Discord) | 조건 | 훈련 결과 (2026-12-29, 로컬) |
|---|---|---|
| 센서 데이터 끊김 | 센서별 마지막 데이터가 1분 초과 | 센서를 멈춘 뒤 85초, 93초에 감지 (2회) |
| 백업 지연 | 마지막 백업 성공 후 약 15분 | 백업을 멈춘 뒤 마지막 성공에서 15분 21초에 감지 |

- 파드 상태가 아니라 데이터가 들어오는지를 본다. 센서를 멈췄을 때 ArgoCD는 계속 정상으로 표시했지만 알림은 울렸다.
- 데이터가 없거나 DB를 조회할 수 없는 경우도 장애로 처리한다.
- 웹훅은 `.secrets/platform.tfvars`에 `discord_webhook = "..."`로 적고 `./up.sh`를 실행한다. 이미 떠 있는 Grafana는 `kubectl -n sensor rollout restart deploy/grafana`로 다시 읽힌다.

회고: [구독 토픽 오타로 수집 중단 (훈련)](docs/postmortem-2026-12-29.md), [재실행 방지가 풀려 데이터를 덮어씀 (실제 사고)](docs/postmortem-2026-12-29-restore.md)

노트북에서 돌리므로 맥이 잠들면 SLO도 떨어진다(첫날 밤 7.7%). 이 수치는 서비스 성과가 아니라 측정이 동작한다는 확인이다.

## 조회 API와 배포 파이프라인

센서별 최근 값을 주는 작은 API(`api/`)를 직접 만들어 아래 순서로 배포한다.

```
PR: 실제 DB에 붙여 시험 + 취약점 검사 → main 병합: 이미지를 GHCR에 올리고 배포 브랜치 생성 → 배포 PR 병합: ArgoCD가 배포
```

- 이미지 태그는 `api/`가 마지막으로 바뀐 커밋이다. 되돌릴 때는 배포 PR을 revert한다.
- 취약점 검사는 고칠 수 있는 HIGH 이상만 막는다. 처음 만들 때 기본 이미지의 HIGH 12개를 발견해 2개로 줄였다. 남은 2개는 수정판이 없다.
- API가 InfluxDB 관리자 토큰을 쓴다. 읽기 전용 토큰으로 바꿔야 한다.

```sh
kubectl -n sensor port-forward svc/api 8000 &   # 그다음 curl localhost:8000/sensors
```

## 업그레이드와 롤백

지원이 끝난 k3s 1.30, ArgoCD 2.14를 k3s 1.37, ArgoCD 3.6으로 앱을 켜둔 채 올렸다 (2026-12-29, 로컬).
쿠버네티스는 마이너 버전을 건너뛸 수 없고 ArgoCD는 버전마다 지원 범위가 달라 번갈아 올렸다.

```
k3s 1.31 → ArgoCD 3.0 → k3s 1.32 → ArgoCD 3.4 → k3s 1.33 → 1.34 → 1.35 → ArgoCD 3.6 → k3s 1.36 → 1.37
```

| 항목 | 결과 |
|---|---|
| 센서 데이터 최대 간격 (평소 10초) | 50초 (k3s 1.34 → 1.35 구간). 나머지는 27초 이하. 알림 기준 60초를 넘지 않음 |
| k3s 한 단계 작업 시간 | 21~25초 |
| API 중단 | 한 단계에 약 4~5초 (1.36, 1.37에서 측정) |
| 롤백 1.37 → 1.36 | 13초. 센서 데이터 유지, 업그레이드 뒤에 만든 쿠버네티스 설정은 사라짐 |
| 최신 버전으로 재구축 후 백업 복원 | 105초 |

- 1.31로 올릴 때는 모든 앱 컨테이너가 한 번 재시작됐다. kubelet이 "container definition changed"로 판단했기 때문이다. k3s를 멈춰도 파드는 계속 돈다는 문서 설명과 달랐다.
- 50초 공백의 원인은 찾지 못했다. 단계별 측정에서는 단계 사이에 걸친 공백이 빠져 27초로 보였고, 전체 구간을 다시 계산해 발견했다. 그때는 이미 클러스터를 재구축한 뒤라 로그가 없었다.
- 서버를 바꾸기 직전 쿠버네티스 DB를 이전 버전 이름으로 백업한다. 롤백은 이 백업이 있을 때만 실행된다.

```sh
ansible-playbook ansible/site.yml -e k3s_version=<다음 버전>        # 한 단계 올리기
ansible-playbook ansible/rollback.yml -e k3s_version=<이전 버전>    # 되돌리기
```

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

- k3s 1.37은 로컬에서만 확인했다. AWS 측정값은 모두 1.30 기준이다.
- 서버가 1대라 업그레이드 중 API가 잠깐 멈춘다.
- 알림을 보내는 Grafana가 같은 클러스터에 있어, 클러스터 전체가 죽으면 알림도 오지 않는다.
- 앱 비밀값은 로컬 tfstate에만 있다. `terraform/bootstrap`의 상태도 로컬 파일이다.
- `plan` 이후 승인 전에 바뀐 내용은 `apply`에 그대로 반영된다. 승인한 plan 파일을 넘기지 않기 때문이다.
- S3 업로드 실패는 알림이 없다. "백업 지연" 알림은 서버 안의 백업까지만 본다.
- S3의 오래된 백업을 지우는 규칙이 없다. 실습에서는 `down-aws.sh`가 버킷째 지운다. 오래 운영하려면 수명 주기 규칙이 필요하다.
