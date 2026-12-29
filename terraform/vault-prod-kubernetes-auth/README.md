# terraform/vault-prod-kubernetes-auth

Durable Vault-side configuration for the production cluster's External Secrets
Operator (ESO) Kubernetes auth path.

This module codifies the manual unblock from
[`homelab-platform` issue #56](https://github.com/ezebunandu/homelab-platform/issues/56):

- Vault auth mount: `auth/kubernetes-prod` (`type = kubernetes`)
- Vault Kubernetes auth config with `disable_local_ca_jwt=true`, Vault-side issuer validation disabled, and no long-lived `token_reviewer_jwt`
- read-only policy `prod-k8s-grafana-cloud-read`
- read-only policy `prod-k8s-harbor-pull-read`
- role `prod-external-secrets` bound only to
  `system:serviceaccount:external-secrets:external-secrets`

The only secret data this role can read is:

- KV v2 data path `secret/data/platform/production/grafana-cloud/k8s`, which is written by `terraform/grafana-cloud` and consumed by the production cluster's `ExternalSecret/monitoring/grafana-cloud-credentials`.
- KV v2 data path `secret/data/platform/harbor/robots/homelab-ci`, which contains the Harbor robot username/password/registry fields rendered into the production smoke workload's image pull Secret.

## Security model

Do not commit kubeconfigs, service-account tokens, Vault tokens, rendered
Kubernetes Secrets, or Terraform state. This module deliberately omits
`token_reviewer_jwt`; Vault uses each short-lived ESO login JWT for TokenReview.
The production GitOps repo grants that ESO service account `system:auth-delegator`.

The Kubernetes CA certificate is not a credential, but pass it at runtime rather
than committing generated files:

```bash
export TF_VAR_production_kubernetes_ca_cert_pem="$({
  kubectl config view --raw --minify \
    -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' \
    | base64 -d
})"
```

## First reconciliation of the existing manual resources

The resources already exist in live Vault from the production monitoring unblock.
Import them before the first plan/apply so Terraform adopts the manual state
instead of trying to create duplicate objects.

```bash
cd terraform/vault-prod-kubernetes-auth

export VAULT_ADDR=https://vault.lab.hezebonica.ca
export VAULT_TOKEN=<operator token>
export TF_VAR_production_kubernetes_ca_cert_pem="$(kubectl config view --raw --minify \
  -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d)"

terraform init

terraform import vault_auth_backend.kubernetes_prod kubernetes-prod
terraform import vault_kubernetes_auth_backend_config.kubernetes_prod auth/kubernetes-prod/config
terraform import vault_policy.prod_k8s_grafana_cloud_read prod-k8s-grafana-cloud-read
terraform import vault_kubernetes_auth_backend_role.prod_external_secrets auth/kubernetes-prod/role/prod-external-secrets

# After this module has created the Harbor policy once, import it in fresh checkouts:
terraform import vault_policy.prod_k8s_harbor_pull_read prod-k8s-harbor-pull-read

terraform plan
```

Review the plan before any apply. Expected safe reconciliation is either no
changes, small metadata/default normalization, or adding the narrow
`prod-k8s-harbor-pull-read` policy to `prod-external-secrets`. Do **not** apply
a plan that would broaden either policy path, add a `token_reviewer_jwt`,
replace the auth mount, or remove the existing role.

If live Vault reports a different `kubernetes_host` than the default
`https://192.168.227.20:6443`, set `TF_VAR_production_kubernetes_host` to the
live value before planning. Keep this TokenReview endpoint distinct from the
service-account token audience documented below.

## Validation after apply

From a shell pointed at the production cluster and authenticated to Vault:

```bash
ESO_JWT="$(kubectl -n external-secrets create token external-secrets \
  --audience=vault \
  --audience=https://192.168.227.30:6443 \
  --duration=10m)"

vault write auth/kubernetes-prod/login \
  role=prod-external-secrets \
  jwt="${ESO_JWT}" >/dev/null

unset ESO_JWT
```

The second audience, `https://192.168.227.30:6443`, is the production cluster's
configured service-account token audience. The Vault role verifies only the
`vault` audience.

Then verify the production GitOps resources and the rendered secret without
printing secret values:

```bash
kubectl -n argocd get application prod-k8s-monitoring-secrets prod-k8s-monitoring prod-smoke
kubectl get clustersecretstore.external-secrets.io vault
kubectl -n monitoring get externalsecret.external-secrets.io grafana-cloud-credentials
kubectl -n monitoring get secret grafana-cloud-credentials
kubectl -n prod-smoke get externalsecret.external-secrets.io harbor-homelab-pull
kubectl -n prod-smoke get secret harbor-homelab-pull

kubectl -n monitoring get secret grafana-cloud-credentials -o json \
  | jq -r '.data
      | to_entries
      | map(select(.key as $k | ["metrics-url", "metrics-username", "logs-url", "logs-username", "token"] | index($k)))
      | sort_by(.key)
      | .[]
      | "\(.key)\t\(.value | @base64d | length) bytes"'
```

Each expected key must be present and have a byte count greater than zero.
