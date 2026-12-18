# Vault provider reads VAULT_ADDR and VAULT_TOKEN from the environment.
# The module reads the production host ingest credential written by
# terraform/grafana-cloud at secret/platform/production/grafana-cloud/hosts.
provider "vault" {}
