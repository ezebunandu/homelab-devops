#!/usr/bin/env bash
#
# validate-proxmox-prod-cluster.sh — read-only validation for the production
# Proxmox cluster after pvecm create/add has completed.
#
# Runs on the workstation. Uses SSH to inspect each PVE node. This script is
# intentionally read-only: it does not apply, patch, restart, join, or delete
# anything.
#
set -euo pipefail

CLUSTER_NAME="${CLUSTER_NAME:-pve-prod}"
PRIMARY_NODE_IP="${PRIMARY_NODE_IP:-192.168.227.3}"
NODE_IPS="${NODE_IPS:-192.168.227.3 192.168.227.4 192.168.227.5}"
NODE_NAMES="${NODE_NAMES:-pve-prod-1 pve-prod-2 pve-prod-3}"
NODE_FQDNS="${NODE_FQDNS:-pve-prod-1.lab.hezebonica.ca pve-prod-2.lab.hezebonica.ca pve-prod-3.lab.hezebonica.ca}"
REMOTE_USER="${REMOTE_USER:-root}"
SSH_OPTS="${SSH_OPTS:-}"

failures=0

log() { printf '[pve-prod-validate] %s\n' "$*"; }
warn() { printf '[pve-prod-validate] WARN: %s\n' "$*" >&2; }
fail() { printf '[pve-prod-validate] FAIL: %s\n' "$*" >&2; failures=$((failures + 1)); }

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

check_remote() {
  local description="$1" host="$2"
  shift 2
  if remote "${host}" "$@"; then
    log "PASS ${host}: ${description}"
  else
    fail "${host}: ${description}"
  fi
}

check_output_contains() {
  local description="$1" expected="$2" host="$3"
  shift 3
  local output
  if ! output=$(remote "${host}" "$@" 2>&1); then
    printf '%s\n' "${output}" >&2
    fail "${host}: ${description} command failed"
    return
  fi
  if grep -Fq -- "${expected}" <<<"${output}"; then
    log "PASS ${host}: ${description}"
  else
    printf '%s\n' "${output}" >&2
    fail "${host}: ${description}; expected output to contain: ${expected}"
  fi
}

check_no_failed_units() {
  local host="$1" output
  if output=$(remote "${host}" bash -s <<'REMOTE'
set -euo pipefail
failed=$(systemctl --failed --no-legend || true)
if [[ -n "${failed}" ]]; then
  printf '%s\n' "${failed}" >&2
  exit 1
fi
REMOTE
  ); then
    log "PASS ${host}: no failed systemd units"
  else
    printf '%s\n' "${output}" >&2
    fail "${host}: no failed systemd units"
  fi
}

validate_inputs() {
  local ips=(${NODE_IPS})
  local names=(${NODE_NAMES})
  local fqdns=(${NODE_FQDNS})

  if (( ${#ips[@]} != ${#names[@]} )); then
    fail "NODE_IPS and NODE_NAMES must contain the same number of entries"
  fi
  if (( ${#ips[@]} != ${#fqdns[@]} )); then
    fail "NODE_IPS and NODE_FQDNS must contain the same number of entries"
  fi
  if (( ${#ips[@]} != 3 )); then
    warn "Expected 3 production PVE nodes, got ${#ips[@]}"
  fi

  if (( failures > 0 )); then
    exit 1
  fi
}

validate_node() {
  local ip="$1" expected_name="$2" expected_fqdn="$3"

  log "=== Validating ${expected_name} (${ip}) ==="

  check_output_contains "short hostname" "${expected_name}" "${ip}" hostname -s
  check_output_contains "FQDN/hostname resolution includes expected FQDN" "${expected_fqdn}" "${ip}" getent hosts "${expected_name}"

  check_remote "pveversion works" "${ip}" pveversion
  check_remote "chrony active" "${ip}" systemctl is-active chrony
  check_remote "pve-cluster active" "${ip}" systemctl is-active pve-cluster
  check_remote "corosync active" "${ip}" systemctl is-active corosync
  check_remote "pvedaemon active" "${ip}" systemctl is-active pvedaemon
  check_remote "pveproxy active" "${ip}" systemctl is-active pveproxy

  check_output_contains "cluster is quorate" "Quorate:          Yes" "${ip}" pvecm status
  check_output_contains "cluster name is ${CLUSTER_NAME}" "Name:             ${CLUSTER_NAME}" "${ip}" pvecm status

  local name
  for name in ${NODE_NAMES}; do
    check_remote "resolves short name ${name}" "${ip}" getent hosts "${name}"
  done

  local fqdn
  for fqdn in ${NODE_FQDNS}; do
    check_remote "resolves FQDN ${fqdn}" "${ip}" getent hosts "${fqdn}"
  done

  check_remote "storage status works" "${ip}" pvesm status
  check_no_failed_units "${ip}"

  log "--- ${expected_name}: pvecm nodes ---"
  if ! remote "${ip}" pvecm nodes; then
    fail "${ip}: pvecm nodes"
  fi

  log "--- ${expected_name}: pvesm status ---"
  if ! remote "${ip}" pvesm status; then
    fail "${ip}: pvesm status"
  fi
}

validate_cluster_from_primary() {
  log "=== Validating whole cluster from primary ${PRIMARY_NODE_IP} ==="

  local name
  for name in ${NODE_NAMES}; do
    check_output_contains "pvecm nodes includes ${name}" "${name}" "${PRIMARY_NODE_IP}" pvecm nodes
  done

  check_remote "corosync link status works" "${PRIMARY_NODE_IP}" corosync-cfgtool -s

  log "--- corosync-cfgtool -s ---"
  if ! remote "${PRIMARY_NODE_IP}" corosync-cfgtool -s; then
    fail "${PRIMARY_NODE_IP}: corosync-cfgtool -s"
  fi

  log "--- pvecm status ---"
  if ! remote "${PRIMARY_NODE_IP}" pvecm status; then
    fail "${PRIMARY_NODE_IP}: pvecm status"
  fi
}

main() {
  validate_inputs

  local ips=(${NODE_IPS})
  local names=(${NODE_NAMES})
  local fqdns=(${NODE_FQDNS})
  local idx

  for idx in "${!ips[@]}"; do
    validate_node "${ips[$idx]}" "${names[$idx]}" "${fqdns[$idx]}"
  done

  validate_cluster_from_primary

  if (( failures > 0 )); then
    fail "Validation completed with ${failures} failure(s)"
    exit 1
  fi

  log "Validation passed for Proxmox cluster '${CLUSTER_NAME}'."
}

main "$@"
