# EC2 1대와 그에 필요한 최소 네트워크, 권한. k3s 설치는 1단계와 같은 Ansible이 한다.
terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
  backend "s3" { # 버킷 이름은 init 때 -backend-config 로 넘긴다
    key          = "aws.tfstate"
    region       = "ap-southeast-2"
    use_lockfile = true # 로컬과 CI가 동시에 바꾸지 못하게 잠근다
  }
}

variable "region" {
  type    = string
  default = "ap-southeast-2"
}

variable "admin_cidr" {
  description = "SSH를 허용할 내 공인 IP (예: x.x.x.x/32). .secrets/aws.tfvars 에만 적는다."
  type        = string
  validation {
    condition     = can(cidrhost(var.admin_cidr, 0)) && endswith(var.admin_cidr, "/32")
    error_message = "IP 한 개(/32)만 허용한다."
  }
}

variable "ssh_public_key" {
  description = "SSH 공개키 내용"
  type        = string
}

provider "aws" {
  region = var.region
  default_tags { tags = { Project = "iac-lab" } } # destroy 후 잔여 리소스를 이 태그로 찾는다
}

# 네트워크: 퍼블릭 서브넷 1개. NAT Gateway는 비용 때문에 쓰지 않는다.
resource "aws_vpc" "lab" {
  cidr_block = "10.20.0.0/16"
}

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.lab.id
  cidr_block              = "10.20.1.0/24"
  map_public_ip_on_launch = true
}

resource "aws_internet_gateway" "lab" {
  vpc_id = aws_vpc.lab.id
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.lab.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.lab.id
  }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# 들어오는 문은 SSH 하나뿐. k3s API와 Grafana는 SSH 터널로 접속한다.
resource "aws_security_group" "node" {
  name        = "iac-lab-node"
  description = "SSH from admin IP only"
  vpc_id      = aws_vpc.lab.id
  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.admin_cidr]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# 백업 버킷과, 액세스 키 없이 이 버킷만 쓸 수 있는 EC2 역할
resource "aws_s3_bucket" "backup" {
  bucket_prefix = "iac-lab-backup-"
  force_destroy = true # 실습용: destroy 때 내용물까지 지운다
}

resource "aws_s3_bucket_public_access_block" "backup" {
  bucket                  = aws_s3_bucket.backup.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_iam_role" "node" {
  name = "iac-lab-node"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Action = "sts:AssumeRole", Principal = { Service = "ec2.amazonaws.com" } }]
  })
}

resource "aws_iam_role_policy" "backup" {
  name = "backup-bucket"
  role = aws_iam_role.node.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = "s3:ListBucket", Resource = aws_s3_bucket.backup.arn },
      { Effect = "Allow", Action = ["s3:GetObject", "s3:PutObject"], Resource = "${aws_s3_bucket.backup.arn}/*" },
    ]
  })
}

resource "aws_iam_instance_profile" "node" {
  name = "iac-lab-node"
  role = aws_iam_role.node.name
}

data "aws_ssm_parameter" "ubuntu" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

resource "aws_key_pair" "admin" {
  key_name   = "iac-lab"
  public_key = var.ssh_public_key
}

resource "aws_instance" "node" {
  ami                    = data.aws_ssm_parameter.ubuntu.insecure_value
  instance_type          = "m7i-flex.large" # 무료 플랜에서 쓸 수 있는 8GB 타입
  subnet_id              = aws_subnet.public.id
  vpc_security_group_ids = [aws_security_group.node.id]
  key_name               = aws_key_pair.admin.key_name
  iam_instance_profile   = aws_iam_instance_profile.node.name
  root_block_device {
    volume_type = "gp3"
    volume_size = 20
    encrypted   = true
  }
  metadata_options {
    http_tokens                 = "required" # IMDSv2만 허용
    http_put_response_hop_limit = 1          # 파드가 EC2 역할의 자격 증명을 가져가지 못하게 한다
  }
  tags = { Name = "iac-lab" }
  lifecycle { ignore_changes = [ami] } # 새 이미지가 나와도 서버를 갈아엎지 않는다
}

output "public_ip" {
  value = aws_instance.node.public_ip
}

output "backup_bucket" {
  value = aws_s3_bucket.backup.id
}
