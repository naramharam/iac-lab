#!/usr/bin/env bash
# AWS 리소스를 모두 삭제하고 (백업 버킷 내용 포함) 태그로 잔여 리소스를 확인한다.
set -euo pipefail
cd "$(dirname "$0")"
export AWS_PROFILE=${AWS_PROFILE:-iac-lab} AWS_PAGER=""
[ ! -S .secrets/aws.sock ] || ssh -S .secrets/aws.sock -O exit aws 2>/dev/null || true
terraform -chdir=terraform/aws init -input=false -backend-config="bucket=$(terraform -chdir=terraform/bootstrap output -raw state_bucket)" >/dev/null
terraform -chdir=terraform/aws destroy -input=false -auto-approve -var-file=../../.secrets/aws.tfvars
rm -f terraform/platform/aws.tfstate* .secrets/{aws.ini,aws_known_hosts,kubeconfig-aws}

# Terraform 기록이 아니라 AWS에 직접 물어본다. 종료된 EC2는 약 1시간 동안 목록에 남으므로 제외한다.
export AWS_REGION=ap-southeast-2
tag="Name=tag:Project,Values=iac-lab"
left=$(aws ec2 describe-instances --filters $tag Name=instance-state-name,Values=pending,running,stopping,stopped,shutting-down --query 'Reservations[].Instances[].InstanceId' --output text
  aws ec2 describe-volumes --filters $tag --query 'Volumes[].VolumeId' --output text
  aws ec2 describe-vpcs --filters $tag --query 'Vpcs[].VpcId' --output text
  aws s3 ls | grep iac-lab-backup- || true
  aws iam list-roles --query "Roles[?RoleName=='iac-lab-node'].RoleName" --output text)
[ -z "$(tr -d '[:space:]' <<<"$left")" ] || { echo "남은 리소스: $left"; exit 1; }
echo "잔여 리소스 없음"
