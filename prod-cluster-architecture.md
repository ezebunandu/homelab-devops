# Production cluster architecture and status

This document records the live production cluster topology and the remaining bring-up work after the initial Talos bootstrap.

## Current status

As of the first successful Talos post-apply run:

- Production Proxmox is a 3-node cluster on the `192.168.227.0/24` production subnet.
- Production Talos/Kubernetes has been provisioned from `terraform/talos-prod-cluster/`.
- `terraform/talos-prod-cluster/post-apply.sh` completed successfully, including Cilium installation and node readiness checks.
- The Talos provisioning ticket is closed in #16.
- Baseline platform add-ons and integrations remain open in #17, #18, #19, #20, and #21.

Sensitive generated material from the Talos apply, including Terraform state, `kubeconfig`, and `talosconfig`, must remain outside git and be stored as operator credentials.

## Physical production nodes

| Node | IP | Role |
|---|---:|---|
| `pve-prod-1` | `192.168.227.3` | Dell R730; primary CPU/RAM capacity and main Kubernetes worker host |
| `pve-prod-2` | `192.168.227.4` | Small node; Proxmox quorum plus Kubernetes control-plane failure domain only |
| `pve-prod-3` | `192.168.227.5` | Desktop/tower; Proxmox quorum, Kubernetes control-plane failure domain, and one reduced-capacity survivability worker |

Production was installed from the Proxmox VE 9.3 ISO line. The post-install baseline script is documented in `scripts/README.md` and implemented by `scripts/proxmox-prod-node-bootstrap.sh`.

## Kubernetes topology

The live production Talos topology is managed in `terraform/talos-prod-cluster/`.

| Talos node | Proxmox host | Role | vCPU | RAM | OS disk | Data disk | IP |
|---|---|---|---:|---:|---:|---:|---|
| `talos-prod-01` | `pve-prod-1` | control plane | 4 | 12 GiB | 40 GiB | 80 GiB | `192.168.227.20` |
| `talos-prod-02` | `pve-prod-2` | control plane | 2 | 6 GiB | 40 GiB | 50 GiB | `192.168.227.21` |
| `talos-prod-03` | `pve-prod-3` | control plane | 4 | 12 GiB | 40 GiB | 100 GiB | `192.168.227.22` |
| `talos-prod-04` | `pve-prod-1` | worker | 10 | 80 GiB | 40 GiB | 200 GiB | `192.168.227.23` |
| `talos-prod-05` | `pve-prod-1` | worker | 10 | 80 GiB | 40 GiB | 200 GiB | `192.168.227.24` |
| `talos-prod-06` | `pve-prod-3` | worker | 4 | 24 GiB | 40 GiB | 300 GiB | `192.168.227.25` |

Other fixed addresses:

| Purpose | Address |
|---|---:|
| Production LAN gateway | `192.168.227.1` |
| Talos/Kubernetes API VIP | `192.168.227.30` |
| Proposed production MetalLB pool | `192.168.227.100-192.168.227.120` |
| Proposed production ArgoCD LoadBalancer IP | `192.168.227.100` |

The original production plan kept all workers on the R730. That was superseded during #16 by the current 6-node shape, which adds `talos-prod-06` on `pve-prod-3` for reduced-capacity survivability if `pve-prod-1` is unavailable.

## Storage and HA boundary

The first production build intentionally avoids Ceph, shared Proxmox storage, and Proxmox VM HA.

- Proxmox VM disks are node-local.
- Talos data disks are mounted at `/var/lib/longhorn` for the selected Kubernetes storage layer.
- Kubernetes control-plane HA is provided by three Talos control-plane VMs spread across three Proxmox hosts.
- Workload capacity is intentionally asymmetric: `pve-prod-1` carries most production capacity, while `talos-prod-06` provides reduced worker capacity on `pve-prod-3`.
- Stateful workloads are not considered production-critical until their backup/restore or app-level replication model is documented and tested.

## Bootstrap flow

Completed:

1. Install stock Proxmox VE 9.3 on `pve-prod-1`, `pve-prod-2`, and `pve-prod-3`.
2. Run `scripts/proxmox-prod-node-bootstrap.sh` on each node.
3. Form the production Proxmox cluster with `scripts/create-proxmox-prod-cluster.sh`.
4. Validate the Proxmox cluster with `scripts/validate-proxmox-prod-cluster.sh`.
5. Store/use the production Proxmox Terraform token without committing it.
6. Apply `terraform/talos-prod-cluster/` after human approval.
7. Run `terraform/talos-prod-cluster/post-apply.sh` to write local operator configs, install Cilium, and verify node readiness.

Next:

1. Bootstrap production add-ons from #17:
   - MetalLB using the production service IP pool.
   - Longhorn or the selected node-local StorageClass implementation.
   - External Secrets Operator.
   - ArgoCD.
2. Configure Harbor and Vault integration from #18.
3. Deploy a GitOps smoke workload from #21.
4. Add internal DNS/Traefik routes from #20.
5. Add production Proxmox and Kubernetes observability from #19.

## Operational notes

- Treat `terraform/talos-prod-cluster/terraform.tfstate`, `kubeconfig`, `talosconfig`, and plan files as sensitive.
- Do not run future Terraform applies, node reboots, disk wipes, or destructive maintenance without explicit approval.
- Prefer one-node-at-a-time changes for Proxmox or Talos maintenance.
- The Talos API VIP should be the long-term Kubernetes API endpoint, but direct bootstrap-node access may be used during initial bring-up if LAN ARP behavior around the VIP needs validation.

## Open questions / follow-ups

- Confirm the production MetalLB range `192.168.227.100-192.168.227.120` is excluded from DHCP and has no live conflicts before installing MetalLB.
- Decide whether production Longhorn should use the same default behavior as DevOps or have production-specific StorageClasses from day one.
- Configure Vault Kubernetes auth for the production cluster.
- Create a dedicated production Harbor pull credential and document rotation.
- Decide production service hostname conventions before adding Traefik routes.
- Add production-specific observability labels and alerts.
- Plan the optional bare-metal GPU worker separately in #25.
