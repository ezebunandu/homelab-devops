variable "production_kubernetes_host" {
  description = "Production Kubernetes API endpoint Vault uses for TokenReview. This is intentionally separate from the service-account token audience used by ESO."
  type        = string
  default     = "https://192.168.227.20:6443"

  validation {
    condition     = startswith(var.production_kubernetes_host, "https://")
    error_message = "production_kubernetes_host must be an https:// URL."
  }
}

variable "production_kubernetes_ca_cert_pem" {
  description = "PEM-encoded production Kubernetes CA certificate used by Vault when calling the production API server for TokenReview. Pass via TF_VAR_... or a local, untracked tfvars file."
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("-----BEGIN CERTIFICATE-----", var.production_kubernetes_ca_cert_pem)) && can(regex("-----END CERTIFICATE-----", var.production_kubernetes_ca_cert_pem))
    error_message = "production_kubernetes_ca_cert_pem must be a PEM-encoded certificate."
  }
}
