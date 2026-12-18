data "vault_kv_secret_v2" "grafana_cloud_hosts" {
  mount = "secret"
  name  = var.grafana_cloud_hosts_secret_path
}

locals {
  alloy_cache_dir   = "${path.module}/.terraform/alloy-cache"
  alloy_binary_path = "${local.alloy_cache_dir}/alloy-linux-amd64-v${var.alloy_version}"

  alloy_configs = {
    for hostname, ip in var.pve_hosts :
    hostname => templatefile("${path.module}/templates/alloy-config.alloy.tftpl", {
      hostname = hostname
    })
  }

  credentials_hash = sha256(join("\n", [
    data.vault_kv_secret_v2.grafana_cloud_hosts.data["metrics_url"],
    data.vault_kv_secret_v2.grafana_cloud_hosts.data["metrics_username"],
    data.vault_kv_secret_v2.grafana_cloud_hosts.data["logs_url"],
    data.vault_kv_secret_v2.grafana_cloud_hosts.data["logs_username"],
    data.vault_kv_secret_v2.grafana_cloud_hosts.data["token"],
  ]))
}

resource "null_resource" "alloy_release" {
  triggers = {
    alloy_version = var.alloy_version
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    command     = <<-EOT
      set -euo pipefail
      mkdir -p '${local.alloy_cache_dir}'
      tmpdir="$(mktemp -d)"
      trap 'rm -rf "$tmpdir"' EXIT

      curl -fsSL \
        'https://github.com/grafana/alloy/releases/download/v${var.alloy_version}/alloy-linux-amd64.zip' \
        -o "$tmpdir/alloy.zip"

      python3 -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extract("alloy-linux-amd64", sys.argv[2])' \
        "$tmpdir/alloy.zip" \
        "$tmpdir"

      install -m 755 "$tmpdir/alloy-linux-amd64" '${local.alloy_binary_path}'
      '${local.alloy_binary_path}' --version
    EOT
  }
}

resource "null_resource" "alloy_pve_prod" {
  for_each = var.pve_hosts

  depends_on = [null_resource.alloy_release]

  triggers = {
    alloy_version    = var.alloy_version
    config_hash      = sha256(local.alloy_configs[each.key])
    credentials_hash = local.credentials_hash
  }

  connection {
    type  = "ssh"
    host  = each.value
    user  = "root"
    agent = true
  }

  provisioner "remote-exec" {
    inline = [
      "set -eu",
      "[ -f /etc/alloy ] && rm -f /etc/alloy || true",
      "mkdir -p /etc/alloy /var/lib/alloy",
      "chmod 700 /etc/alloy",
    ]
  }

  # Write Grafana Cloud credentials as a root-only env file. The values come
  # from Vault and are not rendered into the Alloy config or process arguments.
  provisioner "file" {
    content = sensitive(join("\n", [
      "GRAFANA_CLOUD_METRICS_URL=${data.vault_kv_secret_v2.grafana_cloud_hosts.data["metrics_url"]}",
      "GRAFANA_CLOUD_METRICS_USERNAME=${data.vault_kv_secret_v2.grafana_cloud_hosts.data["metrics_username"]}",
      "GRAFANA_CLOUD_LOGS_URL=${data.vault_kv_secret_v2.grafana_cloud_hosts.data["logs_url"]}",
      "GRAFANA_CLOUD_LOGS_USERNAME=${data.vault_kv_secret_v2.grafana_cloud_hosts.data["logs_username"]}",
      "GRAFANA_CLOUD_TOKEN=${data.vault_kv_secret_v2.grafana_cloud_hosts.data["token"]}",
    ]))
    destination = "/etc/alloy/grafana-cloud.env"
  }

  provisioner "remote-exec" {
    inline = [
      "set -euo pipefail",
      "chown root:root /etc/alloy/grafana-cloud.env",
      "chmod 600 /etc/alloy/grafana-cloud.env",
    ]
  }

  provisioner "file" {
    content     = local.alloy_configs[each.key]
    destination = "/etc/alloy/config.alloy"
  }

  provisioner "file" {
    source      = "${path.module}/templates/alloy.service"
    destination = "/etc/systemd/system/alloy.service"
  }

  provisioner "file" {
    source      = local.alloy_binary_path
    destination = "/tmp/alloy-linux-amd64"
  }

  provisioner "remote-exec" {
    inline = [
      "set -euo pipefail",
      "INSTALLED=$(alloy --version 2>/dev/null | awk '{print $3}' || echo none)",
      "TARGET=v${var.alloy_version}",
      "if [ \"$INSTALLED\" != \"$TARGET\" ]; then",
      "  echo \"Installing staged Alloy $TARGET (installed: $INSTALLED)\"",
      "  install -m 755 /tmp/alloy-linux-amd64 /usr/local/bin/alloy",
      "else",
      "  echo \"Alloy $TARGET already installed\"",
      "fi",
      "rm -f /tmp/alloy-linux-amd64",
      "systemctl daemon-reload",
      "systemctl enable alloy",
      "systemctl restart alloy",
      "sleep 3",
      "systemctl is-active --quiet alloy || { journalctl -u alloy --no-pager -n 50; exit 1; }",
    ]
  }
}

# ── Proxmox external metric server (PVE 9 native OpenTelemetry) ──────────────
# Cluster-wide config lives in /etc/pve/status.cfg (replicated by pmxcfs), so
# this only runs on one node. Pointing at 127.0.0.1 makes every node's pvestatd
# push its own metrics to its own local Alloy OTLP receiver (:4318).
resource "null_resource" "pve_metric_server" {
  count      = var.enable_pve_otlp_metrics ? 1 : 0
  depends_on = [null_resource.alloy_pve_prod]

  triggers = {
    endpoint = "127.0.0.1:4318/v1/metrics"
  }

  connection {
    type  = "ssh"
    host  = values(var.pve_hosts)[0]
    user  = "root"
    agent = true
  }

  provisioner "remote-exec" {
    inline = [
      "set -euo pipefail",
      "pvesh delete /cluster/metrics/server/alloy 2>/dev/null || true",
      "pvesh create /cluster/metrics/server/alloy \\",
      "  --type opentelemetry \\",
      "  --server 127.0.0.1 \\",
      "  --port 4318 \\",
      "  --otel-protocol http \\",
      "  --otel-path /v1/metrics \\",
      "  --otel-compression gzip",
      "pvesh get /cluster/metrics/server/alloy",
    ]
  }
}
