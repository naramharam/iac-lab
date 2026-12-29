#!/usr/bin/env bash
# 새로 만든 클러스터에 이전 클러스터의 마지막 백업을 되돌린다. 클러스터당 한 번만 실행된다
# (restore Job이 이미 있으면 실패한다). 다시 하려면 Job을 직접 지워야 한다.
# 기본은 이 클러스터가 생기기 전의 마지막 백업이다. 특정 시점으로 되돌리려면 BEFORE=20261229T050010Z 처럼 지정한다.
#   ./restore.sh       로컬: VM 밖 폴더의 백업
#   ./restore.sh aws   AWS: S3에서 받아 복원
set -euo pipefail
cd "$(dirname "$0")"
target=${1:-local}
[ "$target" = aws ] && kubeconfig=kubeconfig-aws || kubeconfig=kubeconfig
export KUBECONFIG="$PWD/.secrets/$kubeconfig"
SECONDS=0
until kubectl -n sensor get cronjob influxdb-backup >/dev/null 2>&1; do [ $SECONDS -lt 120 ]; sleep 1; done
kubectl -n sensor rollout status statefulset/influxdb --timeout=180s
before=${BEFORE:-$(kubectl get ns sensor -o jsonpath='{.metadata.creationTimestamp}' | tr -d ':-')}
if [ "$target" = aws ]; then
  bucket=$(AWS_PROFILE=${AWS_PROFILE:-iac-lab} terraform -chdir=terraform/aws output -raw backup_bucket)
  ssh -S .secrets/aws.sock aws "sudo bash -euo pipefail -s '$bucket' '$before'" <<'EOF'
name=$(/snap/bin/aws s3 ls "s3://$1/" | awk -v b="$2" '{ sub(/\.tgz$/, "", $4) } $4 < b { print $4 }' | sort | tail -1)
[ -n "$name" ] || { echo "S3에 이 클러스터보다 오래된 백업이 없음"; exit 1; }
mkdir -p /var/backups/sensor
/snap/bin/aws s3 cp --only-show-errors "s3://$1/$name.tgz" - | tar xzf - -C /var/backups/sensor
echo "S3에서 받음: $name"
EOF
fi
# 소유자를 지우지 않으면 CronJob이 오래된 작업을 정리할 때 restore 기록도 지워 재실행 방지가 풀린다
kubectl -n sensor create job restore --from=cronjob/influxdb-backup --dry-run=client -o yaml |
  kubectl patch --local -f - --type=json -o yaml -p "[
    {\"op\":\"remove\",\"path\":\"/metadata/ownerReferences\"},
    {\"op\":\"replace\",\"path\":\"/spec/template/spec/containers/0/command\",\"value\":[\"sh\",\"/app/restore.sh\"]},
    {\"op\":\"replace\",\"path\":\"/spec/backoffLimit\",\"value\":0},
    {\"op\":\"add\",\"path\":\"/spec/template/spec/containers/0/env/-\",\"value\":{\"name\":\"BEFORE\",\"value\":\"$before\"}}]" |
  kubectl -n sensor create -f -
until kubectl -n sensor get job restore -o jsonpath='{.status.conditions[*].type}' | grep -qE 'Complete|Failed'; do sleep 1; done
kubectl -n sensor logs job/restore | tail -3
kubectl -n sensor wait --for=condition=Complete job/restore --timeout=1s >/dev/null
echo "[시간] 복원: ${SECONDS}초"
