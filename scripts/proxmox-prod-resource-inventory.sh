#!/usr/bin/env bash
#
# proxmox-prod-resource-inventory.sh — read-only resource inventory for the
# production Proxmox cluster.
#
# Uses the Proxmox API token from PVE_API_TOKEN, or reads it from Vault by
# default. Prints node CPU/memory/root-disk usage, per-node storage capacity,
# and the current guest footprint to help size upcoming Terraform-provisioned
# VMs.
#
set -euo pipefail

PVE_ENDPOINT="${PVE_ENDPOINT:-https://192.168.227.3:8006}"
VAULT_PATH="${VAULT_PATH:-secret/platform/proxmox/prod}"
VAULT_TOKEN_FIELD="${VAULT_TOKEN_FIELD:-PVE_API_TOKEN}"
PVE_API_TOKEN="${PVE_API_TOKEN:-}"

log() { printf '[pve-resource-inventory] %s\n' "$*" >&2; }
err() { printf '[pve-resource-inventory] ERROR: %s\n' "$*" >&2; }

usage() {
  cat <<EOF
Usage: $0

Read-only Proxmox resource inventory.

Environment overrides:
  PVE_ENDPOINT       default: ${PVE_ENDPOINT}
  PVE_API_TOKEN      full token string; if unset, read from Vault
  VAULT_PATH         default: ${VAULT_PATH}
  VAULT_TOKEN_FIELD  default: ${VAULT_TOKEN_FIELD}

Examples:
  $0
  PVE_ENDPOINT=https://192.168.227.4:8006 $0
  PVE_API_TOKEN='terraform@pve!main=...' $0
EOF
}

require_tools() {
  local missing=()
  for tool in curl jq column; do
    if ! command -v "${tool}" >/dev/null 2>&1; then
      missing+=("${tool}")
    fi
  done
  if (( ${#missing[@]} > 0 )); then
    err "missing required tool(s): ${missing[*]}"
    exit 1
  fi
}

load_token() {
  if [[ -n "${PVE_API_TOKEN}" ]]; then
    return 0
  fi

  if ! command -v vault >/dev/null 2>&1; then
    err "PVE_API_TOKEN is unset and vault CLI is unavailable"
    exit 1
  fi

  log "Reading Proxmox API token from Vault path ${VAULT_PATH}:${VAULT_TOKEN_FIELD}"
  PVE_API_TOKEN="$(vault kv get -field="${VAULT_TOKEN_FIELD}" "${VAULT_PATH}")"

  if [[ -z "${PVE_API_TOKEN}" ]]; then
    err "empty Proxmox API token from Vault"
    exit 1
  fi
}

api_get() {
  local path="$1"
  curl -fsSk \
    -H "Authorization: PVEAPIToken=${PVE_API_TOKEN}" \
    "${PVE_ENDPOINT%/}/api2/json/${path#/}"
}

print_node_summary() {
  printf '\n== Node capacity and current usage ==\n'
  api_get nodes | jq -r '
    def gib: ./1024/1024/1024;
    ["NODE","STATUS","CPU_THREADS","CPU_USED_%","MEM_USED_GiB","MEM_TOTAL_GiB","ROOT_USED_GiB","ROOT_TOTAL_GiB","UP_DAYS"],
    (.data | sort_by(.node)[] | [
      .node,
      .status,
      (.maxcpu | tostring),
      (((.cpu // 0) * 100) | tostring),
      ((.mem // 0 | gib) | tostring),
      ((.maxmem // 0 | gib) | tostring),
      ((.disk // 0 | gib) | tostring),
      ((.maxdisk // 0 | gib) | tostring),
      (((.uptime // 0) / 86400) | tostring)
    ])
    | @tsv
  ' | awk -F '\t' 'BEGIN { OFS="\t" }
    NR == 1 { print; next }
    {
      $4=sprintf("%.1f", $4)
      $5=sprintf("%.1f", $5)
      $6=sprintf("%.1f", $6)
      $7=sprintf("%.1f", $7)
      $8=sprintf("%.1f", $8)
      $9=sprintf("%.1f", $9)
      print
    }' | column -t -s $'\t'
}

print_node_hardware() {
  printf '\n== Node CPU model / topology / load ==\n'
  local nodes node
  nodes="$(api_get nodes | jq -r '.data | sort_by(.node)[] | .node')"

  {
    printf 'NODE\tCPU_MODEL\tSOCKETS\tCORES_PER_SOCKET\tTHREADS\tLOADAVG\n'
    while IFS= read -r node; do
      [[ -n "${node}" ]] || continue
      api_get "nodes/${node}/status" | jq -r --arg node "${node}" '
        .data as $d
        | [
          $node,
          ($d.cpuinfo.model // "unknown"),
          ($d.cpuinfo.sockets // "?" | tostring),
          ($d.cpuinfo.cores // "?" | tostring),
          ($d.cpuinfo.cpus // "?" | tostring),
          (($d.loadavg // []) | join(","))
        ]
        | @tsv
      '
    done <<<"${nodes}"
  } | column -t -s $'\t'
}

print_storage_summary() {
  printf '\n== Per-node storage capacity ==\n'
  local nodes node
  nodes="$(api_get nodes | jq -r '.data | sort_by(.node)[] | .node')"

  while IFS= read -r node; do
    [[ -n "${node}" ]] || continue
    printf '\n-- %s --\n' "${node}"
    api_get "nodes/${node}/storage" | jq -r '
      def gib: ./1024/1024/1024;
      ["STORAGE","TYPE","ENABLED","ACTIVE","USED_GiB","TOTAL_GiB","AVAIL_GiB","CONTENT"],
      (.data | sort_by(.storage)[] | [
        .storage,
        .type,
        (.enabled | tostring),
        (.active | tostring),
        ((.used // 0 | gib) | tostring),
        ((.total // 0 | gib) | tostring),
        ((.avail // 0 | gib) | tostring),
        (.content // "")
      ])
      | @tsv
    ' | awk -F '\t' 'BEGIN { OFS="\t" }
      NR == 1 { print; next }
      {
        $5=sprintf("%.1f", $5)
        $6=sprintf("%.1f", $6)
        $7=sprintf("%.1f", $7)
        print
      }' | column -t -s $'\t'
  done <<<"${nodes}"
}

print_guest_footprint() {
  printf '\n== Current guest footprint by node ==\n'
  api_get 'cluster/resources?type=vm' | jq -r '
    def gib: ./1024/1024/1024;
    ["NODE","TYPE","VMID","NAME","STATUS","CPU_LIMIT","MEM_GiB","DISK_GiB"],
    (.data | sort_by(.node, .vmid)[] | [
      (.node // ""),
      (.type // ""),
      (.vmid // "" | tostring),
      (.name // ""),
      (.status // ""),
      (.maxcpu // 0 | tostring),
      ((.maxmem // 0 | gib) | tostring),
      ((.maxdisk // 0 | gib) | tostring)
    ])
    | @tsv
  ' | awk -F '\t' 'BEGIN { OFS="\t" }
    NR == 1 { print; next }
    {
      $7=sprintf("%.1f", $7)
      $8=sprintf("%.1f", $8)
      print
    }' | column -t -s $'\t'
}

main() {
  if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    usage
    exit 0
  fi
  if (( $# > 0 )); then
    err "unexpected positional arguments"
    usage >&2
    exit 1
  fi

  require_tools
  load_token

  log "Querying Proxmox endpoint ${PVE_ENDPOINT%/}"
  print_node_summary
  print_node_hardware
  print_storage_summary
  print_guest_footprint
}

main "$@"
