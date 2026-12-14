# Production observability and detection strategy

Status: design target, not implemented  
Primary repo: `homelab-devops`  
Originating issue: <https://github.com/ezebunandu/homelab-detections/issues/6>

## Purpose

Design the telemetry strategy for the simulated production environment in the homelab. The design treats observability as production infrastructure with security detection as a first-class consumer, not the only driver.

The desired outcome is a cost-aware architecture for what telemetry to collect, where to collect it, how to label and retain it, and how to use it for operations, investigation, and security detections without copying every homelab assumption into simulated production.

## Goals

- Define the production-like telemetry architecture for the simulated production environment.
- Prefer Grafana Cloud as the backend and Grafana Alloy as the default collector where practical.
- Separate simulated production telemetry from DevOps/homelab management telemetry even when both run in the same physical lab.
- Define a host-up, phased rollout that starts with low-risk visibility and avoids getting blocked on exhaustive host security coverage.
- Define label, retention, cardinality, privacy, and cost guardrails before expanding telemetry.
- Produce ordered operational monitoring and security detection backlogs.
- Map production detections to the telemetry sources they require.
- Define validation, safe testing, and rollback/disable expectations for required telemetry and prod-enabled alerts/detections.

## Non-goals

- Implement Terraform, Helm, Jsonnet, Alloy, Grafana, or detection-rule changes in this issue.
- Self-host Loki, Mimir, Tempo, or a full observability stack for simulated production by default.
- Build a full SIEM, data lake, or long-term forensic archive on day one.
- Require distributed tracing on day one.
- Capture broad request/response bodies or sensitive payloads by default.
- Create an enterprise ownership/escalation process for a self-run homelab.
- Assume Falco is the runtime detection standard.
- Port every homelab detection into production.

## Settled decisions

| Decision | Choice | Rationale |
|---|---|---|
| Artifact type | Design package, not implementation | The originating issue is architectural and should produce a decision-ready plan before deployment changes. |
| Design home | `homelab-devops`, under `docs/architecture/` | The design is platform architecture first; detections are one consumer. |
| Environment meaning | Simulated production inside the homelab | It is production-like but not external customer production. |
| Production label | `environment="production"` | Keeps conventions portable and production-like; docs clarify this is simulated production. |
| Primary backend | Grafana Cloud | Preferred operating model; avoids running a full in-cluster observability backend on day one. |
| Preferred collector | Grafana Alloy | Natural collector for Grafana Cloud and a single standard where practical. |
| Architecture priority | Operational observability first, security detection as a first-class consumer | Avoids a SIEM-shaped system before baseline production health is reliable. |
| Rollout model | Host-up, but not host-complete | Starts at the substrate without delaying Kubernetes and ingress visibility for exhaustive audit tuning. |
| Logs | Allowlist-first | Raw logs are high-volume and noisy; collect logs with clear operational, audit, or security value. |
| Metrics | Broad for platform health, cardinality-guarded | Metrics are the readiness backbone, but labels must be controlled. |
| Events | Day-one Kubernetes source | Events are valuable context but should not be the only basis for critical alerting. |
| Audit trails | Selective, governed separately from generic logs | Audit answers who changed what and has different cost/privacy/security tradeoffs. |
| Runtime security | Later-phase exploration | Runtime detection is valuable but noisy; Falco is only a candidate. |
| Tracing | Later/opt-in | Add only for services with concrete SLO/debugging need and sampling controls. |
| Ownership | Lightweight responsibility | Default responsibility is the homelab operator/platform maintainer; no per-dashboard owner ceremony. |

## Environment taxonomy

The lab has at least two logical scopes:

| Scope | Description | Labeling guidance |
|---|---|---|
| DevOps / management / homelab infrastructure | Systems used to build, manage, deploy, observe, and experiment: current DevOps cluster, registry, CI/CD, Vault, GitOps, edge services, and management hosts. | Use `environment="devops"` or `environment="homelab"` depending on source convention. Keep routing and folders separate from simulated prod. |
| Simulated production infrastructure | Production-like cluster and services that should be operated with stricter telemetry, alerting, and detection discipline. | Use `environment="production"`. Document that this means simulated production inside the homelab. |

Production readiness dashboards should still show dependencies from simulated production to DevOps/homelab infrastructure where relevant, such as registry, CI/CD, GitOps, Vault/ExternalSecrets, Grafana Cloud ingestion, DNS, TLS, and ingress.

## Backend and collection architecture

### Default telemetry path

- Collect close to the source.
- Normalize and label before shipping where practical.
- Ship metrics, logs, events, and selected audit/security findings to Grafana Cloud.
- Do not run a full in-cluster Loki/Mimir/Tempo stack on day one unless a future outage-buffering, cost, or compliance need justifies it.

### Backend targets

| Telemetry class | Preferred destination | Notes |
|---|---|---|
| Metrics | Grafana Cloud Metrics / Mimir-compatible remote write | Primary source for readiness, SLO-style health, saturation, and cost/cardinality dashboards. |
| Logs | Grafana Cloud Logs / Loki-compatible ingestion | Allowlist-first. Selected platform, ingress, auth, audit, and workload logs only. |
| Events | Grafana Cloud Logs or event-compatible pipeline | Kubernetes events are day-one context; alert only on selected high-signal patterns. |
| Audit trails | Grafana Cloud Logs or compact derived events | Govern separately from generic logs. Prefer metadata and narrow high-value bodies only when justified. |
| Security findings | Grafana Cloud Logs/Alerting as compact events | Prefer compact findings over relying on raw noisy logs. |
| Traces | Grafana Cloud Traces / Tempo-compatible ingestion | Later/opt-in only. |
| Dashboards and alerts | Grafana Cloud | Use prod-specific folders, alert groups, contact points, and policies. |

### Grafana Cloud destination and credential model

This section defines the target model for issue #31. It is a design target and does not imply the Grafana Cloud, Vault, Kubernetes, or host resources already exist.

#### Current repo reality

The repo already has working Grafana Cloud patterns for DevOps/homelab telemetry:

- `terraform/grafana-cloud/` mints the DevOps Kubernetes ingest token and writes it to Vault for External Secrets delivery.
- `terraform/pve-observability/` still mints the DevOps PVE/host ingest token inline and provisions host Alloy env files directly.
- `terraform/grafana-alerts/` owns Grafana folders, contact points, alert rules, and the stack's singleton notification policy tree.
- `terraform/talos-prod-cluster/` already configures a selective Kubernetes audit policy, but audit shipping, labeling, retention, alerting, and cost review are not complete until collector and Grafana work is implemented.

New simulated-production credentials should follow the newer `terraform/grafana-cloud/` pattern rather than copying the older inline PVE token pattern. Migrating the existing DevOps PVE token into `terraform/grafana-cloud/` is a separate cleanup because it rotates that token and requires host re-provisioning.

#### Production destinations

Use the existing Grafana Cloud stack first. Separate simulated production from DevOps/homelab telemetry with source-specific credentials, stable labels, Grafana folders, alert labels, contact points, and notification-policy matchers. Do not create a second Grafana Cloud stack unless cost, isolation, reliability, or operational noise justifies it later.

| Telemetry class | Production destination | Day-one credential expectation |
|---|---|---|
| Metrics | Grafana Cloud Metrics / Mimir remote write | Source-specific write-only CAP token with `metrics:write`. |
| Logs | Grafana Cloud Logs / Loki push | Source-specific write-only CAP token with `logs:write`. |
| Kubernetes events | Grafana Cloud Logs / Loki, labeled as events | Same token as the production Kubernetes collector. |
| Selective audit trails | Grafana Cloud Logs / Loki as raw selective records, plus optional compact derived findings | Same token as the collector that ships the audit records unless a separate detector emits findings. |
| Security findings | Grafana Cloud Logs / Loki as compact events, evaluated/routed with Grafana Alerting | Separate producer token only when a distinct finding producer exists. |
| Traces | Out of scope for day one | Add only for concrete SLO/debugging need with sampling and cost controls. |
| Dashboards, folders, alert rules, and routing | Grafana Cloud instance API | Stack service-account token with narrow Grafana API permissions, separate from Cloud Access Policy ingest tokens. |

Grafana Cloud Logs is not a dumping ground. Do not enable broad pod-log firehose, broad DNS query logging, broad Kubernetes `RequestResponse` audit capture, or verbose application debug logs without an explicit use case, expiry, cost/cardinality review, sensitivity review, and rollback path.

#### Access policy and token shape

Production ingest credentials should be Grafana Cloud Access Policy (CAP) tokens scoped to the existing stack realm and to the producer's needs:

- Normal production collectors get one source-specific write-only token with `metrics:write` and `logs:write`.
- A producer that only sends one signal type should get only the matching write scope.
- Ingest tokens must not include `metrics:read`, `logs:read`, alerting, folder, dashboard, admin, or stack service-account permissions.
- Do not rely on CAP label-policy selectors as the primary DevOps/production boundary. Use separate producer tokens for revocation/rotation and enforce `environment`, `cluster`, `layer`, `service`, and related labels in collector configuration, queries, dashboards, and routing.
- Durable production credentials should exist only for `Required` sources or approved `Candidate` sources. `Experimental` sources should use short-lived/debug credentials or remain outside production routing.

Suggested target producer boundaries and names:

| Producer | Example policy name | Example Vault path | Notes |
|---|---|---|---|
| Production Kubernetes observability | `prod-k8s-observability-write` | `secret/platform/production/grafana-cloud/k8s` | Used by the prod k8s monitoring/Alloy collectors for metrics, logs, events, and any collector-shipped selective audit logs. |
| Production Proxmox/Linux hosts | `prod-host-observability-write` | `secret/platform/production/grafana-cloud/hosts` | Used by production PVE/Linux Alloy collectors. |
| Production security findings | `prod-security-findings-write` | `secret/platform/production/grafana-cloud/security-findings` | Create only when a distinct findings producer exists. Do not create just because audit logs exist. |

Use the same secret field schema as existing Grafana Cloud ingest consumers where applicable:

| Field | Meaning |
|---|---|
| `metrics_url` | Push-suffixed Grafana Cloud Metrics remote-write URL. |
| `metrics_username` | Metrics instance ID / basic-auth username. |
| `logs_url` | Push-suffixed Grafana Cloud Logs Loki URL. |
| `logs_username` | Logs instance ID / basic-auth username. |
| `logs_host` | Logs URL without `/loki/api/v1/push` for consumers that append their own path. |
| `token` | Source-specific write-only CAP token. |

Do not commit actual endpoint URLs, stack IDs, instance IDs, usernames, tokens, or rendered secret manifests to Git. Terraform state for credential modules contains token material and must be treated as secret even when the repository does not contain the token values.

#### Secret storage and delivery

Use Vault as the durable handoff point for Grafana Cloud ingest credentials:

- Shared stack bootstrap material remains in the existing Grafana Cloud bootstrap secret, such as `secret/grafana-cloud`, and is read by Terraform.
- Production-specific generated credentials are written under `secret/platform/production/grafana-cloud/...` paths.
- Kubernetes delivery path: Vault -> External Secrets Operator -> Kubernetes Secret named `grafana-cloud-credentials` in the prod cluster's `monitoring` namespace -> Helm/Alloy/k8s-monitoring consumers.
- Host delivery path: Terraform/Vault-sourced sensitive data -> root-only `/etc/alloy/grafana-cloud.env` on each production host -> Alloy systemd service.
- Do not place tokens in committed Helm values, `terraform.tfvars`, Kubernetes Secret YAML, scripts, or docs.

Rotate production ingest tokens by replacing the Terraform-managed token resource, for example `terraform apply -replace=grafana_cloud_access_policy_token.<producer>`, then force the relevant ExternalSecret refresh and/or restart the affected collectors. Always review `terraform plan` first and verify Vault write-backs will not replace a valid token with an empty value; Grafana Cloud access-policy token values are create-only and provider refresh behavior can otherwise turn into a delayed ingestion outage.

#### Production labels and routing assumptions

Production collectors should emit stable labels suitable for queries, routing, and cost review:

- Production Kubernetes telemetry: `environment="production"`, `cluster="prod"`.
- Production Proxmox/Linux host telemetry: `environment="production"`, `cluster="pve-prod"`.
- All production telemetry: stable `layer`, `service`, and source-specific labels such as `namespace` or `node` where appropriate.
- Do not use raw IPs, request IDs, trace/span IDs, user IDs, usernames, full URLs, arbitrary path segments, pod UIDs, container IDs, image digests, user agents, unbounded error strings, or sensitive secret paths as metric labels or alert grouping dimensions unless the value is explicitly justified and bounded.

Production routing should be integrated into the existing `terraform/grafana-alerts` notification policy tree because Grafana's notification policy is singleton-shaped. Do not create a competing Terraform root that also tries to own the stack notification policy.

Target logical routing names:

- Folders: `Production / Overview`, `Production / Platform`, `Production / Security`, `Production / Cost & Telemetry`.
- Alert groups: `prod-platform`, `prod-security`, `prod-telemetry`.
- Contact points: `prod-default`, `prod-security`, `prod-deadmansswitch`.

Those production contact points may initially reuse the same underlying Discord or heartbeat URLs as DevOps/homelab alerts, but the Grafana objects, labels, and policy matchers should remain production-specific. Route primarily by labels such as `environment="production"`, `layer`, `service`, `severity`, and detection/source labels, not by folder location alone.

#### Cost, cardinality, and readiness gates

Before a production telemetry source is promoted to `Required`, document and validate:

- The concrete operational, investigation, security, or cost-reporting use case.
- Expected destinations and required labels.
- Labels to drop, relabel, aggregate, or forbid before remote write/log shipping.
- No-data or stale-data visibility for the source.
- Operator response and likely false-positive/noise patterns for alerts or detections that depend on it.
- Usage/cardinality impact after rollout, including Grafana Cloud active-series and log-ingest review.
- Rollback/disable steps and the dashboards, alerts, detections, or investigations that become blind if disabled.

Start with usage/cardinality dashboards and checks for active series, log ingest, remote-write failures, noisy labels, and sudden volume spikes. Hard dollar or GB budget alerts can follow after baseline production ingest is observed.

Prod detections that depend on logs, events, audit trails, or findings are not production-ready unless the relevant source has a no-data/stale-data condition. A quiet audit or findings query can mean either nothing happened or the pipeline is blind; production routing must distinguish those cases.

#### Follow-up implementation slices

Keep implementation small and reversible:

1. Add production Grafana Cloud credentials to `terraform/grafana-cloud/`.
2. Deploy production Kubernetes observability credentials, ExternalSecret, and collectors.
3. Deploy production Proxmox/Linux host Alloy and credentials.
4. Add production folders, contact points, routing, and rule groups in `terraform/grafana-alerts/`.
5. Add production telemetry health and cost/cardinality dashboards.
6. Promote selective audit shipping and prod detections only after baseline telemetry is healthy.

### Collector standard

Grafana Alloy is the preferred collector where practical:

- PVE/Linux hosts: Alloy for node/host metrics, selected journald/auth logs, and any supported Proxmox-related telemetry path.
- Kubernetes/Talos: Alloy and Grafana Kubernetes monitoring components where compatible with Talos and cluster constraints.
- Exceptions: kube-state-metrics, cert-manager metrics, ExternalSecrets metrics, ArgoCD metrics, vendor exporters, future runtime security tools, or other specialized collectors.

## Rollout model

Use a host-up rollout, but keep the first host phase narrow enough that Kubernetes and ingress observability are not blocked by exhaustive audit work.

### Batch 1: low-risk visibility plumbing

- Grafana Cloud destination assumptions and credentials model.
- Alloy baseline for eligible hosts and Kubernetes sources.
- Telemetry pipeline health dashboards and alerts.
- No-data/stale-data health for required sources.
- Proxmox/Linux host metrics and selected basic logs if straightforward.
- Talos/Kubernetes node and control-plane metrics.
- kube-state-metrics.
- Kubernetes events.
- ArgoCD metrics and health.
- Traefik/ingress metrics.
- cert-manager and ExternalSecrets status metrics where available.
- Basic production overview dashboard.

Do not include broad audit body capture, runtime sensor commitment, or full pod-log firehose in this batch.

### Batch 2: selective audit and security-change telemetry

- Selective Kubernetes audit policy for high-value control-plane changes.
- RBAC, Secret, ExternalSecret, SecretStore, ClusterSecretStore, ServiceAccount, CSR, ArgoCD CRD, and exposure-related audit coverage.
- Proxmox/Linux auth and identity-change audit coverage if feasible.
- Proxmox API/tasks/events if feasible.
- Registry, CI/CD, and deploy audit events if they are part of simulated production delivery.
- First prod security detections mapped to these sources.
- Validation fixtures or safe synthetic tests for each detection class.
- Prod-specific detection routing and severity mapping.

Still defer broad request/response bodies, broad runtime detection, DNS threat hunting, long-term forensic archive, and noisy behavior analytics.

### Later-phase exploration

- Runtime security tooling comparison. Falco is a candidate, not a default.
- Distributed tracing for services with real SLO/debugging needs.
- DNS query/security telemetry.
- Longer-term compact audit archive.
- Supply-chain provenance/signing telemetry.
- Vulnerability management ingestion.
- Application-specific SLO instrumentation.
- More advanced behavioral detections.
- Self-hosted observability contingency if Grafana Cloud cost or reliability becomes unsuitable.

## Telemetry source lifecycle

Every telemetry source should have one of these states:

| State | Meaning |
|---|---|
| Rejected | Intentionally not collected. |
| Experimental | Can be tested; not relied on for production alerts/detections. |
| Candidate | Useful and under evaluation for cost, noise, reliability, and value. |
| Required | Part of the production readiness baseline; alerts/detections may depend on it. |
| Deprecated | Being removed or replaced. |

Promotion to `Required` should have:

- A concrete operational, investigation, security, or cost-reporting use case.
- Known collection path and destination.
- Required labels.
- Retention bucket.
- Cost/cardinality review.
- Sensitivity/privacy review where relevant.
- Pipeline health or no-data visibility.
- Rollback/disable procedure.

## Layer-by-layer telemetry inventory

Statuses below describe the target design posture, not current implementation state.

| Layer | Source | Collector | Destination | Consumers | Status | Retention bucket | Cost/cardinality risk | Sensitivity/privacy risk | Candidate alerts/detections |
|---|---|---|---|---|---|---|---|---|---|
| Host | Proxmox/Linux host metrics | Alloy/node exporter or equivalent | Grafana Cloud Metrics | Ops, cost | Required | Standard operational | Medium if labels include device/path details excessively | Low | Host down, CPU/memory/disk saturation, filesystem pressure |
| Host | Proxmox/Linux selected journald/auth logs | Alloy | Grafana Cloud Logs | Ops, investigation, security | Candidate for batch 1; Required once tuned | Short operational | Medium log volume | Medium: auth/user data | SSH failures, service failures, auth anomalies |
| Host | Proxmox/Linux identity/auth change audit | Alloy/audit source where feasible | Grafana Cloud Logs/findings | Security, investigation | Batch 2 candidate | Extended compact for findings; short for raw logs | Medium | Medium | sudoers changes, user/group changes, SSH authorized key/config changes |
| Host | Proxmox API/tasks/events | Exporter/API collector if feasible | Grafana Cloud Logs/Metrics | Ops, security, investigation | Batch 2 candidate | Extended compact | Low/medium | Medium depending on event content | VM/config changes, token/user/ACL changes, failed tasks |
| Talos | Talos node/system health | Talos-compatible metrics/log path, Alloy where possible | Grafana Cloud Metrics/Logs | Ops | Required | Standard operational metrics; short logs | Low/medium | Low/medium | Node unavailable, boot/system failures, resource saturation |
| Kubernetes | Control-plane metrics | Alloy / k8s monitoring integrations | Grafana Cloud Metrics | Ops | Required | Standard operational | Medium: endpoint/resource labels | Low | API server availability/latency/errors, scheduler/controller health |
| Kubernetes | Kubernetes node/workload metrics | Alloy, kubelet/cAdvisor where appropriate | Grafana Cloud Metrics | Ops, cost | Required | Standard operational | High if pod/container labels are uncontrolled | Low | Node pressure, pod restarts, unschedulable pods, resource saturation |
| Kubernetes | kube-state-metrics | kube-state-metrics + Alloy scrape | Grafana Cloud Metrics | Ops, security context | Required | Standard operational | High if all labels/annotations are exported | Low/medium | Deployment unavailable, job failures, PVC issues, secret/cert object status |
| Kubernetes | Kubernetes events | Alloy/event collector | Grafana Cloud Logs/events | Ops, investigation | Required | Short or standard operational | Medium/bursty | Low/medium | CrashLoopBackOff, FailedScheduling, image pull failures, cert/secret failures |
| Kubernetes | Kubernetes audit logs | Kubernetes audit policy + log shipper | Grafana Cloud Logs/findings | Security, investigation | Batch 2 candidate | Extended compact for derived events; raw selective | High if broad; especially with bodies | High | RBAC mutation, Secret/ExternalSecret mutation, ServiceAccount mutation, CSR approval, exposure changes |
| Workload | Selected pod/container logs | Alloy | Grafana Cloud Logs | Ops, investigation | Candidate, allowlist-first | Short operational | High if firehose | Medium/high depending on app | App errors for critical services, crash context |
| Workload | Application metrics | App exporters/OpenTelemetry metrics via Alloy | Grafana Cloud Metrics | Ops, SLOs | Candidate | Standard operational | High if unreviewed labels | Low/medium | Service availability, error rate, latency, saturation |
| Workload | Distributed traces | App instrumentation | Grafana Cloud Traces | Ops/debugging | Experimental/later | Short operational or sampled | High | Medium/high | Debug latency paths for services with SLO need |
| GitOps | ArgoCD metrics/health | Alloy scrape / ArgoCD metrics | Grafana Cloud Metrics | Ops | Required | Standard operational | Low/medium | Low | App out of sync, degraded app, reconciliation failures |
| GitOps | ArgoCD Application/AppProject audit changes | Kubernetes audit / ArgoCD source | Grafana Cloud Logs/findings | Security, investigation | Batch 2 candidate | Extended compact | Low/medium | Medium | AppProject mutation, sync policy/repo changes |
| Secrets/certs | ExternalSecrets status | Metrics/events via Alloy | Grafana Cloud Metrics/Logs | Ops | Required where used | Standard operational | Low | Medium if paths exposed | Sync failures, stale generated secrets, SecretStore health |
| Secrets/certs | cert-manager certificate status | Metrics/events via Alloy | Grafana Cloud Metrics/Logs | Ops | Required where used | Standard operational | Low | Low | Certificate expiry, renewal failures, issuance failures |
| Secrets/certs | Vault/secret backend availability/audit | Metrics/API/audit integration where used | Grafana Cloud Metrics/Logs/findings | Ops, security | Candidate | Standard operational metrics; extended compact audit | Medium | High | Vault unavailable, auth/policy changes, secret backend errors |
| Edge | Traefik/ingress metrics | Alloy scrape | Grafana Cloud Metrics | Ops | Required | Standard operational | Medium if path/host labels explode | Low/medium | Availability, 5xx rate, latency, backend down |
| Edge | Traefik/access logs | Alloy | Grafana Cloud Logs | Ops, investigation, security | Candidate, controlled | Short operational | High | Medium/high: IPs, user agents, paths | Error investigation, suspicious exposure/activity |
| Edge | DNS health/logs | DNS integration if practical | Grafana Cloud Metrics/Logs | Ops, security | Later-phase candidate | Short or extended compact depending on source | High for query logs | Medium/high | DNS health, later threat hunting |
| Supply chain | CI/CD build/deploy events | CI integration/API/exporter | Grafana Cloud Logs/findings | Ops, security, investigation | Candidate when prod depends on it | Extended compact | Low/medium | Medium | Failed deploys, unexpected deploys, artifact promotion |
| Supply chain | Registry events and vulnerability scans | Registry/scanner integration | Grafana Cloud Logs/findings | Security, ops | Candidate/later | Extended compact | Medium | Medium | Critical vulnerabilities, unsigned/untrusted images, push/pull anomalies |
| Security runtime | Runtime findings | Runtime tool TBD | Grafana Cloud Logs/findings/Alerting | Security, investigation | Later-phase exploration | Extended compact | Medium/high depending on tool | Medium | Unexpected shell, sensitive file reads, escape indicators, miner indicators |

## Labeling and cardinality convention

### Required or preferred labels

Use the smallest consistent set needed for routing, dashboards, detections, and cost analysis.

| Label | Requirement | Example | Notes |
|---|---|---|---|
| `environment` | Required | `production` | For simulated production, use `production`; use separate labels for DevOps/homelab sources. |
| `cluster` | Required where applicable | `prod`, `pve-prod` | Use `prod` for the production Kubernetes cluster and `pve-prod` for production Proxmox/Linux substrate telemetry unless implementation discovers a stronger source-of-truth name. |
| `layer` | Required | `host`, `talos`, `kubernetes`, `workload`, `gitops`, `edge`, `security` | Enables shared dashboards and routing. |
| `service` | Required | `kubernetes-events`, `argocd`, `traefik` | Source or service name. |
| `namespace` | Required for Kubernetes namespaced data | `argocd` | Avoid if not applicable. |
| `node` | Required for node-scoped data | `<node-name>` | Useful for substrate drilldown. |
| `severity` | Required for alerts/findings | `critical`, `warning`, `info` | Keep values small and stable. |
| `telemetry_status` | Useful for inventories/dashboards | `required`, `candidate` | Optional implementation aid. |

Do not require an `owner` label by default. Use explicit responsibility labels only when they are genuinely useful, such as separating prod vs DevOps routing, operational alerts vs security detections, or future application-specific telemetry.

### Forbidden or risky high-cardinality labels

Do not use these as metric labels or alert grouping dimensions unless explicitly justified and bounded:

- Request IDs, trace IDs, span IDs.
- User IDs, emails, usernames, session IDs.
- Raw IPs as labels.
- Full URLs or arbitrary path segments.
- Pod UID, container ID, image digest as long-lived alert dimensions.
- Unbounded error strings or exception messages.
- Secret names/paths where they reveal sensitive structure.
- User agents and headers as labels.

### Implementation guidance

Future Alloy/Grafana implementation should include:

- Relabel/drop rules for noisy labels before remote write or log shipping.
- Scrape/exporter review before enabling new metric sources.
- Aggregation in dashboards and alerts to stable dimensions such as service, namespace, node, and cluster.
- Grafana Cloud usage/cardinality dashboards to spot active-series spikes.
- Label existence checks before enabling alert or detection queries.

## Retention, cost, and privacy guardrails

### Retention buckets

Use simple buckets first; exact durations can follow Grafana Cloud plan limits and observed ingest volume.

| Bucket | Intended use | Examples |
|---|---|---|
| Ephemeral/debug | Temporary troubleshooting; remove after investigation or short expiry | Debug logs, verbose component logs, temporary traces |
| Short operational | Recent incident debugging for raw logs and bursty events | Platform logs, selected workload logs, access logs, Kubernetes events |
| Standard operational | Health trends, readiness dashboards, SLO-style signals | Metrics for hosts, Kubernetes, ArgoCD, ingress, certs, collectors |
| Extended compact | Low-volume high-value records | Security findings, alert history, audit summaries, deploy events |
| Exceptional archive | Explicitly justified long retention | Narrow audit archive if future need emerges |

### Cost controls

- Prefer metrics/events for baseline health; use logs as targeted evidence.
- Use allowlist-first log collection.
- Guard metric cardinality before adding exporters or application metrics.
- Use Alloy relabel/drop rules for noisy logs and labels.
- Track Grafana Cloud usage, ingest, and active series.
- Dashboard sudden log ingest, active-series, noisy-label, and remote-write spikes first; add hard budget alerts after baseline production ingest is observed.
- Require an expiry for debug/verbose logging.
- Require explicit review before broad audit bodies, request/response payloads, DNS query logs, long-term archives, or runtime sensors.
- Review telemetry-impacting PRs before deployment.

### Privacy and sensitive data controls

Reject by default:

- Request/response body capture.
- Secret values or rendered secret contents.
- Tokens, Authorization headers, cookies, and provider credentials.
- Sensitive Vault paths unless necessary.
- Verbose logs that expose secret material.
- Broad Kubernetes `RequestResponse` audit capture.

Allow narrow exceptions only with a documented use case, retention bucket, sensitivity review, and rollback path.

## Alerting and routing

### Folder/routing separation

Production alerts and detections should use prod-specific Grafana folders, contact points, and notification policies even if rule source content is shared with homelab.

Example naming conventions, not proof that these resources already exist:

- Folders: `Production / Overview`, `Production / Platform`, `Production / Security`, `Production / Cost & Telemetry`, `DevOps / Platform`, `Experimental`.
- Alert groups: `prod-platform`, `prod-security`, `prod-telemetry`, `devops-platform`, `experimental`.
- Contact points: `prod-default`, `prod-security`, `prod-deadmansswitch`; these may initially reuse the same underlying Discord or heartbeat URLs as DevOps/homelab contact points.
- Dashboards: use workflow-oriented names rather than one dashboard per source.

### Severity model

| Severity | Meaning |
|---|---|
| `critical` | Simulated prod is down; immediate data/security risk; or required telemetry is blind in a way that invalidates major alerts/detections. |
| `warning` | Degraded service, approaching resource/cost limits, sync drift, expiring certs, or actionable but non-immediate security signal. |
| `info` | Useful operational, audit, or security event for investigation; no immediate action expected. |

### Actionability gate

A signal should only become a prod alert/detection if it answers:

- What does this mean?
- Why does it matter?
- What should be checked first?
- What is the likely false-positive or noise pattern?
- How can it be muted, tuned, or rolled back?
- Which telemetry source makes it reliable?
- What no-data/stale-data condition makes it blind?

Non-actionable signals can remain dashboards, logs, events, or info-level findings.

## Telemetry pipeline health

The telemetry pipeline is itself a production dependency. Required telemetry should fail visibly.

Monitor at least:

- Alloy collector up/down.
- Scrape failures and target down states.
- Remote-write failures to Grafana Cloud.
- Log shipping errors, backpressure, and drop/sampling counters where available.
- Grafana Cloud ingest/cardinality/cost signals where available.
- No-data or stale-data conditions for required sources.

A required source without a no-data/stale-data health signal should not be treated as fully production-ready.

## Operational monitoring backlog

Order by production readiness impact:

1. Telemetry pipeline health: collectors, remote write, log shipping, no-data conditions, usage/cardinality.
2. Proxmox/Talos host/node availability and resource saturation.
3. Kubernetes control-plane and node health.
4. Workload crash/restart/scheduling/resource saturation.
5. ArgoCD sync, drift, and application health.
6. Ingress/Traefik availability, error rate, latency, backend health, and TLS/certificate expiry.
7. ExternalSecrets, Vault/secret-store, and cert-manager freshness/status failures.
8. Storage/PVC health if stateful workloads are in scope.
9. Cost/cardinality/ingestion budget dashboards and alerts.
10. Operator workflow dashboards: overview, pipeline health, substrate, workloads/GitOps, ingress/TLS/DNS, secrets/certs, security posture, cost/cardinality.

## Security detection backlog

Initial production detections should be high-signal, low-noise, mapped to telemetry that exists, and routed separately from homelab experiments.

| Priority | Detection area | Example detections | Required telemetry | Notes |
|---|---|---|---|---|
| 1 | Proxmox/Linux identity and auth changes | sudoers changes, SSH authorized keys/config changes, local user/group changes | Host auth logs and/or selective audit events | Start with compact high-value events, not full process auditing. |
| 2 | Kubernetes RBAC and secret-adjacent mutations | ClusterRoleBinding changes, privileged ServiceAccount changes, Secret/ExternalSecret/SecretStore mutations | Selective Kubernetes audit logs/events | Avoid broad `RequestResponse` capture by default. |
| 3 | GitOps control-plane mutations | ArgoCD Application/AppProject changes, sync policy changes, repo credential changes if observable | Kubernetes audit and/or ArgoCD audit source | Important because GitOps controls production state. |
| 4 | Ingress/exposure changes | New public ingress, LoadBalancer/NodePort exposure, TLS misconfiguration, unexpected route changes | Kubernetes audit, ingress inventory, cert/ingress metrics | Request bodies only if narrowly justified. |
| 5 | Runtime high-severity findings | Unexpected shell, sensitive file/token reads, escape indicators, miner indicators | Runtime tool TBD | Later phase; compare tools before choosing Falco or alternatives. |
| 6 | Supply-chain/security hygiene | Critical image vulnerabilities, unsigned/untrusted images, failed policy/admission checks | Registry/scanner/CI/admission telemetry | Phase according to actual production delivery path. |

### Detection promotion criteria

A detection should not be prod-enabled unless:

- Its required telemetry source is `Required` or explicitly promoted for this detection.
- The query parses and runs in the intended Grafana Cloud backend.
- Referenced labels exist in production telemetry.
- Severity and routing are defined.
- Expected no-data behavior is defined.
- A safe test or historical sample validates the detection, or the lack of testability is documented.
- Rollback/disable steps are known.

## Kubernetes audit policy posture

Use a selective Kubernetes audit policy.

Prefer metadata and high-value events for:

- Authentication and authorization decisions.
- RBAC resources.
- Secrets, ServiceAccounts, and token-related resources.
- ExternalSecrets, SecretStores, and ClusterSecretStores.
- ArgoCD Application/AppProject resources.
- CSR creation and approval.
- Admission decisions and policy violations where available.
- Exposure-related resources such as Ingress, Service `LoadBalancer`/`NodePort`, Gateway API resources if used.
- Risky workload creation indicators such as privileged, hostPath, hostNetwork, or hostPID only where object detail is justified.

Avoid broad `RequestResponse` capture by default. Treat audit policy changes as production-governed changes because they affect cost, privacy, and detection coverage.

## Runtime security posture

Runtime security is a target-architecture concern but not a day-one gate.

When explored:

- Compare tools instead of assuming Falco.
- Start with curated high-severity rules/findings.
- Route compact findings, not raw noisy process firehose.
- Tune noise before promoting to production paging.
- Require rollback/disable and no-data visibility.

## Supply-chain telemetry posture

Include supply-chain telemetry in the target architecture but phase it according to the actual production delivery path.

Candidate sources:

- CI build and deploy events.
- Registry push/pull/promotion events.
- Vulnerability scan results.
- Image provenance/signing/policy results if used.
- Workload labels linking deployed versions to build/image artifacts.

Do not enable detections that assume scan/provenance telemetry until those sources are promoted.

## Dashboard strategy

Organize dashboards around operator workflows:

- Production overview/readiness: is simulated prod healthy, and can telemetry be trusted?
- Telemetry pipeline health: collectors, remote write, log shipping, no-data conditions.
- Host/Talos/Kubernetes substrate: hosts, nodes, resource saturation, control plane, events.
- Workloads and GitOps: workload health, restarts, ArgoCD sync/drift.
- Ingress/TLS/DNS: availability, errors, latency, certificate expiry, route/exposure inventory.
- Secrets/certificates: ExternalSecrets, Vault/secret-store, cert-manager freshness and failures.
- Security posture/detections: high-signal findings, audit changes, later runtime findings.
- Cost/cardinality: ingest, active series, noisy sources, retention posture.

Source-specific dashboards can exist for drilldown, but should not be the primary navigation model.

## Validation and safe testing

Prefer safe synthetic or passive tests:

- Create harmless Kubernetes audit events in a test namespace.
- Apply and revert benign RBAC fixtures.
- Use sample log lines in a test pipeline.
- Replay sanitized fixture telemetry.
- Validate queries against known historical events.

Avoid unless explicitly approved:

- Real privileged containers.
- Actual secret exfiltration behavior.
- Destructive host changes.
- Suspicious persistence mechanisms on Proxmox.
- Malware/miner-like behavior.

## Rollback and disable process

Every nontrivial telemetry source and prod-enabled detection should have a documented way to turn it down safely.

A rollback/disable note should capture:

- How to disable or narrow the source, collector, rule, or alert.
- Whether disabling affects operations, security detection, investigation, or cost reporting.
- Which dashboards/alerts/detections become blind.
- Whether retained data needs cleanup due to privacy or cost concerns.
- How to re-enable after tuning.

## Cross-repo follow-ups

### `homelab-devops`

Potential future implementation issues:

- Implement production Grafana Cloud destination and credential model.
- Deploy Alloy baseline for simulated production host/Kubernetes sources.
- Add telemetry pipeline health dashboards and no-data alerts.
- Add layer-by-layer required telemetry sources from batch 1.
- Add selective audit sources from batch 2 after baseline health is proven.
- Add cost/cardinality dashboards and review checks.

### `homelab-detections`

Potential future implementation issues:

- Split shared detection content from production deployment/routing configuration.
- Define prod enablement list and severity mapping.
- Implement first high-signal prod detections only after required telemetry exists.
- Add query validation/safe test fixtures for prod-enabled detections.
- Document detection-to-telemetry mappings and blind/no-data conditions.

## Acceptance criteria for the originating issue

The design package is complete when it includes:

- Goals and non-goals.
- Settled architectural decisions.
- Environment taxonomy, including simulated prod as `environment="production"`.
- Grafana Cloud backend and Alloy collection strategy.
- Host-up phased rollout model.
- Layer-by-layer telemetry inventory.
- Labeling and cardinality convention.
- Retention, cost, and privacy guardrails.
- Operational monitoring backlog.
- Security detection backlog mapped to telemetry sources.
- Alert routing, severity, and actionability guidance.
- Validation and safe-testing approach.
- Rollback/disable process.
- First, second, and later rollout plan.
- Cross-repo follow-up recommendations for `homelab-devops` and `homelab-detections`.
