#!/usr/bin/env bash
# 빈 상태 -> VM 2대 -> k3s -> ArgoCD -> 센서 데이터 저장 확인. 단계별 누적 시간을 출력한다.
# 다시 실행해도 안전하다. 삭제: limactl delete -f k3s-server k3s-agent
set -euo pipefail
cd "$(dirname "$0")"
export KUBECONFIG="$PWD/.secrets/kubeconfig"   # ~/.kube/config 는 건드리지 않는다
umask 077; mkdir -p .secrets
SECONDS=0
pids=()
for vm in k3s-server k3s-agent; do
  if [ -d ~/.lima/$vm ]; then limactl start --tty=false $vm & else limactl start --tty=false --name=$vm lima.yaml & fi
  pids+=($!)
done
for p in "${pids[@]}"; do wait "$p"; done
echo "[시간] VM 준비: ${SECONDS}초"

ansible-playbook ansible/site.yml
echo "[시간] 두 노드 Ready: ${SECONDS}초"

terraform -chdir=terraform/platform init -input=false >/dev/null
terraform -chdir=terraform/platform apply -input=false -auto-approve
echo "[시간] ArgoCD 설치: ${SECONDS}초"

# 파드 Ready가 아니라 센서 값이 실제로 DB에 저장됐는지로 완료를 판단한다
query='from(bucket:"sensor") |> range(start:-1m) |> filter(fn:(r)=>r._field=="temp") |> last()'
until kubectl -n sensor exec influxdb-0 -- sh -c 'influx query --org lab --token "$DOCKER_INFLUXDB_INIT_ADMIN_TOKEN" "$0"' "$query" 2>/dev/null | grep -q sensor/; do
  [ $SECONDS -lt 900 ] || { echo "15분 안에 센서 데이터가 들어오지 않음"; kubectl -n sensor get pods; exit 1; }
  sleep 2
done
echo "[시간] 센서 데이터 저장 확인: ${SECONDS}초"
