variable "alloy_version" {
  description = "Grafana Alloy release version to install (without leading 'v'). Check https://github.com/grafana/alloy/releases for the latest."
  type        = string
  default     = "1.17.0"
}

variable "pve_hosts" {
  description = "Map of production Proxmox hostname to management IP/FQDN. Alloy is installed on each host."
  type        = map(string)
  default = {
    pve-prod-1 = "192.168.227.3"
    pve-prod-2 = "192.168.227.4"
    pve-prod-3 = "192.168.227.5"
  }
}

variable "grafana_cloud_hosts_secret_path" {
  description = "KV v2 secret path under the 'secret' mount containing production host Grafana Cloud ingest endpoints, usernames, and source-specific write-only token."
  type        = string
  default     = "platform/production/grafana-cloud/hosts"
}

variable "enable_pve_otlp_metrics" {
  description = "Enable the cluster-wide Proxmox VE 9 OpenTelemetry metric server pointed at each host's local Alloy receiver."
  type        = bool
  default     = true
}
