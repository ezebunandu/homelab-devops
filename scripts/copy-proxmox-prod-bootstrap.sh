#!/usr/bin/env bash
#
# copy-proxmox-prod-bootstrap.sh — copy the production PVE bootstrap script
# to each freshly installed production Proxmox node.
#
# Runs on the workstation. It does not execute the bootstrap remotely; run
# /root/proxmox-prod-node-bootstrap.sh on each node after reviewing output.
#
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

PVE_NODES="${PVE_NODES:-192.168.227.3 192.168.227.4 192.168.227.5}"
REMOTE_USER="${REMOTE_USER:-root}"
REMOTE_DIR="${REMOTE_DIR:-/root}"
BOOTSTRAP_SCRIPT="${BOOTSTRAP_SCRIPT:-${SCRIPT_DIR}/proxmox-prod-node-bootstrap.sh}"
REMOTE_BOOTSTRAP_SCRIPT="${REMOTE_BOOTSTRAP_SCRIPT:-${REMOTE_DIR}/proxmox-prod-node-bootstrap.sh}"

# Optional: copy a public authorized_keys file alongside the bootstrap script.
LOCAL_AUTHORIZED_KEYS_FILE="${LOCAL_AUTHORIZED_KEYS_FILE:-}"
REMOTE_AUTHORIZED_KEYS_FILE="${REMOTE_AUTHORIZED_KEYS_FILE:-${REMOTE_DIR}/jumpbox_authorized_keys.pub}"

# Optional extra SSH/SCP flags, for example:
#   SSH_OPTS='-i ~/.ssh/pve-bootstrap -o StrictHostKeyChecking=accept-new'
#   SCP_OPTS='-i ~/.ssh/pve-bootstrap -o StrictHostKeyChecking=accept-new'
SSH_OPTS="${SSH_OPTS:-}"
SCP_OPTS="${SCP_OPTS:-}"
DRY_RUN="${DRY_RUN:-no}"

log() { printf '[copy-pve-bootstrap] %s\n' "$*"; }
err() { printf '[copy-pve-bootstrap] ERROR: %s\n' "$*" >&2; }

run() {
  if [[ "${DRY_RUN}" == "yes" ]]; then
    printf 'DRY-RUN:'
    printf ' %q' "$@"
    printf '\n'
  else
    "$@"
  fi
}

require_inputs() {
  if [[ ! -f "${BOOTSTRAP_SCRIPT}" ]]; then
    err "bootstrap script not found: ${BOOTSTRAP_SCRIPT}"
    exit 1
  fi

  if [[ -n "${LOCAL_AUTHORIZED_KEYS_FILE}" && ! -f "${LOCAL_AUTHORIZED_KEYS_FILE}" ]]; then
    err "LOCAL_AUTHORIZED_KEYS_FILE not found: ${LOCAL_AUTHORIZED_KEYS_FILE}"
    exit 1
  fi

  if [[ -z "${PVE_NODES//[[:space:]]/}" ]]; then
    err "PVE_NODES is empty"
    exit 1
  fi
}

main() {
  require_inputs

  local ssh_args=()
  local scp_args=()
  if [[ -n "${SSH_OPTS}" ]]; then
    # shellcheck disable=SC2206 # SSH_OPTS is intentionally shell-split.
    ssh_args=(${SSH_OPTS})
  fi
  if [[ -n "${SCP_OPTS}" ]]; then
    # shellcheck disable=SC2206 # SCP_OPTS is intentionally shell-split.
    scp_args=(${SCP_OPTS})
  fi

  local node remote
  for node in ${PVE_NODES}; do
    remote="${REMOTE_USER}@${node}"
    log "Preparing ${remote}:${REMOTE_DIR}"
    run ssh "${ssh_args[@]}" "${remote}" "install -d -m 0700 '${REMOTE_DIR}'"

    log "Copying $(basename "${BOOTSTRAP_SCRIPT}") to ${remote}:${REMOTE_BOOTSTRAP_SCRIPT}"
    run scp "${scp_args[@]}" "${BOOTSTRAP_SCRIPT}" "${remote}:${REMOTE_BOOTSTRAP_SCRIPT}"
    run ssh "${ssh_args[@]}" "${remote}" "chmod 0755 '${REMOTE_BOOTSTRAP_SCRIPT}'"

    if [[ -n "${LOCAL_AUTHORIZED_KEYS_FILE}" ]]; then
      log "Copying public SSH keys to ${remote}:${REMOTE_AUTHORIZED_KEYS_FILE}"
      run scp "${scp_args[@]}" "${LOCAL_AUTHORIZED_KEYS_FILE}" "${remote}:${REMOTE_AUTHORIZED_KEYS_FILE}"
      run ssh "${ssh_args[@]}" "${remote}" "chmod 0600 '${REMOTE_AUTHORIZED_KEYS_FILE}'"
    fi
  done

  log "Done. Next, SSH to each node and run:"
  log "  SSH_AUTHORIZED_KEYS_FILE=${REMOTE_AUTHORIZED_KEYS_FILE} ${REMOTE_BOOTSTRAP_SCRIPT}"
}

main "$@"
