# Production telemetry pipeline health

This runbook covers the production telemetry-health alerts and dashboard managed by `terraform/grafana-alerts` for issue #34.

## What this deploys

`terraform/grafana-alerts` creates:

- Grafana folder `Production / Cost & Telemetry`.
- Grafana alert rule group `prod-telemetry`.
- Grafana contact point `prod-default`, initially reusing the same Discord webhook as homelab alerts.
- A notification-policy branch matching `environment="production"` and `source="telemetry-health"`.
- Dashboard `Production Telemetry Pipeline Health` for source presence and blind-spot checks.

These rules watch whether required production telemetry sources are present before downstream dashboards, alerts, or detections are trusted.

## Safety and blast radius

This changes Grafana Cloud alerting and dashboards only. It does not mutate Proxmox, Talos, Kubernetes, collectors, Vault secrets, or Grafana Cloud ingest credentials.

Expected blast radius:

- New production telemetry alerts may notify Discord through the prod-specific Grafana contact point.
- The singleton Grafana notification-policy tree is updated by Terraform, as this module already owns it.
- A new dashboard is created in the production telemetry folder.

No `terraform apply` should be run without explicit maintainer approval in the session where it is performed. Always review `terraform plan` first.

## Alert coverage

| Rule | Backend | Healthy expectation | Severity | Blind when firing |
|---|---|---|---|---|
| `ProdPVEHostMetricsMissing` | Prometheus/Mimir | `up{environment="production", cluster="pve-prod", job="pve-prod-node"}` has at least one sample in 15m. | `critical` | Production host/node metrics and host-dependent alerts. |
| `ProdPVEHostScrapeTargetDown` | Prometheus/Mimir | The production PVE host scrape target is not `up == 0`. | `critical` | Production host scrape health and host-dependent alerts. |
| `ProdKubernetesNodeMetricsMissing` | Prometheus/Mimir | `kube_node_info{environment="production", cluster="prod"}` has samples in 15m. | `critical` | Production Kubernetes node inventory and node/workload health views. |
| `ProdKubernetesKubeStateMetricsMissing` | Prometheus/Mimir | `kube_pod_status_phase{environment="production", cluster="prod"}` has samples in 15m. | `critical` | Workload/object-state alerts based on kube-state-metrics. |
| `ProdKubernetesControlPlaneMetricsMissing` | Prometheus/Mimir | `apiserver_request_total{environment="production", cluster="prod"}` has samples in 15m. | `critical` | Control-plane health and API-server dependent alerts. |
| `ProdKubernetesScrapeTargetDown` | Prometheus/Mimir | No `up{environment="production", cluster="prod"}` target is down for 10m. | `warning` | Partial Kubernetes scrape coverage. |
| `ProdPVEJournalPipelineStale` | Loki | The allowlisted PVE journal selector has at least one log line in 24h. | `warning` | Production host log investigation and future host-log detections. |

The Kubernetes events pipeline is intentionally represented on the dashboard and in validation queries, not as a critical no-data alert in this slice. Kubernetes events can be naturally quiet; promote it to an alert only after observed baseline volume makes a stale-data window actionable.

## Grafana Explore validation queries

Run these in Grafana Cloud Explore after planning/applying the alert module.

### Production PVE host metrics

```promql
up{environment="production", cluster="pve-prod", job="pve-prod-node"}
```

Healthy result: at least one series with value `1`. A `0` indicates the target is down. No series indicates the production PVE host metrics source is missing or stale.

### Production Kubernetes scrape targets

```promql
up{environment="production", cluster="prod"}
```

Healthy result: expected production Kubernetes scrape targets are present and have value `1`. A value of `0` indicates a degraded scrape target.

### Production Kubernetes node and kube-state metrics

```promql
kube_node_info{environment="production", cluster="prod"}
kube_pod_status_phase{environment="production", cluster="prod"}
```

Healthy result: production node inventory and workload-state series are present. No series means Kubernetes dashboards and many workload alerts are blind.

### Production Kubernetes control-plane metrics

```promql
apiserver_request_total{environment="production", cluster="prod"}
```

Healthy result: API server request counter series are present and updating. No series means control-plane health alerts may be blind.

### Production PVE journal logs

```logql
{environment="production", cluster="pve-prod", job="pve-prod-journal"}
```

Healthy result: allowlisted production host journal logs appear over a conservative window. If this selector is quiet for 24h, verify whether the host is genuinely quiet before treating it as log-shipping failure.

### Production Kubernetes events

```logql
{environment="production", cluster="prod", service="kubernetes-events"}
```

Healthy result: recent events appear when the cluster emits Kubernetes events. A quiet result can be normal; use this as dashboard/runbook visibility until baseline volume supports an actionable no-data alert.

## Remote-write and log-shipping self-metrics gap

This slice uses backend-observed source presence and `up` target state. It does not yet alert on Alloy remote-write, Loki write, queue, retry, or dropped-entry counters because the current production collector self-metrics are not documented here as reliable alert inputs.

Follow-up: once Alloy self-scrape metrics are confirmed for production collectors, add warning rules for remote-write failures, log-shipping failures, queue backpressure, and dropped samples/logs with labels `environment="production"`, `layer="telemetry"`, and `source="telemetry-health"`.

## Rollback / tuning

To disable all production telemetry-health rules and dashboard, revert the `terraform/grafana-alerts` change that adds `grafana_rule_group.prod_telemetry`, `grafana_dashboard.prod_telemetry_health`, `grafana_folder.production_telemetry`, `grafana_contact_point.prod_default`, and the production notification-policy branch, then run `terraform plan` and apply only after approval.

To tune a noisy rule without removing the whole slice:

- Increase the `absent_over_time` window for missing/stale signals.
- Increase the rule `for` duration.
- Change `ProdPVEJournalPipelineStale` to dashboard-only if the allowlisted journal source proves naturally quiet for more than 24h.
- Keep labels low-cardinality: use stable labels such as `environment`, `cluster`, `layer`, `service`, `source`, and `severity`; do not group on raw IPs, pod UIDs, container IDs, usernames, full URLs, request IDs, or secret paths.

Disabling these rules makes production observability health less trustworthy: downstream production host metrics, Kubernetes metrics, host-log investigation, and future detection rules can go blind silently.
