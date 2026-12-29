# 클러스터 위의 플랫폼: 네임스페이스, 비밀값, ArgoCD. 앱 자체는 ArgoCD가 Git에서 배포한다.
terraform {
  required_version = ">= 1.10"
  required_providers {
    helm       = { source = "hashicorp/helm", version = "~> 3.3" }
    kubernetes = { source = "hashicorp/kubernetes", version = "~> 3.6" }
    random     = { source = "hashicorp/random", version = "~> 3.9" }
  }
}

variable "kubeconfig" {
  description = "실습 전용 kubeconfig. ~/.kube/config 는 쓰지 않는다."
  type        = string
  default     = "../../.secrets/kubeconfig"
}

variable "revision" {
  description = "ArgoCD가 배포할 브랜치. 병합 전 시험할 때만 바꾼다."
  type        = string
  default     = "main"
}

variable "argocd_chart_version" {
  description = "ArgoCD 차트 버전. ArgoCD가 지원하는 쿠버네티스 범위 안에서 k3s와 번갈아 올린다."
  type        = string
  default     = "10.20.14"
}

variable "discord_webhook" {
  description = "알림 받을 Discord 웹훅. .secrets/platform.tfvars 에만 적는다. 없으면 알림은 Grafana 화면에만 뜬다."
  type        = string
  sensitive   = true
  default     = "http://127.0.0.1:9/unset"
}

provider "kubernetes" {
  config_path = var.kubeconfig
}

provider "helm" {
  kubernetes = { config_path = var.kubeconfig }
  # PC에 등록된 Helm 저장소 상태에 영향받지 않도록 전용 경로를 쓴다
  repository_config_path = "${path.module}/.terraform/helm/repositories.yaml"
  repository_cache       = "${path.module}/.terraform/helm/cache"
}

resource "kubernetes_namespace_v1" "this" {
  for_each = toset(["argocd", "argo-rollouts", "sensor"])
  metadata { name = each.key }
}

# 값은 tfstate에만 남는다 (Git 제외). 클러스터를 새로 만들어도 같은 값이 다시 들어간다.
resource "random_password" "sensor" {
  for_each = toset(["INFLUX_TOKEN", "INFLUX_PASSWORD", "INFLUX_READ_PASSWORD", "GRAFANA_PASSWORD"])
  length   = 32
  special  = false
}

resource "kubernetes_secret_v1" "sensor" {
  metadata {
    name      = "sensor-secrets"
    namespace = kubernetes_namespace_v1.this["sensor"].metadata[0].name
  }
  data = merge({ for k, v in random_password.sensor : k => v.result }, { DISCORD_WEBHOOK_URL = var.discord_webhook })
}

resource "helm_release" "argocd" {
  name       = "argocd"
  namespace  = kubernetes_namespace_v1.this["argocd"].metadata[0].name
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argo-cd"
  version    = var.argocd_chart_version
  timeout    = 600
  values = [yamlencode({
    dex            = { enabled = false } # 2GB VM이라 안 쓰는 구성요소는 끈다
    notifications  = { enabled = false }
    applicationSet = { replicas = 0 }
  })]
}

# 새 버전을 일부 파드에만 먼저 보내고, 지표가 나쁘면 되돌리는 컨트롤러
resource "helm_release" "rollouts" {
  name       = "argo-rollouts"
  namespace  = kubernetes_namespace_v1.this["argo-rollouts"].metadata[0].name
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argo-rollouts"
  version    = "2.44.2"
  values     = [yamlencode({ controller = { replicas = 1 } })]
}

# Application은 ArgoCD CRD가 생긴 뒤에만 만들 수 있어 별도 릴리스로 분리한다.
resource "helm_release" "apps" {
  name       = "apps"
  namespace  = helm_release.argocd.namespace
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argocd-apps"
  version    = "2.0.10"
  depends_on = [kubernetes_secret_v1.sensor, helm_release.rollouts]
  values = [yamlencode({
    applications = {
      sensor = {
        namespace   = "argocd"
        project     = "default"
        source      = { repoURL = "https://github.com/naramharam/iac-lab.git", targetRevision = var.revision, path = "apps/sensor" }
        destination = { server = "https://kubernetes.default.svc", namespace = "sensor" }
        syncPolicy  = { automated = { prune = true, selfHeal = true }, syncOptions = ["PruneLast=true"] } # 새 것이 정상이 된 뒤 옛 것을 지운다
      }
    }
  })]
}
