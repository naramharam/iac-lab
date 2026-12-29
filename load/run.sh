#!/usr/bin/env bash
# 클러스터 안에서 부하를 준다: load/run.sh <초당 요청 수,...> <단계별 초>
set -euo pipefail
cd "$(dirname "$0")/.."
export KUBECONFIG="${KUBECONFIG:-$PWD/.secrets/kubeconfig}"
name=load-$(date +%s)
trap 'kubectl -n sensor delete pod/$name configmap/$name --ignore-not-found --wait=false >/dev/null' EXIT
kubectl -n sensor create configmap "$name" --from-file=load/k6.js >/dev/null
kubectl -n sensor apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Pod
metadata: {name: $name}
spec:
  restartPolicy: Never
  automountServiceAccountToken: false
  containers:
    - name: k6
      image: grafana/k6:2.4.0
      args: [run, --quiet, --no-usage-report, -e, "RATES=$1", -e, "SECONDS=$2", /app/k6.js]
      resources: {limits: {memory: 384Mi}}
      volumeMounts: [{name: app, mountPath: /app}]
  volumes: [{name: app, configMap: {name: $name}}]
EOF
until kubectl -n sensor get pod "$name" -o jsonpath='{.status.phase}' | grep -qE 'Succeeded|Failed'; do sleep 2; done
kubectl -n sensor logs "$name" | grep -E '목표|rror' | tail -20
