#!/usr/bin/env bash
# 새로 만든 클러스터에 이전 클러스터의 마지막 백업을 되돌린다. 클러스터당 한 번만 실행된다
# (restore Job이 이미 있으면 실패한다). 다시 하려면 Job을 직접 지워야 한다.
set -euo pipefail
cd "$(dirname "$0")"
export KUBECONFIG="$PWD/.secrets/kubeconfig"
SECONDS=0
until kubectl -n sensor get cronjob influxdb-backup >/dev/null 2>&1; do [ $SECONDS -lt 120 ]; sleep 1; done
kubectl -n sensor rollout status statefulset/influxdb --timeout=180s
before=$(kubectl get ns sensor -o jsonpath='{.metadata.creationTimestamp}' | tr -d ':-')
kubectl -n sensor create job restore --from=cronjob/influxdb-backup --dry-run=client -o yaml |
  kubectl patch --local -f - --type=json -o yaml -p "[
    {\"op\":\"replace\",\"path\":\"/spec/template/spec/containers/0/command\",\"value\":[\"sh\",\"/app/restore.sh\"]},
    {\"op\":\"replace\",\"path\":\"/spec/backoffLimit\",\"value\":0},
    {\"op\":\"add\",\"path\":\"/spec/template/spec/containers/0/env/-\",\"value\":{\"name\":\"BEFORE\",\"value\":\"$before\"}}]" |
  kubectl -n sensor create -f -
until kubectl -n sensor get job restore -o jsonpath='{.status.conditions[*].type}' | grep -qE 'Complete|Failed'; do sleep 1; done
kubectl -n sensor logs job/restore | tail -3
kubectl -n sensor wait --for=condition=Complete job/restore --timeout=1s >/dev/null
echo "[시간] 복원: ${SECONDS}초"
