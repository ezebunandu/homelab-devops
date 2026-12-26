# terraform/grafana-cloud

Central home for the write-only and read-only Access Policies + tokens that
let each telemetry source push to (or, for the correlator, read from)
Grafana Cloud. Mints a separate policy per source, so any one source can be
revoked/rotated in isolation, and writes each token back to Vault for
consumers (currently: homelab-platform's ExternalSecrets and the production
host Alloy Terraform module).

## One-time bootstrap (why, and how)

Two Vault secrets are manually pre-seeded rather than minted by this module,
because they hold values Terraform has no way to generate or fetch on its
own — Terraform only merges them with what it *does* mint (access-policy
tokens) before writing the combined result back to Vault for consumers.

- `secret/grafana-cloud` — the stack's ingest endpoints/usernames and the
  Cloud `accesspolicies:write` management token this module authenticates
  with. Pre-existing; not covered here.
- `secret/correlator-bootstrap` — the query-volume-anomaly correlator's
  non-Grafana-Cloud secrets. The correlator polls Grafana Cloud's Alerting
  API for firing anomaly alerts rather than receiving a pushed webhook (no
  Tailscale/Funnel, no inbound exposure of any kind), so all it needs beyond
  its own minted Cloud Access Policy token is somewhere to post to and a way
  to read alert state. Seed once by hand:

  ```bash
  vault kv put secret/correlator-bootstrap \
    discord_webhook_url=<same Discord webhook URL as grafana-alerts' discord_webhook_url var — reused, not separate> \
    grafana_stack_alert_reader_token=<stack-level Grafana service account token, READ-ONLY — see role below>
  ```

  Create that service account with **no basic role**, then attach only the
  **"Instances and Silences Reader"** fixed role (internal ID
  `fixed:alerting.instances:reader`, grants `alert.instances:read` — that
  display name is what shows up in the role picker; the internal ID doesn't
  appear there directly, confirmed against Grafana's own RBAC fixed-role
  reference).

  `grafana_stack_alert_reader_token` is deliberately a **separate, narrower**
  credential from `terraform/grafana-alerts`' own `stack_sa_token` (which has
  `alerting.provisioning:writer` + `folders:writer` — the correlator never
  needs to write alerting config, only read current alert state).

  `terraform/grafana-cloud` reads this, merges in the access-policy token it
  mints plus `stack_url` (already read from `secret/grafana-cloud`), and
  writes the combined secret to `secret/platform/correlator` (the path
  homelab-platform's ExternalSecret reads from). It is the **sole writer**
  of that path.

## Apply

```bash
export VAULT_ADDR=https://vault.lab.hezebonica.ca
export VAULT_TOKEN=<token>

terraform init
terraform apply \
  -var 'grafana_cloud_region=<e.g. prod-us-east-0>' \
  -var 'grafana_cloud_stack_id=<numeric stack ID>'
```

Apply this module **before** `terraform/grafana-alerts` when standing up the
correlator for the first time — the correlator's Vault secret (and therefore
its ExternalSecret in homelab-platform) needs to exist before anything
downstream can consume it.

Apply this module **before** `terraform/prod-pve-observability` when rolling
out simulated-production host telemetry. It creates the
`prod-host-observability-write` Cloud Access Policy token and writes the host
handoff secret to `secret/platform/production/grafana-cloud/hosts`, which that
module reads to render `/etc/alloy/grafana-cloud.env` on each `pve-prod` host.

Apply this module **before** enabling production Kubernetes monitoring in
`homelab-platform`. It creates the `prod-k8s-observability-write` Cloud Access
Policy token and writes the Kubernetes handoff secret to
`secret/platform/production/grafana-cloud/k8s`, which the production cluster's
`grafana-cloud-credentials` ExternalSecret reads in the `monitoring` namespace.

## Failure modes (read this when the alerts say DatasourceNoData)

### The create-only token trap (2026-12-07 incident)

`grafana_cloud_access_policy_token.<name>.token` is a **create-only** value:
the Grafana Cloud API never returns token secrets on read. On any later
`terraform apply`, the provider's refresh can therefore **null the token
attribute in state**. When that happens, the same apply re-renders
`vault_kv_secret_v2.k8s_grafana_cloud` with `token = ""` and **overwrites the
good token in Vault with an empty string** — with no error anywhere.

Symptoms arrive late and look like something else:

1. The apply that empties the token causes **no immediate outage** — running
   Alloy pods keep the token they loaded at startup (config is read once).
2. The **next pod restart** (days or months later) loads `""` and every push
   fails: `401 Unauthorized: authentication error: invalid token`.
3. With no data reaching the `grafanacloud-prom` datasource, every alert rule
   fires `DatasourceNoData` (e.g. KubeNodeNotReady, KubeControlPlaneTargetDown)
   — read these as "metrics pipeline silent", not as real node/PV events.

Diagnosis ladder (fastest first):

```bash
# 1. Are pushes failing, and how?
kubectl -n monitoring logs -l app.kubernetes.io/name=alloy-metrics -c alloy --tail=50 \
  | grep -E "401|error" | tail -5

# 2. Does the deployed token authenticate at the push endpoint?
#    (HTTP 400/405 = auth OK, bad request; HTTP 401 = bad/empty token)
T=$(kubectl -n monitoring get secret grafana-cloud-credentials -o jsonpath='{.data.token}' | base64 -d)
U=$(kubectl -n monitoring get secret grafana-cloud-credentials -o jsonpath='{.data.metrics-username}' | base64 -d)
curl -s -o /dev/null -w "%{http_code}\n" -u "$U:$T" -X POST \
  https://prometheus-prod-32-prod-ca-east-0.grafana.net/api/prom/push

# 3. Has Terraform state lost the token? (len=0 means the trap fired)
#    terraform state show grafana_cloud_access_policy_token.k8s | grep token
```

Repair (restores this module as sole owner of the Vault path):

```bash
terraform apply -replace=grafana_cloud_access_policy_token.k8s
kubectl -n monitoring annotate externalsecret grafana-cloud-credentials \
  force-sync=$(date +%s) --overwrite
kubectl -n monitoring rollout restart ds k8s-monitoring-alloy-metrics
```

For simulated-production host telemetry, replace the host token instead and
restart Alloy one host at a time:

```bash
terraform apply -replace=grafana_cloud_access_policy_token.prod_hosts
ssh root@pve-prod-1 'systemctl restart alloy'
ssh root@pve-prod-2 'systemctl restart alloy'
ssh root@pve-prod-3 'systemctl restart alloy'
```

For simulated-production Kubernetes telemetry, replace the production
Kubernetes token, force the ExternalSecret refresh, and restart the production
collectors created by the Alloy operator:

```bash
terraform apply -replace=grafana_cloud_access_policy_token.prod_k8s
kubectl -n monitoring annotate externalsecret grafana-cloud-credentials \
  force-sync=$(date +%s) --overwrite
kubectl -n monitoring get deploy,ds,sts,pods | grep -E 'alloy-metrics|alloy-singleton'
# Restart the generated Alloy collector workloads shown above, or delete only
# the matching collector pods and let their owning controller recreate them.
```

**Prevention:** always `terraform plan` before apply on this module and check
that `vault_kv_secret_v2.k8s_grafana_cloud` is not rewriting the token to an
empty value. Never `vault kv put/patch` the `token` field by hand — the next
apply will treat it as drift and clobber it; use `-replace` instead.

### Token types: CAP vs stack service-account (do not mix)

Everything in the Grafana Cloud management + ingest chain is a **Cloud Access
Policy (CAP) token** (`glc_ey…` prefix) — scoped at the org/account level:

- `management_token` (input, `secret/grafana-cloud`): scope
  `accesspolicies:write` — lets the provider mint policies.
- Minted ingest tokens: scopes `metrics:write` / `logs:write` — the only
  tokens the push gateways accept.

A **stack service-account token** (`glsa…` prefix) authenticates against the
stack's Grafana instance API (`/api/org` returns 200 — even with Admin role)
but is **rejected with 401 by the metrics/logs push gateways**. A 200 on the
instance API proves nothing about push authorization. (The *one* deliberate
exception is `grafana_stack_alert_reader_token` for the correlator, which
only ever talks to the stack's Alerting API — that's exactly where an SA
token belongs.)
