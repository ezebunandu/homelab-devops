# Deploy production Kubernetes baseline monitoring

This runbook covers issue #33: the Kubernetes-side baseline monitoring path for the simulated-production cluster.

## What this deploys

The GitOps change in `homelab-platform` deploys Grafana's `k8s-monitoring` Helm chart into the production cluster's `monitoring` namespace:

- Alloy metrics collector for kubelet, cAdvisor/resource metrics, kube-state-metrics, API server, controller-manager, scheduler, and CoreDNS.
- Alloy singleton collector for Kubernetes events.
- Bundled kube-state-metrics and node-exporter.
- ExternalSecret `grafana-cloud-credentials`, sourced from Vault path `secret/platform/production/grafana-cloud/k8s`.

The day-one production values intentionally do **not** enable broad pod log collection. Kubernetes events are sent to Grafana Cloud Logs; pod logs stay staged until there is an allowlist and cost/privacy review.

## Safety and blast radius

This mutates the live production Kubernetes cluster. Do not run apply/sync commands without explicit maintainer approval in the session where the action is performed.

Expected blast radius:

- `terraform/grafana-cloud` creates/rotates one production Kubernetes write-only Grafana Cloud Access Policy token and writes a Vault KV value.
- Production ArgoCD AppProject guardrails are updated to allow the Grafana Helm repo, `monitoring` namespace, and monitoring RBAC/Alloy resources.
- Production ArgoCD creates or updates the `monitoring` namespace, one ExternalSecret, the k8s-monitoring Helm release, RBAC, service accounts, Alloy workloads, kube-state-metrics, and node-exporter.
- Grafana Cloud receives additional production metrics and Kubernetes event logs labelled with `environment="production"` and `cluster="prod"`.

No node reboots, Talos machine config changes, Terraform applies against Proxmox/Talos, or destructive Kubernetes changes are part of this runbook.

## Preconditions

- Production ArgoCD root from `docs/runbooks/production-argocd-root.md` is applied and can reconcile `clusters/production/apps` from `homelab-platform`.
- Vault is reachable by External Secrets Operator in the production cluster, and a `ClusterSecretStore` named `vault` exists.
- `terraform/grafana-cloud` can authenticate to Vault and Grafana Cloud via the existing bootstrap secret.
- `KUBECONFIG` points at the production cluster for the validation and manual sync commands.

Confirm target cluster before live steps:

```bash
kubectl config current-context
kubectl get nodes -o wide
kubectl -n argocd get applications -o wide
```

## 1. Plan and apply Grafana Cloud credentials

From `terraform/grafana-cloud` in this repo:

```bash
export VAULT_ADDR=https://vault.lab.hezebonica.ca
export VAULT_TOKEN=<token>

terraform init
terraform fmt
terraform validate
terraform plan \
  -var 'grafana_cloud_region=<region>' \
  -var 'grafana_cloud_stack_id=<stack-id>'
```

Review the plan before apply. The expected credential delta for this issue is:

- `grafana_cloud_access_policy.prod_k8s`
- `grafana_cloud_access_policy_token.prod_k8s`
- `vault_kv_secret_v2.prod_k8s_grafana_cloud`

Check that no existing Vault write-back is replacing a valid token with an empty value. See `terraform/grafana-cloud/README.md` for the create-only token failure mode.

Apply only after explicit approval:

```bash
terraform apply \
  -var 'grafana_cloud_region=<region>' \
  -var 'grafana_cloud_stack_id=<stack-id>'
```

Validate the Vault handoff without printing the token:

```bash
vault kv get -field=metrics_url secret/platform/production/grafana-cloud/k8s
vault kv get -field=logs_url secret/platform/production/grafana-cloud/k8s
vault kv get -field=metrics_username secret/platform/production/grafana-cloud/k8s | wc -c
vault kv get -field=logs_username secret/platform/production/grafana-cloud/k8s | wc -c
vault kv get -field=token secret/platform/production/grafana-cloud/k8s | wc -c
```

## 2. Reconcile the production GitOps apps

After the `homelab-platform` change has merged to the branch production ArgoCD reads, first re-apply the production AppProject from the `homelab-platform` checkout. This updates the existing production guardrails to allow the Grafana Helm repo, the `monitoring` namespace, and the RBAC/Alloy resources rendered by the chart.

```bash
cd /home/hezebonica/Documents/homelab-platform
kubectl apply -f clusters/production/bootstrap/appproject-production.yaml
```

Then sync the production root and the monitoring child apps.

```bash
argocd app diff production-root
argocd app sync production-root
argocd app wait production-root --health --sync --timeout 180

argocd app diff prod-k8s-monitoring-secrets
argocd app sync prod-k8s-monitoring-secrets
argocd app wait prod-k8s-monitoring-secrets --health --sync --timeout 180

argocd app diff prod-k8s-monitoring
argocd app sync prod-k8s-monitoring
argocd app wait prod-k8s-monitoring --health --sync --timeout 300
```

If using the ArgoCD UI, review the diffs before each manual sync. The production root and child apps are intentionally manual-sync only.

## 3. Kubernetes validation

```bash
kubectl -n monitoring get externalsecret grafana-cloud-credentials
kubectl -n monitoring get secret grafana-cloud-credentials
kubectl -n monitoring get alloy.collectors.grafana.com
kubectl -n monitoring get deploy,ds,sts,pods -o wide
kubectl -n monitoring rollout status deploy/k8s-monitoring-alloy-operator --timeout=3m
kubectl -n monitoring rollout status deploy/k8s-monitoring-kube-state-metrics --timeout=3m
kubectl -n monitoring rollout status ds/k8s-monitoring-node-exporter --timeout=3m
```

Check collector logs for push errors without exposing credentials. The Alloy
operator creates the metrics and singleton collector pods from Alloy custom
resources; if the label selectors below differ in-cluster, first locate the pods
with `kubectl -n monitoring get pods --show-labels | grep alloy`.

```bash
kubectl -n monitoring logs -l app.kubernetes.io/instance=k8s-monitoring-alloy-metrics -c alloy --tail=100 \
  | grep -Ei 'error|401|429|remote_write|loki' || true
kubectl -n monitoring logs -l app.kubernetes.io/instance=k8s-monitoring-alloy-singleton -c alloy --tail=100 \
  | grep -Ei 'error|401|429|loki' || true
```

## 4. Grafana Cloud validation

Use Explore or dashboard queries scoped to production labels. Examples:

```promql
up{cluster="prod", environment="production"}
kube_node_info{cluster="prod", environment="production"}
kube_pod_status_phase{cluster="prod", environment="production"}
apiserver_request_total{cluster="prod", environment="production"}
scheduler_schedule_attempts_total{cluster="prod", environment="production"}
```

For Kubernetes events in Loki:

```logql
{cluster="prod", environment="production", service="kubernetes-events"}
```

Record after rollout:

- Whether node, workload, and control-plane metrics are present.
- Whether kube-state-metrics is present.
- Whether Kubernetes event logs are present.
- Any missing Talos/control-plane targets.
- Initial active-series and log-ingest observations for the new production labels.

## Cardinality and cost review

The production values use chart default metric allowlists and add conservative relabel drops for known unbounded identifiers such as UIDs and container/image IDs. After rollout, review Grafana Cloud usage/cardinality for:

- sudden active-series spikes under `cluster="prod"`;
- unexpectedly high `namespace`, `pod`, `container`, `node`, or `reason` cardinality;
- any metric labels containing UIDs, full image digests, request IDs, raw IPs, usernames, full URLs, or arbitrary error strings;
- event log bursts from CrashLoopBackOff, FailedScheduling, image pull failures, cert/secret failures, or noisy controllers.

Do not enable broad pod logs until an allowlist, expiry, sensitivity review, and rollback path are documented.

## Rollback / disable

To disable Kubernetes baseline monitoring, delete or stop syncing the two production child apps:

```bash
kubectl -n argocd delete application prod-k8s-monitoring --ignore-not-found
kubectl -n argocd delete application prod-k8s-monitoring-secrets --ignore-not-found
```

If ArgoCD finalizers hang, inspect child resources before manually removing finalizers.

To narrow quickly without deleting the whole stack, update the production values in `homelab-platform` and resync:

- set `clusterEvents.enabled=false` to stop Kubernetes events;
- keep `podLogsViaLoki.enabled=false` unless explicitly reviewed;
- set `hostMetrics.enabled=false` to stop node-exporter host metrics;
- set `clusterMetrics.controlPlane.enabled=false` if a control-plane scrape causes noise.

Disabling this source makes production Kubernetes/node/control-plane dashboards, telemetry no-data checks, and future detections depending on `cluster="prod"` Kubernetes metrics/events blind. Retained Grafana Cloud data does not need deletion unless a privacy issue is found.

Token rotation/repair:

```bash
cd terraform/grafana-cloud
terraform plan -replace=grafana_cloud_access_policy_token.prod_k8s \
  -var 'grafana_cloud_region=<region>' \
  -var 'grafana_cloud_stack_id=<stack-id>'
terraform apply -replace=grafana_cloud_access_policy_token.prod_k8s \
  -var 'grafana_cloud_region=<region>' \
  -var 'grafana_cloud_stack_id=<stack-id>'

kubectl -n monitoring annotate externalsecret grafana-cloud-credentials \
  force-sync=$(date +%s) --overwrite
kubectl -n monitoring get deploy,ds,sts,pods | grep -E 'alloy-metrics|alloy-singleton'
# Restart the generated Alloy collector workloads shown above; if no rollout
# target is exposed, delete only the metrics/singleton collector pods and let the
# owning controller recreate them.
```

## Issue update

After validation, comment on #33 with:

```markdown
Production Kubernetes monitoring rollout result:

- Grafana Cloud credential apply: planned/applied, no token values printed
- `prod-k8s-monitoring-secrets`: Synced/Healthy or details
- `prod-k8s-monitoring`: Synced/Healthy or details
- Metrics present: node/workload/control-plane/kube-state-metrics yes/no
- Events present: yes/no
- Labels verified: `environment="production"`, `cluster="prod"` yes/no
- Cardinality/cost review: initial observations
- Rollback documented: yes
- Follow-ups: telemetry health alerts/dashboard in #34/#35, audit shipping in #39
```
