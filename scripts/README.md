# Homelab bring-up scripts

| Script | Where it runs | What it does |
|---|---|---|
| `proxmox-setup.sh` | PVE node, as `root` | Node DNS, snippets storage, Terraform role/user/token |
| `proxmox-storage-setup.sh` | PVE node, as `root` | Extends `local-lvm` into the free tail of `/dev/sda`; optionally wipes `/dev/sdb` and creates `local-ssd` thin pool for Talos system disks |
| `proxmox-prod-node-bootstrap.sh` | Production PVE node, as `root` | Post-install PVE 9.3 baseline: apt repos, packages, DNS, time, SSH, hosts, snippets, UI nag suppression, and storage preflight/registration |
| `copy-proxmox-prod-bootstrap.sh` | Workstation | Copies the production PVE bootstrap script, and optionally public SSH keys, to each production Proxmox node |
| `traefik-setup.sh` | Traefik VM, as service user | `~/traefik/` compose stack with the v3.6.6 config that works against Docker 29; owns `dynamic.d/00-base.yml` |
| `traefik-add-pve-prod-cluster.sh` | Traefik VM, as service user | Drops `dynamic.d/20-pve-prod-cluster.yml` with routes for the 3 prod Proxmox nodes |
| `pihole-wildcard.sh` | Host running the Pi-hole container, with sudo | Writes the `address=/<subdomain>/<ip>` record, validates, reloads |
| `traefik-backup.sh` | Workstation | Pulls stateful Traefik config (`acme.json`, `dynamic.d/`, `.env`, compose files) off the Traefik VM over SSH; produces a timestamped tarball + SHA256 manifest |

## `proxmox-prod-node-bootstrap.sh`

Run once on each fresh production Proxmox node after installing from the stock Proxmox VE 9.3 ISO line, currently `Proxmox VE 9.3-1`. Download the ISO from the upstream Proxmox VE downloads page (`https://www.proxmox.com/en/downloads/proxmox-virtual-environment/iso`), install with the normal Proxmox installer, set the node hostname/IP for the target machine, then run this script manually over SSH or from Datacenter → node → Shell.

Production node hostnames/IPs expected by this runbook:

| Node | Hostname | IP |
|---|---|---|
| 1 | `pve-prod-1` | `192.168.227.3` |
| 2 | `pve-prod-2` | `192.168.227.4` |
| 3 | `pve-prod-3` | `192.168.227.5` |

The script is safe to re-run and only performs node-local baseline work:

- disables Proxmox enterprise apt sources and enables the no-subscription repo;
- installs useful operator/storage/debugging packages;
- configures node DNS/search domain;
- configures timezone and chrony;
- installs jump-box public SSH keys when provided;
- writes a conservative SSH drop-in and validates it before reload;
- maintains `/etc/hosts` entries for all three production PVE nodes;
- enables `snippets` content on the local storage;
- suppresses the Proxmox no-subscription UI nag;
- optionally checks expected storage devices and registers an already-created LVM-thin pool.

It intentionally does **not** create/join a Proxmox cluster, create Terraform/API tokens, store secrets, format disks, or coordinate with other nodes. Future Proxmox autoinstall/answer-file/firstboot work is explicitly deferred until this script has been proven manually on the Dell, mini, and desktop production hardware; a future firstboot wrapper can call this script without changing its contract.

Copy the script to the nodes and provide the jump-box public key from a local file on each node. The copy helper runs from the workstation and does not execute the bootstrap remotely:

```bash
LOCAL_AUTHORIZED_KEYS_FILE=/tmp/pve-bootstrap/jumpbox_authorized_keys.pub \
./scripts/copy-proxmox-prod-bootstrap.sh
```

By default the copy helper targets `192.168.227.3 192.168.227.4 192.168.227.5`, writes `/root/proxmox-prod-node-bootstrap.sh`, and writes `/root/jumpbox_authorized_keys.pub` when `LOCAL_AUTHORIZED_KEYS_FILE` is set. Override with `PVE_NODES`, `REMOTE_USER`, `REMOTE_DIR`, `SSH_OPTS`, or `SCP_OPTS` if needed.

Then SSH to each node and run the bootstrap. The bootstrap script validates SSH key inputs before making changes so a missing key file or keyless password-auth disable does not leave the node half-configured:

```bash
ssh root@pve-prod-1
SSH_AUTHORIZED_KEYS_FILE=/root/jumpbox_authorized_keys.pub /root/proxmox-prod-node-bootstrap.sh
```

Run on the other production nodes with host-specific overrides only where needed:

```bash
# pve-prod-2 example
SSH_AUTHORIZED_KEYS_FILE=/root/jumpbox_authorized_keys.pub \
/root/proxmox-prod-node-bootstrap.sh

# pve-prod-3 example with optional storage preflight
SSH_AUTHORIZED_KEYS_FILE=/root/jumpbox_authorized_keys.pub \
REQUIRED_STORAGE_DEVICES='/dev/sdb /dev/nvme0n1' \
/root/proxmox-prod-node-bootstrap.sh
```

Optional registration of an existing LVM-thin pool is non-destructive. The VG/thin pool must already exist; the script refuses to wipe or format storage:

```bash
REGISTER_LVMTHIN_STORAGE=yes \
LVMTHIN_STORAGE_NAME=local-ssd \
LVMTHIN_VG=pve-ssd \
LVMTHIN_POOL=data \
/root/proxmox-prod-node-bootstrap.sh
```

**Env var overrides:**

```text
PVE_EXPECTED_MAJOR=9
PVE_EXPECTED_CODENAME=trixie
ALLOW_PVE_VERSION_MISMATCH=no          # set yes only after reviewing for another PVE release
CONFIGURE_APT=yes
INSTALL_PACKAGES=yes
CONFIGURE_DNS=yes
CONFIGURE_TIME=yes
CONFIGURE_SSH_KEYS=yes
CONFIGURE_SSH_BASELINE=yes
CONFIGURE_HOSTS=yes
CONFIGURE_SNIPPETS=yes
STORAGE_PREFLIGHT=yes
APT_PACKAGES='ca-certificates curl wget git vim tmux htop iotop iftop jq lsof ncdu chrony gdisk parted lvm2 smartmontools nvme-cli ethtool'
DNS_PRIMARY=172.16.0.2                  # internal Pi-hole resolver
DNS_SECONDARY=                         # optional fallback; blank default leaves dns2 unchanged
DNS_SEARCH=lab.hezebonica.ca
TIMEZONE=Etc/UTC
NTP_SERVERS=                         # optional, space-separated
SSH_USER=root
SSH_AUTHORIZED_KEYS_FILE=            # preferred; public keys only
SSH_AUTHORIZED_KEYS=                 # optional inline public keys; avoid shell history if possible
SSH_PERMIT_ROOT_LOGIN=prohibit-password
SSH_PASSWORD_AUTHENTICATION=no
SSH_ALLOW_KEYLESS_BASELINE=no
PVE_PROD_1_IP=192.168.227.3
PVE_PROD_1_HOST=pve-prod-1.lab.hezebonica.ca
PVE_PROD_2_IP=192.168.227.4
PVE_PROD_2_HOST=pve-prod-2.lab.hezebonica.ca
PVE_PROD_3_IP=192.168.227.5
PVE_PROD_3_HOST=pve-prod-3.lab.hezebonica.ca
PVE_HOSTS_EXTRA=                      # optional, newline-separated "IP fqdn short" entries
SNIPPETS_STORAGE=local
SUPPRESS_SUBSCRIPTION_NAG=yes
REQUIRED_STORAGE_DEVICES=             # optional, space-separated
REGISTER_LVMTHIN_STORAGE=no
LVMTHIN_STORAGE_NAME=
LVMTHIN_VG=
LVMTHIN_POOL=
LVMTHIN_CONTENT=images,rootdir
LVMTHIN_NODES=                        # defaults to hostname -s; limits storage.cfg entry to this node
```

If the node has no SSH keys yet, the script refuses to disable password authentication unless keys are supplied first or `SSH_PASSWORD_AUTHENTICATION=yes` is set for that run. On Proxmox nodes where `/root/.ssh/authorized_keys` is a symlink into `/etc/pve`, the script appends keys through the symlink but leaves ownership/mode unchanged because the pmxcfs mount does not support normal `chown`/`chmod`. The chrony service is only restarted when the managed sources file changes. The script does not print key material, token values, or secrets.

## `proxmox-setup.sh`

Run once on the Proxmox node (SSH as root, or Datacenter → node → Shell).

```bash
# Defaults match this deployment; override via env vars if needed
./proxmox-setup.sh
```

The token value is printed once when it's first created. Copy it immediately — re-running the script won't re-display it. If you lose it:

```bash
pveum user token remove terraform@pve main
./proxmox-setup.sh   # creates a new token, prints it once
```

**Env var overrides:**

```
ROLE_NAME=Terraform
USER_NAME=terraform@pve
TOKEN_NAME=main
STORAGE=local
DNS_PRIMARY=1.1.1.1
DNS_SECONDARY=8.8.8.8
```

After the script finishes, export the token on your workstation:

```bash
export TF_VAR_pve_api_token='terraform@pve!main=xxxxxxxx-...'
```

Then in `terraform/traefik-vm/`:

```bash
terraform init
terraform apply
```

## `proxmox-storage-setup.sh`

Run once on the Proxmox node (SSH as root, or Datacenter → node → Shell) ahead of provisioning the Talos cluster (DC-1). Idempotent — re-runs skip already-completed steps.

Two independent operations:

1. **Extend `local-lvm`** into the free tail of `/dev/sda`. The PVE installer only claimed ~238 GB of the 1 TB spindle; this script creates `/dev/sda4` from the unallocated space, adds it to the `pve` VG, and grows the `pve/data` thin pool. Non-destructive — only touches unallocated space.
2. **Convert `/dev/sdb`** from its existing Windows install into a fresh `local-ssd` LVM-thin pool. Dedicated fast tier for Talos system disks (scsi0) so etcd fsyncs don't sit on the spindle. **Destructive** — requires explicit confirmation.

```bash
# Dry run — extends local-lvm only; reports what would happen to /dev/sdb
./proxmox-storage-setup.sh

# Full run — also wipes /dev/sdb and creates local-ssd
CONFIRM_WIPE_SSD=yes ./proxmox-storage-setup.sh
```

**Env var overrides:**

```
HDD_DEVICE=/dev/sda
HDD_VG=pve
HDD_THINPOOL=data
SSD_DEVICE=/dev/sdb
SSD_VG=pve-ssd
SSD_THINPOOL=data
SSD_STORAGE_NAME=local-ssd
CONFIRM_WIPE_SSD=no
```

**Safety guards:** refuses to touch the HDD if `/dev/sda3` isn't the PV backing the expected VG; refuses to wipe the SSD if any partition is mounted or if the device already holds LVM PVs for any VG.

After the script finishes, `pvesm status` should show two thin-pool storages: `local-lvm` (~950 GB on the spindle) and `local-ssd` (~235 GB on the SSD).

## `traefik-setup.sh`

Run on the Traefik VM as the service user (e.g. `sam`). Safe to re-run — config files are overwritten each time and `docker compose up -d` reconciles.

```bash
export CF_DNS_API_TOKEN='<cloudflare token>'
export DASHBOARD_ADMIN_PASSWORD='<strong password>'

./traefik-setup.sh
```

**Env var overrides:**

```
LE_EMAIL=sam.ezebunandu@gmail.com
CERT_APEX=lab.hezebonica.ca
DASHBOARD_HOST=traefik.lab.hezebonica.ca
DASHBOARD_ADMIN_USER=admin
TRAEFIK_DIR=$HOME/traefik
TRAEFIK_IMAGE=traefik:v3.6.6
```

After the first successful run the wildcard LE cert is issued; subsequent runs reuse it from `~/traefik/letsencrypt/acme.json`.

The script tails the Traefik logs at the end. `Ctrl+C` stops the tail — the container keeps running.

### Directory-based `dynamic.d/`

`traefik-setup.sh` owns only `~/traefik/dynamic.d/00-base.yml` (dashboard basicauth middleware + shared `insecure-upstream` transport). Service routes belong in their own files under `dynamic.d/` — re-running `traefik-setup.sh` preserves them. Traefik's file provider watches the directory and hot-reloads on file add/remove/change.

Adding a service = drop a new file under `dynamic.d/` (or run one of the helper scripts below).

If the VM is still on the legacy single-file `~/traefik/dynamic.yml` layout, re-run `traefik-setup.sh` — it auto-migrates to `dynamic.d/99-legacy.yml` so manually-added routes are preserved. Trim the duplicated `dashboard-auth` middleware block from `99-legacy.yml` once after migration.

## `traefik-add-pve-prod-cluster.sh`

Run on the Traefik VM as the service user. Idempotent; re-running overwrites the file with the same content. Requires `dynamic.d/` to already exist.

```bash
./traefik-add-pve-prod-cluster.sh
```

**Env var overrides:**

```
PVE_PROD_1_IP=192.168.227.3
PVE_PROD_2_IP=192.168.227.4
PVE_PROD_3_IP=192.168.227.5
PVE_PROD_1_HOST=pve-prod-1.lab.hezebonica.ca
PVE_PROD_2_HOST=pve-prod-2.lab.hezebonica.ca
PVE_PROD_3_HOST=pve-prod-3.lab.hezebonica.ca
TRAEFIK_DIR=$HOME/traefik
```

No Traefik restart needed — the file provider hot-reloads within a few seconds.

## Production ArgoCD Traefik route

Production ArgoCD uses the canonical URL `https://argocd-prod.lab.hezebonica.ca`. Its route is tracked in `terraform/traefik-vm/dynamic.d/35-prod-k8s-argocd.yml` and forwards to the production MetalLB IP `192.168.227.100`.

Copy it to the Traefik VM from the repo root:

```bash
scp terraform/traefik-vm/dynamic.d/35-prod-k8s-argocd.yml \
  sam@192.168.57.8:~/traefik/dynamic.d/35-prod-k8s-argocd.yml
```

No Traefik restart needed — the file provider hot-reloads within a few seconds.

## `pihole-wildcard.sh`

Run on the host running the Pi-hole Docker container (e.g. the Firewalla).

```bash
./pihole-wildcard.sh lab.hezebonica.ca 192.168.57.8
# or
SUBDOMAIN=lab.hezebonica.ca TARGET_IP=192.168.57.8 ./pihole-wildcard.sh
```

Auto-detects the `/etc/dnsmasq.d` host mount. If the container uses a different name or a non-default config location:

```
CONTAINER_NAME=pihole-v6 CONFIG_DIR=/var/lib/pihole/dnsmasq.d ./pihole-wildcard.sh ...
```

## `traefik-backup.sh`

Run on the workstation. Pulls stateful Traefik config off the VM over SSH so we can rebuild the VM via Terraform without losing the wildcard LE cert or `dynamic.d/` route drift.

```bash
./traefik-backup.sh
# tarball + manifest land under ./backups/
```

Captures (skipping any that don't exist on the VM):

- `letsencrypt/acme.json` — LE wildcard cert + ACME account state
- `dynamic.d/` — route definitions beyond `00-base.yml`
- `.env` — dashboard htpasswd hash (regenerated runs use a different salt)
- `docker-compose.yml`, `traefik.yml` — for drift detection against rebuilt versions

**Env var overrides:**

```
TRAEFIK_HOST=192.168.57.8
TRAEFIK_USER=sam
TRAEFIK_DIR=traefik            # path relative to ~/
OUT_DIR=./backups
SSH_KEY=                       # path to private key; uses ssh-agent if unset
```

Every invocation produces a fresh timestamped artefact (`traefik-backup-<host>-<UTC-timestamp>.tar.gz`) — re-running doesn't clobber prior backups. The script verifies the tarball with `sha256sum -c` before exiting; a non-zero exit means the backup is not usable.

## Order for a full rebuild

```
1. scripts/proxmox-setup.sh           # on PVE node
2. terraform apply                    # from terraform/traefik-vm/ on workstation
3. scripts/pihole-wildcard.sh …       # on Pi-hole host
4. scripts/traefik-setup.sh           # on Traefik VM
```

Steps 2 and 3 can run in parallel once step 1 finishes.

For the DevOps cluster (M2), run `scripts/proxmox-storage-setup.sh` on the PVE node before `terraform apply` in `terraform/talos-cluster/`.

For fresh production Proxmox nodes, run `scripts/proxmox-prod-node-bootstrap.sh` immediately after the stock PVE 9.3 install and before any cluster-formation or Kubernetes provisioning work.
