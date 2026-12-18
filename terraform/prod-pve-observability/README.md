# terraform/prod-pve-observability

Baseline Grafana Alloy collection for simulated-production Proxmox/Linux hosts
(`pve-prod-1`, `pve-prod-2`, `pve-prod-3`). This module is intentionally small
and reversible: it installs a systemd-managed Alloy binary on each host, writes
root-only Grafana Cloud credentials from Vault, ships node-exporter-style host
metrics, optionally enables Proxmox VE 9 native OTLP metrics, and ships a narrow
allowlist of basic journald logs.

## Scope and blast radius

- Runs over SSH as `root` to each host in `var.pve_hosts`.
- Creates/updates `/etc/alloy/config.alloy`, `/etc/alloy/grafana-cloud.env`,
  `/etc/systemd/system/alloy.service`, and `/var/lib/alloy`.
- Downloads the configured Alloy release from GitHub on the Terraform
  workstation, stages the binary to each host over SSH/SCP, and installs it if
  the host binary is missing or at a different version. The production hosts do
  not need direct GitHub release-asset egress for Alloy installation.
- Enables/restarts only the `alloy` systemd service on each host.
- When `enable_pve_otlp_metrics = true` (default), creates/replaces the
  cluster-wide Proxmox metric-server entry named `alloy` so each node's
  `pvestatd` pushes local OTLP metrics to `127.0.0.1:4318/v1/metrics`.
- Does **not** reboot nodes, restart Proxmox services, alter storage, alter VMs,
  or install auditd/audit rules.

Apply one host at a time for first rollout to keep the blast radius to one
production Proxmox node plus the metric-server entry when that step is enabled.
The workstation running Terraform must be able to reach GitHub release assets
and have `curl` plus `python3` available to fetch and unpack the Alloy release
before Terraform stages it to hosts.

## Credential contract

The module reads a source-specific, write-only Grafana Cloud ingest credential
from Vault:

- Mount: `secret`
- Default path: `platform/production/grafana-cloud/hosts`
- Expected keys:
  - `metrics_url`
  - `metrics_username`
  - `logs_url`
  - `logs_username`
  - `token`

`terraform/grafana-cloud` owns that Vault path and mints the token from the
`prod-host-observability-write` Cloud Access Policy with only `metrics:write`
and `logs:write`. Do not commit or hand-copy the token into this directory.
On hosts the token is written only to `/etc/alloy/grafana-cloud.env` with mode
`0600`.

## Labels

All metrics and logs are labeled to distinguish simulated production from the
DevOps/homelab sources:

| Label | Value |
| --- | --- |
| `environment` | `production` |
| `cluster` | `pve-prod` |
| `instance` | Hostname from `var.pve_hosts` (`pve-prod-1`, etc.) |
| `job` | `pve-prod-node` for host metrics, `pve-prod-journal` for logs |

Proxmox OTLP metrics also receive `environment`, `cluster`, and `instance` via
Alloy's OTLP attributes processor.

## Log policy

Basic logs are enabled with an allowlist rather than a broad journal firehose.
The first batch includes only low-volume operational/auth sources:

- `ssh.service` / `sshd.service`
- `sudo` (`SYSLOG_IDENTIFIER=sudo`)
- `pveproxy.service`
- `pvedaemon.service`
- `pvestatd.service`
- `corosync.service`
- `alloy.service`

High-volume or sensitive sources such as auditd, full process execution, broad
journald collection, and Kubernetes/Talos logs are deliberately out of scope for
this baseline. Production auth/identity-change telemetry is tracked separately
by issue #41.

## Apply

1. Create or update the production host ingest credential first:

   ```bash
   cd terraform/grafana-cloud
   export VAULT_ADDR=https://vault.lab.hezebonica.ca
   export VAULT_TOKEN=<token>
   terraform init
   terraform plan \
     -var 'grafana_cloud_region=<e.g. prod-us-east-0>' \
     -var 'grafana_cloud_stack_id=<numeric stack ID>'
   terraform apply \
     -var 'grafana_cloud_region=<e.g. prod-us-east-0>' \
     -var 'grafana_cloud_stack_id=<numeric stack ID>'
   ```

   Before apply, confirm the plan creates/keeps
   `vault_kv_secret_v2.prod_hosts_grafana_cloud` and does not rewrite any token
   to an empty string.

2. Plan the host rollout from this module:

   ```bash
   cd ../prod-pve-observability
   terraform init
   terraform plan
   ```

3. First rollout: apply one host at a time. Disable the cluster-wide PVE OTLP
   metric-server step while installing the per-host services, then run one
   un-targeted apply to add the metric-server entry after all Alloy receivers
   are up:

   ```bash
   terraform apply \
     -target='null_resource.alloy_pve_prod["pve-prod-1"]' \
     -var 'enable_pve_otlp_metrics=false'

   terraform apply \
     -target='null_resource.alloy_pve_prod["pve-prod-2"]' \
     -var 'enable_pve_otlp_metrics=false'

   terraform apply \
     -target='null_resource.alloy_pve_prod["pve-prod-3"]' \
     -var 'enable_pve_otlp_metrics=false'

   terraform plan
   terraform apply
   ```

   For later reconciles, prefer a normal un-targeted plan/apply.

## Verification

On each host:

```bash
ssh root@pve-prod-1 'systemctl is-active alloy && systemctl status alloy --no-pager -l'
ssh root@pve-prod-1 'journalctl -u alloy --no-pager -n 80'
ssh root@pve-prod-1 'test $(stat -c %a /etc/alloy/grafana-cloud.env) = 600'
```

If PVE OTLP metrics are enabled, verify the cluster metric-server entry once:

```bash
ssh root@pve-prod-1 'pvesh get /cluster/metrics/server/alloy'
```

In Grafana Cloud Explore, confirm metrics arrive with the production labels:

```promql
up{environment="production", cluster="pve-prod", job="pve-prod-node"}
node_uname_info{environment="production", cluster="pve-prod", job="pve-prod-node"}
```

Expected instances: `pve-prod-1`, `pve-prod-2`, `pve-prod-3`.

Confirm the allowlisted logs arrive in Loki:

```logql
{environment="production", cluster="pve-prod", job="pve-prod-journal"}
{environment="production", cluster="pve-prod", job="pve-prod-journal", instance="pve-prod-1"}
```

## Rollback / disable

Disable Alloy on one host without removing files:

```bash
ssh root@pve-prod-1 'systemctl disable --now alloy'
```

Remove the Alloy service/config from one host:

```bash
ssh root@pve-prod-1 'systemctl disable --now alloy || true; rm -f /etc/systemd/system/alloy.service; systemctl daemon-reload; rm -rf /etc/alloy /var/lib/alloy'
```

Disable the Proxmox cluster-wide OTLP metric-server entry:

```bash
ssh root@pve-prod-1 'pvesh delete /cluster/metrics/server/alloy'
```

Terraform-state cleanup after a manual rollback, if you want Terraform to stop
tracking the remote objects rather than recreate them on the next apply:

```bash
terraform state rm 'null_resource.alloy_pve_prod["pve-prod-1"]'
terraform state rm 'null_resource.pve_metric_server[0]'
```

To revoke only this producer's Grafana Cloud ingest credential, rotate or delete
`grafana_cloud_access_policy_token.prod_hosts` from `terraform/grafana-cloud`.
Always run `terraform plan` first and watch for the create-only token trap
described in `terraform/grafana-cloud/README.md`.
