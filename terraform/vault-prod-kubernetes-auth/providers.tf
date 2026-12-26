# Vault provider reads VAULT_ADDR and VAULT_TOKEN from the environment.
#
#   export VAULT_ADDR=https://vault.lab.hezebonica.ca
#   export VAULT_TOKEN=<token>
#
# Do not pass kubeconfigs, service-account tokens, or token_reviewer_jwt values
# to this module. Vault validates production ESO login JWTs with the login JWT
# itself and the TokenReview RBAC tracked in homelab-platform.
provider "vault" {}
