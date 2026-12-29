#!/usr/bin/env bash
# 빈 상태 -> 서버 -> k3s -> ArgoCD -> 센서 데이터 저장 확인. 단계별 누적 시간을 출력한다.
#   ./up.sh       로컬 Lima VM 2대   삭제: limactl delete -f k3s-server k3s-agent
#   ./up.sh aws   EC2 1대 (유료)     삭제: ./down-aws.sh
# 둘 다 로컬 6443 포트를 쓰므로 동시에 켜지 않는다. 다시 실행해도 안전하다.
set -euo pipefail
cd "$(dirname "$0")"
target=${1:-local}
umask 077; mkdir -p .secrets
SECONDS=0

if [ "$target" = aws ]; then
  export AWS_PROFILE=${AWS_PROFILE:-iac-lab}
  inventory=.secrets/aws.ini kubeconfig=kubeconfig-aws state=aws.tfstate
  [ -f .secrets/aws_ed25519 ] || ssh-keygen -q -t ed25519 -N '' -C iac-lab -f .secrets/aws_ed25519
  cat > .secrets/aws.tfvars <<EOF
admin_cidr     = "$(curl -fsS -m 10 https://checkip.amazonaws.com)/32"
ssh_public_key = "$(cat .secrets/aws_ed25519.pub)"
EOF
  terraform -chdir=terraform/aws init -input=false -backend-config="bucket=$(terraform -chdir=terraform/bootstrap output -raw state_bucket)" >/dev/null
  terraform -chdir=terraform/aws apply -input=false -auto-approve -var-file=../../.secrets/aws.tfvars
  ip=$(terraform -chdir=terraform/aws output -raw public_ip)
  ssh_opts="-i $PWD/.secrets/aws_ed25519 -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=$PWD/.secrets/aws_known_hosts"
  cat > $inventory <<EOF
[server]
iac-lab ansible_host=$ip ansible_user=ubuntu ansible_ssh_common_args="$ssh_opts"
[agent]
[all:vars]
kubeconfig_name=$kubeconfig
backup_bucket=$(terraform -chdir=terraform/aws output -raw backup_bucket)
EOF
  ansible -i $inventory server -m wait_for_connection -a timeout=240 >/dev/null
else
  inventory=ansible/lima.ini kubeconfig=kubeconfig state=terraform.tfstate
  mkdir -p .secrets/backup   # DB 백업은 VM 밖(이 폴더)에 둬서 VM을 지워도 남는다
  mount="[{\"location\":\"$PWD/.secrets/backup\",\"mountPoint\":\"/var/backups/sensor\",\"writable\":true}]"
  pids=()
  for vm in k3s-server k3s-agent; do
    if [ -d ~/.lima/$vm ]; then limactl start --tty=false $vm & else limactl start --tty=false --name=$vm --set ".mounts=$mount" lima.yaml & fi
    pids+=($!)
  done
  for p in "${pids[@]}"; do wait "$p"; done
fi
echo "[시간] 서버 준비: ${SECONDS}초"

ansible-playbook -i $inventory ansible/site.yml
if [ "$target" = aws ]; then   # k3s API와 Grafana는 인터넷에 열지 않고 SSH 터널로만 접속한다
  ssh -S "$PWD/.secrets/aws.sock" -O exit aws 2>/dev/null || true   # 서버가 바뀌었을 수 있으니 항상 새로 연다
  ssh $ssh_opts -fNM -S "$PWD/.secrets/aws.sock" -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 \
    -L 127.0.0.1:6443:127.0.0.1:6443 -L 127.0.0.1:30301:127.0.0.1:30301 ubuntu@$ip
fi
export KUBECONFIG="$PWD/.secrets/$kubeconfig"   # ~/.kube/config 는 건드리지 않는다
kubectl wait --for=condition=Ready node --all --timeout=60s
echo "[시간] 노드 Ready: ${SECONDS}초"

touch .secrets/platform.tfvars   # 알림 웹훅 등 선택 설정
terraform -chdir=terraform/platform init -input=false >/dev/null
terraform -chdir=terraform/platform apply -input=false -auto-approve -state=$state -var-file=../../.secrets/platform.tfvars -var kubeconfig="$KUBECONFIG"
echo "[시간] ArgoCD 설치: ${SECONDS}초"

# 파드 Ready가 아니라 센서 값이 실제로 DB에 저장됐는지로 완료를 판단한다
query='from(bucket:"sensor") |> range(start:-1m) |> filter(fn:(r)=>r._field=="temp") |> last()'
until kubectl -n sensor exec influxdb-0 -- sh -c 'influx query --org lab --token "$DOCKER_INFLUXDB_INIT_ADMIN_TOKEN" "$0"' "$query" 2>/dev/null | grep -q sensor/; do
  [ $SECONDS -lt 900 ] || { echo "15분 안에 센서 데이터가 들어오지 않음"; kubectl -n sensor get pods; exit 1; }
  sleep 2
done
echo "[시간] 센서 데이터 저장 확인: ${SECONDS}초"
