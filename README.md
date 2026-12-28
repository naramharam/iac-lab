# iac-lab

빈 VM에서 k3s 클러스터까지 자동으로 구축하고 복구 시간(RTO)을 잰다.

## 1단계: Lima VM 2대 + Ansible k3s

준비: `brew install lima`, `uv tool install ansible-core`

```sh
./up.sh                                                    # 명령 1개로 구축
KUBECONFIG=.secrets/kubeconfig kubectl get nodes           # 확인
limactl delete -f k3s-server k3s-agent                     # 삭제
```

| 측정 (2026-12-28, Mac arm64) | 결과 |
|---|---|
| 재구축: 빈 상태 → 두 노드 Ready (VM 이미지 캐시 있음) | 35초 (VM 11초 포함) |
| 최초: VM 준비까지 (Ubuntu 이미지 다운로드 포함) | 253초 |
| 재실행 | 두 노드 모두 changed=0 |

앱 배포는 아직 포함하지 않은 시간이다. 각 1회 측정.

- `lima.yaml`: VM 정의 (대당 2 CPU, 2GB)
- `ansible/site.yml`: OS 설정, k3s 서버와 워커 설치, Ready 확인
- `ansible/lima.ini`: 접속 대상. AWS는 인벤토리만 추가해 같은 플레이북을 쓴다.
