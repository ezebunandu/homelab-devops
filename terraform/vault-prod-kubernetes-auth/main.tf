locals {
  auth_mount_path                    = "kubernetes-prod"
  eso_service_account_name           = "external-secrets"
  eso_service_account_namespace      = "external-secrets"
  policy_name                        = "prod-k8s-grafana-cloud-read"
  role_name                          = "prod-external-secrets"
  grafana_cloud_k8s_secret_data_path = "secret/data/platform/production/grafana-cloud/k8s"
}

resource "vault_auth_backend" "kubernetes_prod" {
  type        = "kubernetes"
  path        = local.auth_mount_path
  description = "Production Kubernetes auth for External Secrets Operator"
}

resource "vault_kubernetes_auth_backend_config" "kubernetes_prod" {
  backend                = vault_auth_backend.kubernetes_prod.path
  kubernetes_host        = var.production_kubernetes_host
  kubernetes_ca_cert     = chomp(var.production_kubernetes_ca_cert_pem)
  disable_local_ca_jwt   = true
  disable_iss_validation = true

  # Intentionally omit token_reviewer_jwt. Vault uses the short-lived ESO login
  # JWT for TokenReview; homelab-platform grants that service account
  # system:auth-delegator in the production cluster.
}

resource "vault_policy" "prod_k8s_grafana_cloud_read" {
  name = local.policy_name

  policy = <<-EOT
    path "${local.grafana_cloud_k8s_secret_data_path}" {
      capabilities = ["read"]
    }
  EOT
}

resource "vault_kubernetes_auth_backend_role" "prod_external_secrets" {
  backend                          = vault_auth_backend.kubernetes_prod.path
  role_name                        = local.role_name
  bound_service_account_names      = [local.eso_service_account_name]
  bound_service_account_namespaces = [local.eso_service_account_namespace]
  audience                         = "vault"
  token_policies                   = [vault_policy.prod_k8s_grafana_cloud_read.name]
  token_ttl                        = 3600
}
