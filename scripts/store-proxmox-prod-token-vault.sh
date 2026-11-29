#!/usr/bin/env bash
#
# store-proxmox-prod-token-vault.sh — store the already-created production
# Proxmox Terraform automation API token in Vault.
#
# This is for the case where scripts/proxmox-prod-automation-token.sh already
# created/printed the token, but SAVE_TOKEN_TO_VAULT=yes was not used at token
# creation time.
#
# The script prompts for either:
#   - the token secret only, or
#   - the full Terraform token string: terraform@pve!main=<secret>
#
# It writes these Vault fields by default:
#   secret/platform/proxmox/prod:
#     PVE_API_TOKEN_ID
#     PVE_API_TOKEN_SECRET
#     PVE_API_TOKEN
#
set -euo pipefail

USER_NAME="${USER_NAME:-terraform@pve}"
TOKEN_NAME="${TOKEN_NAME:-main}"
TOKEN_ID="${TOKEN_ID:-${USER_NAME}!${TOKEN_NAME}}"

VAULT_PATH="${VAULT_PATH:-secret/platform/proxmox/prod}"
VAULT_TOKEN_FIELD="${VAULT_TOKEN_FIELD:-PVE_API_TOKEN}"
VAULT_TOKEN_ID_FIELD="${VAULT_TOKEN_ID_FIELD:-PVE_API_TOKEN_ID}"
VAULT_TOKEN_SECRET_FIELD="${VAULT_TOKEN_SECRET_FIELD:-PVE_API_TOKEN_SECRET}"
ALLOW_TOKEN_ID_MISMATCH="${ALLOW_TOKEN_ID_MISMATCH:-no}"

log() { printf '[store-pve-token-vault] %s\n' "$*"; }
err() { printf '[store-pve-token-vault] ERROR: %s\n' "$*" >&2; }

usage() {
  cat <<EOF
Usage: $0

Prompts securely for the Proxmox API token secret, then stores the Terraform
Proxmox token fields in Vault.

Defaults:
  TOKEN_ID=${TOKEN_ID}
  VAULT_PATH=${VAULT_PATH}
  Fields: ${VAULT_TOKEN_FIELD}, ${VAULT_TOKEN_ID_FIELD}, ${VAULT_TOKEN_SECRET_FIELD}

Environment overrides:
  USER_NAME                  default: terraform@pve
  TOKEN_NAME                 default: main
  TOKEN_ID                   default: \$USER_NAME!\$TOKEN_NAME
  VAULT_PATH                 default: secret/platform/proxmox/prod
  VAULT_TOKEN_FIELD          default: PVE_API_TOKEN
  VAULT_TOKEN_ID_FIELD       default: PVE_API_TOKEN_ID
  VAULT_TOKEN_SECRET_FIELD   default: PVE_API_TOKEN_SECRET
  ALLOW_TOKEN_ID_MISMATCH    default: no

Input accepted at the prompt:
  <token-secret>
  ${TOKEN_ID}=<token-secret>

No token value is printed by this script.
EOF
}

require_tools() {
  if ! command -v vault >/dev/null 2>&1; then
    err "vault CLI not found in PATH"
    exit 1
  fi
}

precheck_vault() {
  log "Checking Vault access"
  vault status >/dev/null
  if ! vault token lookup >/dev/null 2>&1; then
    err "Vault token lookup failed. Authenticate first with vault login."
    exit 1
  fi
}

read_token_input() {
  local input parsed_id parsed_secret

  printf 'Paste Proxmox token secret or full token (%s=<secret>): ' "${TOKEN_ID}" >&2
  IFS= read -rs input
  printf '\n' >&2

  if [[ -z "${input}" ]]; then
    err "empty token input"
    exit 1
  fi

  # Accept the full Terraform provider token format: user@realm!token=secret.
  if [[ "${input}" == *'='* ]]; then
    parsed_id="${input%%=*}"
    parsed_secret="${input#*=}"

    if [[ -z "${parsed_id}" || -z "${parsed_secret}" ]]; then
      err "full token input must look like '${TOKEN_ID}=<secret>'"
      exit 1
    fi

    if [[ "${parsed_id}" != "${TOKEN_ID}" ]]; then
      if [[ "${ALLOW_TOKEN_ID_MISMATCH}" == "yes" ]]; then
        log "Using token ID from input: ${parsed_id}"
        TOKEN_ID="${parsed_id}"
      else
        err "input token ID '${parsed_id}' does not match expected '${TOKEN_ID}'"
        err "Set TOKEN_ID='${parsed_id}' or ALLOW_TOKEN_ID_MISMATCH=yes if this is intentional."
        exit 1
      fi
    fi

    TOKEN_SECRET="${parsed_secret}"
  else
    TOKEN_SECRET="${input}"
  fi

  if [[ "${TOKEN_SECRET}" == *$'\n'* || "${TOKEN_SECRET}" == *$'\r'* ]]; then
    err "token secret contains a newline; refusing to store malformed value"
    exit 1
  fi
}

write_vault() {
  local combined
  combined="${TOKEN_ID}=${TOKEN_SECRET}"

  log "Writing Proxmox token fields to Vault path ${VAULT_PATH}"

  if vault kv get "${VAULT_PATH}" >/dev/null 2>&1; then
    vault kv patch "${VAULT_PATH}" \
      "${VAULT_TOKEN_FIELD}=${combined}" \
      "${VAULT_TOKEN_ID_FIELD}=${TOKEN_ID}" \
      "${VAULT_TOKEN_SECRET_FIELD}=${TOKEN_SECRET}" >/dev/null
  else
    vault kv put "${VAULT_PATH}" \
      "${VAULT_TOKEN_FIELD}=${combined}" \
      "${VAULT_TOKEN_ID_FIELD}=${TOKEN_ID}" \
      "${VAULT_TOKEN_SECRET_FIELD}=${TOKEN_SECRET}" >/dev/null
  fi

  unset TOKEN_SECRET combined
}

verify_vault_fields() {
  local field

  log "Verifying required fields exist without printing secret values"
  for field in "${VAULT_TOKEN_FIELD}" "${VAULT_TOKEN_ID_FIELD}" "${VAULT_TOKEN_SECRET_FIELD}"; do
    if ! vault kv get -field="${field}" "${VAULT_PATH}" >/dev/null; then
      err "missing Vault field after write: ${field}"
      exit 1
    fi
  done
  log "Vault fields present: ${VAULT_TOKEN_FIELD}, ${VAULT_TOKEN_ID_FIELD}, ${VAULT_TOKEN_SECRET_FIELD}"
}

main() {
  if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    usage
    exit 0
  fi
  if (( $# > 0 )); then
    err "this script does not accept positional token arguments to avoid leaking secrets via process lists/history"
    usage >&2
    exit 1
  fi

  require_tools
  precheck_vault
  read_token_input
  write_vault
  verify_vault_fields

  log "Done. Terraform token field stored at ${VAULT_PATH}:${VAULT_TOKEN_FIELD}"
}

main "$@"
