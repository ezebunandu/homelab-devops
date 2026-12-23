# talos-prod-cluster

Terraform root for the production Talos Linux Kubernetes cluster on the production Proxmox cluster.

This environment is intentionally separate from `terraform/talos-cluster/` so production plans cannot accidentally target the DevOps Proxmox nodes, `192.168.57.0/24`, or DevOps cluster credentials.

## Safety boundary

This module targets live production infrastructure.

- Safe agent/default work: edit Terraform/docs, run `terraform fmt`, `terraform validate`, and produce a `terraform plan` for review.
- Do **not** run `terraform apply`, bootstrap etcd, reboot nodes, wipe disks, or perform maintenance unless the maintainer explicitly approves that live action.
- Expected blast radius of an approved first apply: create six production Talos VMs, stage the Talos boot image on all three production Proxmox hosts, generate Talos/Kubernetes credentials in local Terraform state, and bootstrap a new production Kubernetes control plane.

## Production topology

| Talos node | Proxmox host | Role | vCPU | RAM | OS disk | Longhorn/data disk | IP | MAC |
|---|---|---|---:|---:|---:|---:|---|---|
| `talos-prod-01` | `pve-prod-1` | control plane | 4 | 12 GiB | 40 GiB | 80 GiB | `192.168.227.20` | `BC:24:11:27:20:01` |
| `talos-prod-02` | `pve-prod-2` | control plane | 2 | 6 GiB | 40 GiB | 50 GiB | `192.168.227.21` | `BC:24:11:27:20:02` |
| `talos-prod-03` | `pve-prod-3` | control plane | 4 | 12 GiB | 40 GiB | 100 GiB | `192.168.227.22` | `BC:24:11:27:20:03` |
| `talos-prod-04` | `pve-prod-1` | worker | 10 | 80 GiB | 40 GiB | 200 GiB | `192.168.227.23` | `BC:24:11:27:20:04` |
| `talos-prod-05` | `pve-prod-1` | worker | 10 | 80 GiB | 40 GiB | 200 GiB | `192.168.227.24` | `BC:24:11:27:20:05` |
| `talos-prod-06` | `pve-prod-3` | worker | 4 | 24 GiB | 40 GiB | 300 GiB | `192.168.227.25` | `BC:24:11:27:20:06` |

Design intent:

- 3 control-plane nodes, one per physical production Proxmox host.
- 2 oversized workers on `pve-prod-1`.
- 1 moderate survivability worker on `pve-prod-3`.
- No initial worker on `pve-prod-2`, which is kept light because it has limited RAM.
- Talos native API VIP: `192.168.227.30`.
- Static node IPs with pinned MACs for DHCP/firewall inventory consistency.
- Node-local Proxmox storage only; no Ceph, shared Proxmox storage, or Proxmox VM HA.

Before apply, verify these IPs and MACs do not collide with Firewalla/DHCP reservations or existing hosts.

## Talos image staging

This module uses the Talos Image Factory and stages the selected disk image on every production Proxmox host with `proxmox_virtual_environment_download_file`.

The schematic includes:

| Extension | Purpose |
|---|---|
| `siderolabs/qemu-guest-agent` | Proxmox IP reporting and graceful shutdown |
| `siderolabs/iscsi-tools` | `iscsid` support required by Longhorn |
| `siderolabs/util-linux-tools` | `nsenter` and related host utilities required by Longhorn system pods |

This explicitly addresses the prior image-staging issue tracked in #7: a fresh or rebuilt production Proxmox node should not require an undocumented manual `scp` before Terraform can create Talos VMs.

If the Proxmox provider download resource still fails in this network path, use the idempotent fallback script and keep the failure documented in the issue/PR:

```bash
./download-talos-image.sh pve-prod-1
./download-talos-image.sh pve-prod-2
./download-talos-image.sh pve-prod-3
```

The fallback script must stay in sync with `talos_version` and the schematic extension list.

## Pre-flight

1. Confirm production Proxmox node names and API endpoint:

   ```text
   pve-prod-1: 192.168.227.3
   pve-prod-2: 192.168.227.4
   pve-prod-3: 192.168.227.5
   ```

2. Register/verify the six MAC/IP reservations from the topology table in Firewalla or the authoritative DHCP/IPAM source.
3. Ensure the production Proxmox API token is available without writing it to git:

   ```bash
   export TF_VAR_pve_api_token="$(vault kv get -field=PVE_API_TOKEN secret/platform/proxmox/prod)"
   ```

4. Load the SSH key used by the Proxmox provider for disk operations:

   ```bash
   eval "$(ssh-agent)"
   ssh-add ~/.ssh/id_ed25519
   ```

5. If changing defaults, copy `terraform.tfvars.example` to `terraform.tfvars` and edit locally. `terraform.tfvars` is ignored.

## Plan-only validation

Run from this directory:

```bash
terraform init
terraform fmt
terraform validate
terraform plan
```

Review the plan before any apply. The expected first plan should create:

- 3 Talos image-staging resources, one per production Proxmox host;
- 6 Proxmox VMs;
- Talos machine secrets/configuration resources;
- one Talos bootstrap resource and one kubeconfig retrieval resource.

## Approved live apply flow

Only run this section after explicit human approval.

```bash
terraform apply
bash post-apply.sh
```

`post-apply.sh` writes local `./kubeconfig` and `./talosconfig` files with `0600`-style permissions, points kubeconfig at `talos-prod-01` for initial bootstrap checks, installs Cilium with kube-proxy replacement, and waits for all nodes to become Ready.

## Production ArgoCD route

After `bootstrap-addons.sh` installs production ArgoCD, expose the UI through the edge Traefik VM at the canonical URL:

```text
https://argocd-prod.lab.hezebonica.ca
```

The route config is tracked at `terraform/traefik-vm/dynamic.d/35-prod-k8s-argocd.yml` and forwards to the production ArgoCD MetalLB service IP `192.168.227.100` over plain HTTP. This matches the Helm install setting `configs.params.server.insecure=true`: Traefik terminates HTTPS at the edge with the existing `*.lab.hezebonica.ca` wildcard certificate.

Copy the route to the Traefik VM from the repo root:

```bash
scp terraform/traefik-vm/dynamic.d/35-prod-k8s-argocd.yml \
  sam@192.168.57.8:~/traefik/dynamic.d/35-prod-k8s-argocd.yml
```

Traefik's file provider hot-reloads `dynamic.d/`; no container restart is expected.

Validate from a LAN client:

```bash
dig +short argocd-prod.lab.hezebonica.ca   # expect the Traefik VM IP, 192.168.57.8
curl -I https://argocd-prod.lab.hezebonica.ca
```

If DNS/TLS works but the route returns a gateway error, validate the Traefik VM can reach the production MetalLB IP:

```bash
ssh sam@192.168.57.8 'curl -I http://192.168.227.100'
```

A failure there points to routing/firewall reachability between the Traefik VM network and the production LAN, not to the Traefik route file.

## Credentials and state handling

Terraform state contains Talos machine secrets, Kubernetes client material, and other generated credentials. Treat state files and generated configs as secrets.

- Do not commit `terraform.tfstate`, `terraform.tfvars`, `kubeconfig`, or `talosconfig`.
- Store generated `kubeconfig` and `talosconfig` in the operator's secure local credential store or an approved secret manager.
- Back up Terraform state securely before making destructive changes.

## Out of scope

- Ceph.
- Shared Proxmox storage.
- Proxmox VM HA.
- Initial worker capacity on `pve-prod-2`.
- GPU worker capacity; tracked separately in #25.
- Talos OS upgrades for existing clusters.
