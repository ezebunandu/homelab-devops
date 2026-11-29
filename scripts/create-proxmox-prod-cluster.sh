#!/usr/bin/env bash
#
# create-proxmox-prod-cluster.sh — create the production Proxmox cluster and
# join the remaining nodes, one at a time.
#
# Runs on the workstation. Uses SSH to execute pvecm commands on the PVE nodes.
# This is intentionally guarded because it mutates live Proxmox cluster state.
#
set -euo pipefail

CLUSTER_NAME="${CLUSTER_NAME:-pve-prod}"
PRIMARY_NODE_IP="${PRIMARY_NODE_IP:-192.168.227.3}"
PRIMARY_NODE_NAME="${PRIMARY_NODE_NAME:-pve-prod-1}"

JOIN_NODE_IPS="${JOIN_NODE_IPS:-192.168.227.4 192.168.227.5}"
JOIN_NODE_NAMES="${JOIN_NODE_NAMES:-pve-prod-2 pve-prod-3}"

REMOTE_USER="${REMOTE_USER:-root}"
SSH_OPTS="${SSH_OPTS:-}"
CONFIRM_CREATE_CLUSTER="${CONFIRM_CREATE_CLUSTER:-no}"

log() { printf '[pve-prod-cluster] %s\n' "$*"; }
err() { printf '[pve-prod-cluster] ERROR: %s\n' "$*" >&2; }

ssh_args() {
  if [[ -n "${SSH_OPTS}" ]]; then
    # shellcheck disable=SC2086 # SSH_OPTS is intentionally shell-split.
    printf '%s\0' ${SSH_OPTS}
  fi
}

remote() {
  local host="$1"
  shift
  local args=()
  while IFS= read -r -d '' arg; do
    args+=("$arg")
  done < <(ssh_args)
  ssh "${args[@]}" "${REMOTE_USER}@${host}" "$@"
}

remote_tty() {
  local host="$1"
  shift
  local args=()
  while IFS= read -r -d '' arg; do
    args+=("$arg")
  done < <(ssh_args)
  ssh -tt "${args[@]}" "${REMOTE_USER}@${host}" "$@"
}

require_confirmation() {
  if [[ "${CONFIRM_CREATE_CLUSTER}" != "yes" ]]; then
    cat >&2 <<EOF
This script will mutate live Proxmox cluster state:

  1. Create cluster '${CLUSTER_NAME}' on ${PRIMARY_NODE_NAME} (${PRIMARY_NODE_IP}) if needed.
  2. Join nodes to that cluster one at a time:
     ${JOIN_NODE_IPS}

Re-run with:

  CONFIRM_CREATE_CLUSTER=yes $0

EOF
    exit 1
  fi
}

precheck_node() {
  local ip="$1" expected_name="$2"
  log "Prechecking ${expected_name} (${ip})"

  remote "${ip}" bash -s -- "${expected_name}" <<'REMOTE'
set -euo pipefail
expected_name="$1"
actual_name=$(hostname -s)
if [[ "${actual_name}" != "${expected_name}" ]]; then
  echo "hostname mismatch: expected ${expected_name}, got ${actual_name}" >&2
  exit 1
fi

pveversion >/dev/null
systemctl is-active chrony >/dev/null
getent hosts pve-prod-1 >/dev/null
getent hosts pve-prod-2 >/dev/null
getent hosts pve-prod-3 >/dev/null
getent hosts pve-prod-1.lab.hezebonica.ca >/dev/null
getent hosts pve-prod-2.lab.hezebonica.ca >/dev/null
getent hosts pve-prod-3.lab.hezebonica.ca >/dev/null
pvesm status >/dev/null
REMOTE
}

node_has_cluster() {
  local ip="$1"
  remote "${ip}" 'pvecm status >/dev/null 2>&1'
}

create_cluster() {
  log "Checking cluster state on ${PRIMARY_NODE_NAME} (${PRIMARY_NODE_IP})"
  if node_has_cluster "${PRIMARY_NODE_IP}"; then
    log "${PRIMARY_NODE_NAME} already has cluster state; not running pvecm create"
    remote "${PRIMARY_NODE_IP}" 'pvecm status && pvecm nodes'
    return
  fi

  log "Creating cluster '${CLUSTER_NAME}' on ${PRIMARY_NODE_NAME} (${PRIMARY_NODE_IP})"
  remote_tty "${PRIMARY_NODE_IP}" "pvecm create '${CLUSTER_NAME}' --link0 '${PRIMARY_NODE_IP}'"
  remote "${PRIMARY_NODE_IP}" 'pvecm status && pvecm nodes'
}

join_node() {
  local ip="$1" name="$2"

  log "Checking cluster state on ${name} (${ip})"
  if node_has_cluster "${ip}"; then
    log "${name} already has cluster state; not running pvecm add"
    remote "${ip}" 'pvecm status && pvecm nodes'
    return
  fi

  log "Joining ${name} (${ip}) to ${CLUSTER_NAME} via ${PRIMARY_NODE_IP}"
  log "You may be prompted for the root password of ${PRIMARY_NODE_NAME}."
  remote_tty "${ip}" "pvecm add '${PRIMARY_NODE_IP}' --link0 '${ip}'"

  log "Validating cluster from ${name}"
  remote "${ip}" 'pvecm status && pvecm nodes'
}

postcheck() {
  log "Running post-cluster checks"
  local ip
  for ip in ${PRIMARY_NODE_IP} ${JOIN_NODE_IPS}; do
    log "=== ${ip} ==="
    remote "${ip}" bash -s <<'REMOTE'
set -euo pipefail
hostname -s
pvecm status
pvecm nodes
systemctl is-active pve-cluster corosync pvedaemon pveproxy
pvesm status
REMOTE
  done

  log "Corosync link status from ${PRIMARY_NODE_NAME}"
  remote "${PRIMARY_NODE_IP}" 'corosync-cfgtool -s'
}

main() {
  require_confirmation

  local join_ips=(${JOIN_NODE_IPS})
  local join_names=(${JOIN_NODE_NAMES})
  if (( ${#join_ips[@]} != ${#join_names[@]} )); then
    err "JOIN_NODE_IPS and JOIN_NODE_NAMES must have the same number of entries"
    exit 1
  fi

  precheck_node "${PRIMARY_NODE_IP}" "${PRIMARY_NODE_NAME}"

  local idx
  for idx in "${!join_ips[@]}"; do
    precheck_node "${join_ips[$idx]}" "${join_names[$idx]}"
  done

  create_cluster

  for idx in "${!join_ips[@]}"; do
    join_node "${join_ips[$idx]}" "${join_names[$idx]}"
  done

  postcheck
  log "Done. Proxmox cluster '${CLUSTER_NAME}' should now contain all production nodes."
}

main "$@"
