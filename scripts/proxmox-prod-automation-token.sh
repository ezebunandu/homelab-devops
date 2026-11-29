#!/usr/bin/env bash
#
# proxmox-prod-automation-token.sh — create/sync the cluster-wide Proxmox
# automation role, user, ACL, and API token for Terraform/provisioning.
#
# Runs on the workstation after the production Proxmox cluster is healthy and
# quorate. Uses SSH to execute pveum commands on one cluster node.
#
# The token value is printed only when the token is first created and
# SAVE_TOKEN_TO_VAULT is not enabled. With SAVE_TOKEN_TO_VAULT=yes, the token is
# captured and written to Vault without printing the secret value.
#
set -euo pipefail

PVE_HOST="${PVE_HOST:-192.168.227.3}"
PVE_SSH_USER="${PVE_SSH_USER:-root}"
SSH_OPTS="${SSH_OPTS:-}"
CONFIRM_CREATE_TOKEN="${CONFIRM_CREATE_TOKEN:-no}"

ROLE_NAME="${ROLE_NAME:-Terraform}"
USER_NAME="${USER_NAME:-terraform@pve}"
TOKEN_NAME="${TOKEN_NAME:-main}"
TOKEN_COMMENT="${TOKEN_COMMENT:-Terraform automation}"

SAVE_TOKEN_TO_VAULT="${SAVE_TOKEN_TO_VAULT:-no}"
VAULT_PATH="${VAULT_PATH:-secret/platform/proxmox/prod}"
VAULT_TOKEN_FIELD="${VAULT_TOKEN_FIELD:-PVE_API_TOKEN}"
VAULT_TOKEN_ID_FIELD="${VAULT_TOKEN_ID_FIELD:-PVE_API_TOKEN_ID}"
VAULT_TOKEN_SECRET_FIELD="${VAULT_TOKEN_SECRET_FIELD:-PVE_API_TOKEN_SECRET}"

PVE_PRIVS="${PVE_PRIVS:-Datastore.Allocate Datastore.AllocateSpace Datastore.Audit Datastore.AllocateTemplate Pool.Allocate Pool.Audit Sys.Audit Sys.Console Sys.Modify VM.Allocate VM.Audit VM.Clone VM.Migrate VM.PowerMgmt VM.GuestAgent.Audit VM.Config.CDROM VM.Config.Cloudinit VM.Config.CPU VM.Config.Disk VM.Config.HWType VM.Config.Memory VM.Config.Network VM.Config.Options SDN.Use}"

log() { printf '[pve-prod-token] %s\n' "$*"; }
err() { printf '[pve-prod-token] ERROR: %s\n' "$*" >&2; }

ssh_args() {
  if [[ -n "${SSH_OPTS}" ]]; then
    # shellcheck disable=SC2086 # SSH_OPTS is intentionally shell-split.
    printf '%s\0' ${SSH_OPTS}
  fi
}

remote() {
  local args=()
  while IFS= read -r -d '' arg; do
    args+=("$arg")
  done < <(ssh_args)
  ssh "${args[@]}" "${PVE_SSH_USER}@${PVE_HOST}" "$@"
}

require_confirmation() {
  if [[ "${CONFIRM_CREATE_TOKEN}" != "yes" ]]; then
    cat >&2 <<EOF
This script will mutate Proxmox cluster-wide access configuration via ${PVE_HOST}:

  Role:  ${ROLE_NAME}
  User:  ${USER_NAME}
  Token: ${USER_NAME}!${TOKEN_NAME}
  ACL:   / -> ${ROLE_NAME}

Vault storage:
  SAVE_TOKEN_TO_VAULT=${SAVE_TOKEN_TO_VAULT}
  VAULT_PATH=${VAULT_PATH}

The token secret will be printed only if the token is newly created and Vault
storage is disabled. If Vault storage is enabled, the secret is written to Vault
without printing it.

Re-run with:

  CONFIRM_CREATE_TOKEN=yes $0

EOF
    exit 1
  fi
}

precheck_cluster() {
  log "Checking cluster quorum on ${PVE_HOST}"
  remote bash -s <<'REMOTE'
set -euo pipefail
pvecm status | awk -F: '/^Quorate:/ {gsub(/^[ \t]+|[ \t]+$/, "", $2); if ($2 == "Yes") ok=1} END {exit ok ? 0 : 1}'
REMOTE
}

precheck_vault() {
  [[ "${SAVE_TOKEN_TO_VAULT}" == "yes" ]] || return 0

  if ! command -v vault >/dev/null 2>&1; then
    err "SAVE_TOKEN_TO_VAULT=yes requires the vault CLI on the workstation"
    exit 1
  fi

  log "Checking Vault access for ${VAULT_PATH}"
  vault status >/dev/null
}

store_token_in_vault() {
  local token_json_b64="$1"
  local parsed
  parsed=$(TOKEN_JSON_B64="${token_json_b64}" USER_NAME="${USER_NAME}" TOKEN_NAME="${TOKEN_NAME}" python3 - <<'PY'
import base64
import json
import os
import sys

raw = base64.b64decode(os.environ['TOKEN_JSON_B64']).decode()
data = json.loads(raw)
value = data.get('value') or data.get('token') or data.get('secret')
full_tokenid = data.get('full-tokenid') or data.get('full_tokenid') or f"{os.environ['USER_NAME']}!{os.environ['TOKEN_NAME']}"
if not value:
    sys.stderr.write('Unable to parse token secret from pveum JSON output\n')
    sys.exit(1)
print(full_tokenid)
print(value)
PY
)

  local token_id token_secret token_combined
  token_id=$(sed -n '1p' <<<"${parsed}")
  token_secret=$(sed -n '2p' <<<"${parsed}")
  token_combined="${token_id}=${token_secret}"

  log "Writing Proxmox API token to Vault path ${VAULT_PATH}"
  vault kv put "${VAULT_PATH}" \
    "${VAULT_TOKEN_FIELD}=${token_combined}" \
    "${VAULT_TOKEN_ID_FIELD}=${token_id}" \
    "${VAULT_TOKEN_SECRET_FIELD}=${token_secret}" >/dev/null
  log "Wrote Vault fields: ${VAULT_TOKEN_FIELD}, ${VAULT_TOKEN_ID_FIELD}, ${VAULT_TOKEN_SECRET_FIELD}"
}

create_or_sync_token() {
  log "Creating/syncing role, user, ACL, and token via ${PVE_HOST}"

  local output status token_json_b64 safe_output token_comment_b64 pve_privs_b64
  token_comment_b64=$(printf '%s' "${TOKEN_COMMENT}" | base64 -w0)
  pve_privs_b64=$(printf '%s' "${PVE_PRIVS}" | base64 -w0)

  set +e
  output=$(remote bash -s -- "${ROLE_NAME}" "${USER_NAME}" "${TOKEN_NAME}" "${token_comment_b64}" "${pve_privs_b64}" "${SAVE_TOKEN_TO_VAULT}" 2>&1 <<'REMOTE'
set -euo pipefail

ROLE_NAME="$1"
USER_NAME="$2"
TOKEN_NAME="$3"
TOKEN_COMMENT=$(printf '%s' "$4" | base64 -d)
PRIVS=$(printf '%s' "$5" | base64 -d)
SAVE_TOKEN_TO_VAULT="$6"

log() { printf '[pve-prod-token:remote] %s\n' "$*"; }

role_exists() {
  pveum role list --output-format json \
    | python3 -c 'import json,sys; role=sys.argv[1]; sys.exit(0 if any(r.get("roleid") == role for r in json.load(sys.stdin)) else 1)' "${ROLE_NAME}"
}

user_exists() {
  pveum user list --output-format json \
    | python3 -c 'import json,sys; user=sys.argv[1]; sys.exit(0 if any(u.get("userid") == user for u in json.load(sys.stdin)) else 1)' "${USER_NAME}"
}

token_exists() {
  pveum user token list "${USER_NAME}" --output-format json \
    | python3 -c 'import json,sys; token=sys.argv[1]; sys.exit(0 if any(t.get("tokenid") == token for t in json.load(sys.stdin)) else 1)' "${TOKEN_NAME}"
}

if role_exists; then
  log "Role '${ROLE_NAME}' exists; syncing privileges"
  pveum role modify "${ROLE_NAME}" -privs "${PRIVS}"
else
  log "Creating role '${ROLE_NAME}'"
  pveum role add "${ROLE_NAME}" -privs "${PRIVS}"
fi

if user_exists; then
  log "User '${USER_NAME}' exists"
else
  log "Creating user '${USER_NAME}'"
  pveum user add "${USER_NAME}" --comment "${TOKEN_COMMENT}"
fi

log "Binding role '${ROLE_NAME}' to '${USER_NAME}' at /"
pveum aclmod / -user "${USER_NAME}" -role "${ROLE_NAME}"

if token_exists; then
  log "Token '${USER_NAME}!${TOKEN_NAME}' already exists; value cannot be retrieved"
  log "If the token value is lost, remove it deliberately and rerun:"
  log "  pveum user token remove ${USER_NAME} ${TOKEN_NAME}"
else
  log "Creating API token '${USER_NAME}!${TOKEN_NAME}' with privsep=0"
  if [[ "${SAVE_TOKEN_TO_VAULT}" == "yes" ]]; then
    token_json=$(pveum user token add "${USER_NAME}" "${TOKEN_NAME}" --privsep 0 --comment "${TOKEN_COMMENT}" --output-format json)
    printf '__PVE_TOKEN_JSON_B64__=%s\n' "$(printf '%s' "${token_json}" | base64 -w0)"
  else
    echo '------- TOKEN DETAILS — COPY NOW, SHOWN ONCE -------'
    pveum user token add "${USER_NAME}" "${TOKEN_NAME}" --privsep 0 --comment "${TOKEN_COMMENT}"
    echo '----------------------------------------------------'
  fi
fi
REMOTE
)
  status=$?
  set -e

  if (( status != 0 )); then
    printf '%s\n' "${output}" >&2
    exit "${status}"
  fi

  token_json_b64=$(grep '^__PVE_TOKEN_JSON_B64__=' <<<"${output}" | sed 's/^__PVE_TOKEN_JSON_B64__=//' || true)
  safe_output=$(grep -v '^__PVE_TOKEN_JSON_B64__=' <<<"${output}" || true)
  [[ -z "${safe_output}" ]] || printf '%s\n' "${safe_output}"

  if [[ "${SAVE_TOKEN_TO_VAULT}" == "yes" ]]; then
    if [[ -n "${token_json_b64}" ]]; then
      store_token_in_vault "${token_json_b64}"
    else
      log "No new token secret was returned; Vault was not updated."
      log "If the token already existed and the value is lost, remove it deliberately and rerun."
    fi
  fi
}

main() {
  require_confirmation
  precheck_cluster
  precheck_vault
  create_or_sync_token

  if [[ "${SAVE_TOKEN_TO_VAULT}" == "yes" ]]; then
    log "Done. Token was stored in Vault only if it was newly created."
    log "Vault path: ${VAULT_PATH}"
  else
    log "Done. Store the token securely; do not commit it."
  fi
  log "Terraform token format: ${USER_NAME}!${TOKEN_NAME}=<token-value>"
}

main "$@"
