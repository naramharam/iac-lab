# 최초 1회만 로컬에서 적용한다: tfstate 버킷과 GitHub Actions용 AWS 권한.
# 실습 리소스(terraform/aws)를 destroy 해도 이것들은 남는다. 이 스택의 상태는 로컬 파일이다.
terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
}

locals {
  region = "ap-southeast-2"
  # 저장소 이름이 바뀌거나 다른 사람이 같은 이름을 써도 통과하지 못하도록 고유 번호까지 비교한다.
  # 확인: gh api repos/naramharam/iac-lab/actions/oidc/customization/sub
  repo      = "repo:naramharam@45294194/iac-lab@1515144349"
  state_key = "aws.tfstate"
  subjects = {
    plan  = ["${local.repo}:pull_request", "${local.repo}:ref:refs/heads/main"]
    apply = ["${local.repo}:environment:aws"] # aws 환경의 승인을 거친 작업만
  }
}

provider "aws" {
  region = local.region
  default_tags { tags = { Project = "iac-lab-bootstrap" } }
}

data "aws_caller_identity" "me" {}

resource "aws_s3_bucket" "state" {
  bucket_prefix = "iac-lab-tfstate-"
  lifecycle { prevent_destroy = true }
}

resource "aws_s3_bucket_versioning" "state" { # 상태 파일이 깨지면 이전 버전으로 되돌린다
  bucket = aws_s3_bucket.state.id
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = aws_s3_bucket.state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# GitHub가 발급한 단기 토큰을 AWS가 믿게 한다. 액세스 키를 GitHub에 저장하지 않는다.
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

resource "aws_iam_role" "github" {
  for_each = local.subjects
  name     = "iac-lab-github-${each.key}"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRoleWithWebIdentity"
      Principal = { Federated = aws_iam_openid_connect_provider.github.arn }
      Condition = { StringEquals = {
        "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
        "token.actions.githubusercontent.com:sub" = each.value
      } }
    }]
  })
}

locals {
  iam = "arn:aws:iam::${data.aws_caller_identity.me.account_id}"
  node_iam = [
    "${local.iam}:role/iac-lab-node",
    "${local.iam}:instance-profile/iac-lab-node",
  ]
  read = [
    { Effect = "Allow", Action = "ec2:Describe*", Resource = "*" },
    { Effect = "Allow", Action = "ssm:GetParameter", Resource = "arn:aws:ssm:${local.region}::parameter/aws/service/canonical/*" },
    { Effect = "Allow", Action = ["iam:Get*", "iam:List*"], Resource = local.node_iam },
    { Effect = "Allow", Action = ["s3:Get*", "s3:List*"], Resource = ["arn:aws:s3:::iac-lab-backup-*"] },
    { Effect = "Allow", Action = "s3:ListBucket", Resource = aws_s3_bucket.state.arn },
    { Effect = "Allow", Action = "s3:GetObject", Resource = "${aws_s3_bucket.state.arn}/${local.state_key}" },
  ]
  write = [
    { Effect = "Allow", Action = "ec2:*", Resource = "*", Condition = { StringEquals = { "aws:RequestedRegion" = local.region } } },
    { Effect = "Allow", Action = "s3:*", Resource = ["arn:aws:s3:::iac-lab-backup-*"] },
    { Effect = "Allow", Action = "iam:*", Resource = local.node_iam },
    { Effect = "Allow", Action = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"], Resource = "${aws_s3_bucket.state.arn}/${local.state_key}*" },
  ]
}

resource "aws_iam_role_policy" "read" {
  for_each = aws_iam_role.github
  name     = "read"
  role     = each.value.id
  policy   = jsonencode({ Version = "2012-10-17", Statement = local.read })
}

resource "aws_iam_role_policy" "write" {
  name   = "write"
  role   = aws_iam_role.github["apply"].id
  policy = jsonencode({ Version = "2012-10-17", Statement = local.write })
}

output "state_bucket" {
  value = aws_s3_bucket.state.id
}

output "role_arns" {
  value = { for k, r in aws_iam_role.github : k => r.arn }
}
