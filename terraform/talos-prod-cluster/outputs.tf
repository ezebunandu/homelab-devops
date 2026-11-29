output "kubeconfig" {
  description = "Production Kubernetes admin kubeconfig. Store securely outside git."
  value       = talos_cluster_kubeconfig.cluster.kubeconfig_raw
  sensitive   = true
}

output "talosconfig" {
  description = "Production talosctl client config. Store securely outside git."
  value       = data.talos_client_configuration.this.talos_config
  sensitive   = true
}

output "node_ips" {
  description = "Production Talos node name → IP map."
  value       = { for name, node in var.nodes : name => node.ip }
}

output "cluster_vip" {
  description = "Production Kubernetes API VIP."
  value       = var.cluster_vip
}

output "bootstrap_node_ip" {
  description = "Production Talos node IP used for initial bootstrap and direct API fallback."
  value       = var.nodes[var.bootstrap_node_name].ip
}

output "talos_image_file_ids" {
  description = "Per-production-host Proxmox file IDs for the staged Talos Image Factory disk image."
  value       = { for host, image in proxmox_virtual_environment_download_file.talos_image : host => image.id }
}
