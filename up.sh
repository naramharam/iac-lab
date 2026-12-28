#!/usr/bin/env bash
# VM 2대 생성 -> k3s 구성 -> 걸린 시간 출력. 다시 실행해도 안전하다.
# 삭제: limactl delete -f k3s-server k3s-agent
set -euo pipefail
cd "$(dirname "$0")"
umask 077; mkdir -p .secrets
SECONDS=0
pids=()
for vm in k3s-server k3s-agent; do
  if [ -d ~/.lima/$vm ]; then limactl start --tty=false $vm & else limactl start --tty=false --name=$vm lima.yaml & fi
  pids+=($!)
done
for p in "${pids[@]}"; do wait "$p"; done
echo "VM 준비: ${SECONDS}초"
ansible-playbook ansible/site.yml
echo "두 노드 Ready까지: ${SECONDS}초"
