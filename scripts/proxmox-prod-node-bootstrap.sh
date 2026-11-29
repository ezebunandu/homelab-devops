#!/usr/bin/env bash
#
# proxmox-prod-node-bootstrap.sh — post-install baseline for production PVE nodes.
#
# Run as root on each production Proxmox node after installing the stock
# Proxmox VE 9.3 ISO. The script is intentionally node-local and idempotent:
# it does not create/join clusters, create Terraform tokens, store secrets, or
# coordinate with other nodes.
#
# Host-specific values can be overridden with environment variables. See the
# scripts/README.md runbook for examples.
#
set -euo pipefail

PVE_EXPECTED_MAJOR="${PVE_EXPECTED_MAJOR:-9}"
PVE_EXPECTED_CODENAME="${PVE_EXPECTED_CODENAME:-trixie}"
ALLOW_PVE_VERSION_MISMATCH="${ALLOW_PVE_VERSION_MISMATCH:-no}"

CONFIGURE_APT="${CONFIGURE_APT:-yes}"
INSTALL_PACKAGES="${INSTALL_PACKAGES:-yes}"
APT_PACKAGES="${APT_PACKAGES:-ca-certificates curl wget git vim tmux htop iotop iftop jq lsof ncdu chrony gdisk parted lvm2 smartmontools nvme-cli ethtool}"
PVE_NO_SUBSCRIPTION_SOURCE_FILE="${PVE_NO_SUBSCRIPTION_SOURCE_FILE:-/etc/apt/sources.list.d/pve-no-subscription.list}"

CONFIGURE_DNS="${CONFIGURE_DNS:-yes}"
DNS_PRIMARY="${DNS_PRIMARY:-172.16.0.2}"
DNS_SECONDARY="${DNS_SECONDARY:-}"
DNS_SEARCH="${DNS_SEARCH:-lab.hezebonica.ca}"

CONFIGURE_TIME="${CONFIGURE_TIME:-yes}"
TIMEZONE="${TIMEZONE:-Etc/UTC}"
# Optional, space-separated, for example: "192.168.227.1 time.cloudflare.com"
NTP_SERVERS="${NTP_SERVERS:-}"

CONFIGURE_SSH_KEYS="${CONFIGURE_SSH_KEYS:-yes}"
SSH_USER="${SSH_USER:-root}"
# Public keys only. Prefer SSH_AUTHORIZED_KEYS_FILE to avoid shell history.
SSH_AUTHORIZED_KEYS_FILE="${SSH_AUTHORIZED_KEYS_FILE:-}"
SSH_AUTHORIZED_KEYS="${SSH_AUTHORIZED_KEYS:-}"

CONFIGURE_SSH_BASELINE="${CONFIGURE_SSH_BASELINE:-yes}"
SSH_PERMIT_ROOT_LOGIN="${SSH_PERMIT_ROOT_LOGIN:-prohibit-password}"
SSH_PASSWORD_AUTHENTICATION="${SSH_PASSWORD_AUTHENTICATION:-no}"
SSH_KBD_INTERACTIVE_AUTHENTICATION="${SSH_KBD_INTERACTIVE_AUTHENTICATION:-no}"
SSH_ALLOW_KEYLESS_BASELINE="${SSH_ALLOW_KEYLESS_BASELINE:-no}"
SSH_BASELINE_DROPIN="${SSH_BASELINE_DROPIN:-/etc/ssh/sshd_config.d/50-homelab-prod-baseline.conf}"

CONFIGURE_HOSTS="${CONFIGURE_HOSTS:-yes}"
PVE_PROD_1_IP="${PVE_PROD_1_IP:-192.168.227.3}"
PVE_PROD_1_HOST="${PVE_PROD_1_HOST:-pve-prod-1.lab.hezebonica.ca}"
PVE_PROD_1_SHORT="${PVE_PROD_1_SHORT:-pve-prod-1}"
PVE_PROD_2_IP="${PVE_PROD_2_IP:-192.168.227.4}"
PVE_PROD_2_HOST="${PVE_PROD_2_HOST:-pve-prod-2.lab.hezebonica.ca}"
PVE_PROD_2_SHORT="${PVE_PROD_2_SHORT:-pve-prod-2}"
PVE_PROD_3_IP="${PVE_PROD_3_IP:-192.168.227.5}"
PVE_PROD_3_HOST="${PVE_PROD_3_HOST:-pve-prod-3.lab.hezebonica.ca}"
PVE_PROD_3_SHORT="${PVE_PROD_3_SHORT:-pve-prod-3}"
# Optional newline-separated extra hosts entries: "IP fqdn short".
PVE_HOSTS_EXTRA="${PVE_HOSTS_EXTRA:-}"

CONFIGURE_SNIPPETS="${CONFIGURE_SNIPPETS:-yes}"
SNIPPETS_STORAGE="${SNIPPETS_STORAGE:-local}"

SUPPRESS_SUBSCRIPTION_NAG="${SUPPRESS_SUBSCRIPTION_NAG:-yes}"
PROXMOX_LIB_JS="${PROXMOX_LIB_JS:-/usr/share/javascript/proxmox-widget-toolkit/proxmoxlib.js}"

STORAGE_PREFLIGHT="${STORAGE_PREFLIGHT:-yes}"
# Optional, space-separated block devices expected on this node, for example:
# REQUIRED_STORAGE_DEVICES="/dev/sdb /dev/nvme0n1"
REQUIRED_STORAGE_DEVICES="${REQUIRED_STORAGE_DEVICES:-}"
REGISTER_LVMTHIN_STORAGE="${REGISTER_LVMTHIN_STORAGE:-no}"
LVMTHIN_STORAGE_NAME="${LVMTHIN_STORAGE_NAME:-}"
LVMTHIN_VG="${LVMTHIN_VG:-}"
LVMTHIN_POOL="${LVMTHIN_POOL:-}"
LVMTHIN_CONTENT="${LVMTHIN_CONTENT:-images,rootdir}"
LVMTHIN_NODES="${LVMTHIN_NODES:-$(hostname -s 2>/dev/null || hostname)}"

log() { printf '[pve-prod-bootstrap] %s\n' "$*"; }
err() { printf '[pve-prod-bootstrap] ERROR: %s\n' "$*" >&2; }

require_root() {
  if [[ $EUID -ne 0 ]]; then
    err "must be run as root on the PVE node"
    exit 1
  fi
}

require_tools() {
  local t missing=()
  for t in apt-get awk bash cmp getent grep hostname id install mktemp pvesh pvesm python3 systemctl timedatectl; do
    command -v "$t" >/dev/null 2>&1 || missing+=("$t")
  done
  if (( ${#missing[@]} )); then
    err "missing required tools: ${missing[*]}"
    exit 1
  fi
}

check_pve_version() {
  if ! command -v pveversion >/dev/null 2>&1; then
    err "pveversion not found; this script must run on a Proxmox VE node"
    exit 1
  fi

  local version major codename
  version=$(pveversion | awk -F'/' '/pve-manager/ {print $2}' | awk '{print $1}' || true)
  major="${version%%.*}"
  codename=$(. /etc/os-release 2>/dev/null && printf '%s' "${VERSION_CODENAME:-unknown}")

  if [[ -n "${PVE_EXPECTED_MAJOR}" && "${major}" != "${PVE_EXPECTED_MAJOR}" ]]; then
    if [[ "${ALLOW_PVE_VERSION_MISMATCH}" != "yes" ]]; then
      err "expected Proxmox VE major ${PVE_EXPECTED_MAJOR}, found '${version:-unknown}'"
      err "set ALLOW_PVE_VERSION_MISMATCH=yes only after reviewing the script against this PVE release"
      exit 1
    fi
    log "PVE version mismatch allowed: expected major ${PVE_EXPECTED_MAJOR}, found ${version:-unknown}"
  else
    log "Detected Proxmox VE ${version:-unknown}"
  fi

  if [[ -n "${PVE_EXPECTED_CODENAME}" && "${codename}" != "${PVE_EXPECTED_CODENAME}" ]]; then
    if [[ "${ALLOW_PVE_VERSION_MISMATCH}" != "yes" ]]; then
      err "expected Debian codename ${PVE_EXPECTED_CODENAME}, found '${codename}'"
      err "set ALLOW_PVE_VERSION_MISMATCH=yes only after reviewing apt repository settings"
      exit 1
    fi
    log "Debian codename mismatch allowed: expected ${PVE_EXPECTED_CODENAME}, found ${codename}"
  fi
}

ssh_user_home() {
  if [[ "${SSH_USER}" == "root" ]]; then
    printf '/root'
    return
  fi
  getent passwd "${SSH_USER}" | awk -F: '{print $6}'
}

count_key_lines() {
  grep -vcE '^[[:space:]]*($|#)' "$1" 2>/dev/null || true
}

validate_inputs() {
  log "Validating input before making changes"

  if [[ "${CONFIGURE_SSH_KEYS}" == "yes" || "${CONFIGURE_SSH_BASELINE}" == "yes" ]]; then
    local home
    home=$(ssh_user_home)
    if [[ -z "${home}" ]]; then
      err "SSH_USER '${SSH_USER}' does not exist"
      exit 1
    fi
  fi

  if [[ "${CONFIGURE_SSH_KEYS}" == "yes" && -n "${SSH_AUTHORIZED_KEYS_FILE}" && ! -f "${SSH_AUTHORIZED_KEYS_FILE}" ]]; then
    err "SSH_AUTHORIZED_KEYS_FILE does not exist: ${SSH_AUTHORIZED_KEYS_FILE}"
    exit 1
  fi

  if [[ "${CONFIGURE_SSH_BASELINE}" == "yes" && "${SSH_PASSWORD_AUTHENTICATION}" == "no" && "${SSH_ALLOW_KEYLESS_BASELINE}" != "yes" ]]; then
    local home auth_file existing_keys file_keys inline_keys total_keys
    home=$(ssh_user_home)
    auth_file="${home}/.ssh/authorized_keys"
    existing_keys=0
    file_keys=0
    inline_keys=0
    [[ -f "${auth_file}" ]] && existing_keys=$(count_key_lines "${auth_file}")
    [[ -n "${SSH_AUTHORIZED_KEYS_FILE}" ]] && file_keys=$(count_key_lines "${SSH_AUTHORIZED_KEYS_FILE}")
    if [[ -n "${SSH_AUTHORIZED_KEYS}" ]]; then
      inline_keys=$(grep -vcE '^[[:space:]]*($|#)' <<<"${SSH_AUTHORIZED_KEYS}" || true)
    fi
    total_keys=$(( existing_keys + file_keys + inline_keys ))
    if (( total_keys == 0 )); then
      err "refusing to disable SSH password auth for ${SSH_USER} because no authorized keys exist or were provided"
      err "provide SSH_AUTHORIZED_KEYS_FILE/SSH_AUTHORIZED_KEYS first, set SSH_PASSWORD_AUTHENTICATION=yes, or set SSH_ALLOW_KEYLESS_BASELINE=yes"
      exit 1
    fi
  fi

  if [[ "${REGISTER_LVMTHIN_STORAGE}" == "yes" && ( -z "${LVMTHIN_STORAGE_NAME}" || -z "${LVMTHIN_VG}" || -z "${LVMTHIN_POOL}" ) ]]; then
    err "REGISTER_LVMTHIN_STORAGE=yes requires LVMTHIN_STORAGE_NAME, LVMTHIN_VG, and LVMTHIN_POOL"
    exit 1
  fi
}

configure_apt_repositories() {
  [[ "${CONFIGURE_APT}" == "yes" ]] || { log "Skipping apt repository configuration"; return; }

  local codename signed_by source_line
  codename=$(. /etc/os-release 2>/dev/null && printf '%s' "${VERSION_CODENAME:-${PVE_EXPECTED_CODENAME}}")
  signed_by=""
  if [[ -f /usr/share/keyrings/proxmox-archive-keyring.gpg ]]; then
    signed_by="[signed-by=/usr/share/keyrings/proxmox-archive-keyring.gpg] "
  fi
  source_line="deb ${signed_by}http://download.proxmox.com/debian/pve ${codename} pve-no-subscription"

  log "Disabling Proxmox enterprise apt sources"
  python3 - <<'PY'
from pathlib import Path
for path in Path('/etc/apt/sources.list.d').glob('*'):
    if path.suffix not in ('.list', '.sources'):
        continue
    try:
        text = path.read_text()
    except UnicodeDecodeError:
        continue
    if 'enterprise.proxmox.com' not in text:
        continue
    original = text
    if path.suffix == '.list':
        lines = []
        for line in text.splitlines():
            if 'enterprise.proxmox.com' in line and not line.lstrip().startswith('#'):
                lines.append('# disabled by homelab prod bootstrap: ' + line)
            else:
                lines.append(line)
        text = '\n'.join(lines) + ('\n' if original.endswith('\n') else '')
    else:
        lines = text.splitlines()
        replaced = False
        for idx, line in enumerate(lines):
            if line.lower().startswith('enabled:'):
                lines[idx] = 'Enabled: no'
                replaced = True
        if not replaced:
            lines.append('Enabled: no')
        text = '\n'.join(lines) + '\n'
    if text != original:
        path.write_text(text)
PY

  if [[ -f "${PVE_NO_SUBSCRIPTION_SOURCE_FILE}" ]] && grep -Fxq "${source_line}" "${PVE_NO_SUBSCRIPTION_SOURCE_FILE}"; then
    log "No-subscription repo already configured in ${PVE_NO_SUBSCRIPTION_SOURCE_FILE}"
  else
    log "Writing no-subscription repo to ${PVE_NO_SUBSCRIPTION_SOURCE_FILE}"
    install -d -m 0755 "$(dirname "${PVE_NO_SUBSCRIPTION_SOURCE_FILE}")"
    printf '# Managed by scripts/proxmox-prod-node-bootstrap.sh\n%s\n' "${source_line}" >"${PVE_NO_SUBSCRIPTION_SOURCE_FILE}"
  fi
}

install_useful_packages() {
  [[ "${INSTALL_PACKAGES}" == "yes" ]] || { log "Skipping package installation"; return; }
  log "Updating apt metadata"
  apt-get update
  # shellcheck disable=SC2086 # APT_PACKAGES is intentionally shell-split.
  DEBIAN_FRONTEND=noninteractive apt-get install -y ${APT_PACKAGES}
}

configure_dns() {
  [[ "${CONFIGURE_DNS}" == "yes" ]] || { log "Skipping DNS configuration"; return; }
  local node
  node=$(hostname -s)
  local dns_args=(--dns1 "${DNS_PRIMARY}" --search "${DNS_SEARCH}")
  if [[ -n "${DNS_SECONDARY}" ]]; then
    dns_args+=(--dns2 "${DNS_SECONDARY}")
    log "Setting DNS on node '${node}' to ${DNS_PRIMARY}, ${DNS_SECONDARY} (search: ${DNS_SEARCH})"
  else
    log "Setting DNS on node '${node}' to ${DNS_PRIMARY} (search: ${DNS_SEARCH}); leaving dns2 unchanged if already set"
  fi
  pvesh set "/nodes/${node}/dns" "${dns_args[@]}" >/dev/null
}

configure_time() {
  [[ "${CONFIGURE_TIME}" == "yes" ]] || { log "Skipping time configuration"; return; }

  local current_tz
  current_tz=$(timedatectl show -p Timezone --value 2>/dev/null || true)
  if [[ "${current_tz}" != "${TIMEZONE}" ]]; then
    log "Setting timezone to ${TIMEZONE}"
    timedatectl set-timezone "${TIMEZONE}"
  else
    log "Timezone already ${TIMEZONE}"
  fi

  local chrony_sources_changed=no
  if [[ -n "${NTP_SERVERS}" ]]; then
    log "Ensuring chrony source override (${NTP_SERVERS})"
    install -d -m 0755 /etc/chrony/sources.d
    local desired_sources
    desired_sources=$(mktemp)
    {
      printf '# Managed by scripts/proxmox-prod-node-bootstrap.sh\n'
      local server
      for server in ${NTP_SERVERS}; do
        printf 'server %s iburst\n' "${server}"
      done
    } >"${desired_sources}"

    if [[ ! -f /etc/chrony/sources.d/homelab-prod.sources ]] || ! cmp -s "${desired_sources}" /etc/chrony/sources.d/homelab-prod.sources; then
      install -m 0644 "${desired_sources}" /etc/chrony/sources.d/homelab-prod.sources
      chrony_sources_changed=yes
    fi
    rm -f "${desired_sources}"
  fi

  log "Enabling chrony"
  systemctl enable --now chrony >/dev/null
  if [[ "${chrony_sources_changed}" == "yes" ]]; then
    log "Restarting chrony because managed sources changed"
    systemctl restart chrony >/dev/null
  fi
}

append_authorized_key() {
  local key="$1" auth_file="$2"
  [[ -n "${key//[[:space:]]/}" ]] || return 0
  [[ "${key}" =~ ^[[:space:]]*# ]] && return 0
  if ! grep -Fxq -- "${key}" "${auth_file}" 2>/dev/null; then
    printf '%s\n' "${key}" >>"${auth_file}"
  fi
}

configure_ssh_keys() {
  [[ "${CONFIGURE_SSH_KEYS}" == "yes" ]] || { log "Skipping SSH authorized_keys configuration"; return; }

  local home ssh_dir auth_file ssh_group installed_any=no
  home=$(ssh_user_home)
  if [[ -z "${home}" ]]; then
    err "SSH_USER '${SSH_USER}' does not exist"
    exit 1
  fi
  ssh_group=$(id -gn "${SSH_USER}")

  ssh_dir="${home}/.ssh"
  auth_file="${ssh_dir}/authorized_keys"
  install -d -m 0700 -o "${SSH_USER}" -g "${ssh_group}" "${ssh_dir}"
  if [[ ! -e "${auth_file}" ]]; then
    install -m 0600 -o "${SSH_USER}" -g "${ssh_group}" /dev/null "${auth_file}"
  elif [[ -L "${auth_file}" ]]; then
    # Proxmox commonly symlinks /root/.ssh/authorized_keys into /etc/pve,
    # a pmxcfs mount that does not support normal chown/chmod operations.
    # Leave ownership/mode alone and append keys through the symlink.
    log "${auth_file} is a symlink; leaving ownership/mode unchanged"
  else
    chown "${SSH_USER}:${ssh_group}" "${auth_file}"
    chmod 0600 "${auth_file}"
  fi

  if [[ -n "${SSH_AUTHORIZED_KEYS_FILE}" ]]; then
    while IFS= read -r key || [[ -n "${key}" ]]; do
      append_authorized_key "${key}" "${auth_file}"
      installed_any=yes
    done <"${SSH_AUTHORIZED_KEYS_FILE}"
  fi

  if [[ -n "${SSH_AUTHORIZED_KEYS}" ]]; then
    while IFS= read -r key || [[ -n "${key}" ]]; do
      append_authorized_key "${key}" "${auth_file}"
      installed_any=yes
    done <<<"${SSH_AUTHORIZED_KEYS}"
  fi

  if [[ "${installed_any}" == "yes" ]]; then
    log "SSH authorized_keys updated for ${SSH_USER} (key material not printed)"
  else
    log "No SSH_AUTHORIZED_KEYS_FILE or SSH_AUTHORIZED_KEYS provided; leaving existing keys unchanged"
  fi
}

configure_ssh_baseline() {
  [[ "${CONFIGURE_SSH_BASELINE}" == "yes" ]] || { log "Skipping SSH baseline configuration"; return; }

  log "Writing SSH baseline drop-in ${SSH_BASELINE_DROPIN}"
  install -d -m 0755 "$(dirname "${SSH_BASELINE_DROPIN}")"
  cat >"${SSH_BASELINE_DROPIN}" <<EOF
# Managed by scripts/proxmox-prod-node-bootstrap.sh
PermitRootLogin ${SSH_PERMIT_ROOT_LOGIN}
PasswordAuthentication ${SSH_PASSWORD_AUTHENTICATION}
KbdInteractiveAuthentication ${SSH_KBD_INTERACTIVE_AUTHENTICATION}
PubkeyAuthentication yes
X11Forwarding no
ClientAliveInterval 300
ClientAliveCountMax 2
EOF

  if command -v sshd >/dev/null 2>&1; then
    sshd -t
  elif [[ -x /usr/sbin/sshd ]]; then
    /usr/sbin/sshd -t
  else
    err "sshd binary not found for config validation"
    exit 1
  fi

  if systemctl cat ssh.service >/dev/null 2>&1; then
    systemctl reload ssh >/dev/null || systemctl restart ssh >/dev/null
  elif systemctl cat sshd.service >/dev/null 2>&1; then
    systemctl reload sshd >/dev/null || systemctl restart sshd >/dev/null
  else
    err "neither ssh.service nor sshd.service is known to systemd"
    exit 1
  fi
}

configure_hosts() {
  [[ "${CONFIGURE_HOSTS}" == "yes" ]] || { log "Skipping /etc/hosts configuration"; return; }
  log "Writing managed production PVE host entries to /etc/hosts"

  local block
  block=$(cat <<EOF
${PVE_PROD_1_IP} ${PVE_PROD_1_HOST} ${PVE_PROD_1_SHORT}
${PVE_PROD_2_IP} ${PVE_PROD_2_HOST} ${PVE_PROD_2_SHORT}
${PVE_PROD_3_IP} ${PVE_PROD_3_HOST} ${PVE_PROD_3_SHORT}
EOF
)
  if [[ -n "${PVE_HOSTS_EXTRA}" ]]; then
    block="${block}"$'\n'"${PVE_HOSTS_EXTRA}"
  fi

  HOSTS_BLOCK="${block}" python3 - <<'PY'
import os
from pathlib import Path
path = Path('/etc/hosts')
start = '# BEGIN homelab prod pve hosts'
end = '# END homelab prod pve hosts'
block = os.environ['HOSTS_BLOCK'].rstrip() + '\n'
managed = f'{start}\n{block}{end}\n'
text = path.read_text() if path.exists() else ''
if start in text and end in text:
    before, rest = text.split(start, 1)
    _, after = rest.split(end, 1)
    new = before.rstrip() + '\n\n' + managed + after.lstrip('\n')
else:
    new = text.rstrip() + '\n\n' + managed
path.write_text(new)
PY
}

enable_snippets() {
  [[ "${CONFIGURE_SNIPPETS}" == "yes" ]] || { log "Skipping snippets storage configuration"; return; }

  local current merged
  current=$(pvesh get "/storage/${SNIPPETS_STORAGE}" --output-format json \
    | python3 -c 'import json,sys; print(json.load(sys.stdin).get("content", ""))')

  if [[ ",${current}," == *,snippets,* ]]; then
    log "Snippets already enabled on storage '${SNIPPETS_STORAGE}'"
    return
  fi

  merged="${current:+${current},}snippets"
  log "Enabling snippets on storage '${SNIPPETS_STORAGE}'"
  pvesh set "/storage/${SNIPPETS_STORAGE}" --content "${merged}" >/dev/null
}

suppress_subscription_nag() {
  [[ "${SUPPRESS_SUBSCRIPTION_NAG}" == "yes" ]] || { log "Skipping subscription UI nag suppression"; return; }

  if [[ ! -f "${PROXMOX_LIB_JS}" ]]; then
    err "Proxmox widget library not found: ${PROXMOX_LIB_JS}"
    exit 1
  fi

  log "Ensuring no-subscription UI nag is suppressed"
  python3 - "${PROXMOX_LIB_JS}" <<'PY'
from pathlib import Path
import re
import shutil
import sys
path = Path(sys.argv[1])
marker = 'homelab-prod-bootstrap: no-subscription UI nag suppressed'
text = path.read_text()
if marker in text:
    sys.exit(0)
pattern = re.compile(
    r"if\s*\(\s*res\s*===\s*null\s*\|\|.*?\.data\.status\.toLowerCase\(\)\s*!==\s*['\"]active['\"]\s*\)\s*\{",
    re.S,
)
replacement = f"if (false) {{ // {marker}"
new, count = pattern.subn(replacement, text, count=1)
if count != 1:
    sys.stderr.write(f"Could not find expected subscription check in {path}\n")
    sys.exit(1)
backup = path.with_suffix(path.suffix + '.homelab-prod-bootstrap.bak')
if not backup.exists():
    shutil.copy2(path, backup)
path.write_text(new)
PY

  systemctl restart pveproxy >/dev/null
}

storage_preflight() {
  [[ "${STORAGE_PREFLIGHT}" == "yes" ]] || { log "Skipping storage preflight"; return; }

  local dev
  for dev in ${REQUIRED_STORAGE_DEVICES}; do
    if [[ ! -b "${dev}" ]]; then
      err "required storage device missing: ${dev}"
      exit 1
    fi
    log "Required storage device present: ${dev}"
    lsblk -o NAME,SIZE,MODEL,SERIAL,FSTYPE,MOUNTPOINT "${dev}" | sed 's/^/  /'
  done

  if [[ "${REGISTER_LVMTHIN_STORAGE}" != "yes" ]]; then
    return
  fi

  if ! command -v lvs >/dev/null 2>&1; then
    err "lvs is required for LVM-thin registration preflight"
    exit 1
  fi
  if ! lvs "${LVMTHIN_VG}/${LVMTHIN_POOL}" >/dev/null 2>&1; then
    err "LVM thin pool not found: ${LVMTHIN_VG}/${LVMTHIN_POOL}"
    exit 1
  fi

  if pvesh get "/storage/${LVMTHIN_STORAGE_NAME}" >/dev/null 2>&1; then
    log "PVE storage '${LVMTHIN_STORAGE_NAME}' already registered"
    return
  fi

  log "Registering existing LVM-thin storage '${LVMTHIN_STORAGE_NAME}' (vg=${LVMTHIN_VG}, pool=${LVMTHIN_POOL})"
  pvesm add lvmthin "${LVMTHIN_STORAGE_NAME}" \
    --vgname "${LVMTHIN_VG}" \
    --thinpool "${LVMTHIN_POOL}" \
    --content "${LVMTHIN_CONTENT}" \
    --nodes "${LVMTHIN_NODES}"
}

main() {
  require_root
  require_tools
  check_pve_version
  validate_inputs
  configure_apt_repositories
  install_useful_packages
  configure_dns
  configure_time
  configure_ssh_keys
  configure_ssh_baseline
  configure_hosts
  enable_snippets
  suppress_subscription_nag
  storage_preflight
  log "Done. This script did not create/join a cluster or create Terraform/API tokens."
}

main "$@"
