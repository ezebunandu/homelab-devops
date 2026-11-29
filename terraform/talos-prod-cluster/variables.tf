variable "pve_endpoint" {
  type        = string
  default     = "https://192.168.227.3:8006/"
  description = "Production PVE API endpoint. Defaults to pve-prod-1."
}

variable "pve_api_token" {
  type        = string
  description = "Full production Proxmox API token. Pass via TF_VAR_pve_api_token rather than a tfvars file."
  sensitive   = true
}

variable "pve_insecure_tls" {
  type        = bool
  default     = true
  description = "Allow the Proxmox provider to connect to the production cluster's self-signed TLS endpoint."
}

variable "cluster_name" {
  type        = string
  default     = "prod"
  description = "Production Talos / Kubernetes cluster name. Used in kubeconfig context name."
}

variable "cluster_vip" {
  type        = string
  default     = "192.168.227.30"
  description = "Floating VIP for the production Kubernetes API server (Talos native L2 VIP)."
}

variable "cluster_endpoint" {
  type        = string
  default     = "https://192.168.227.30:6443"
  description = "Production Kubernetes API server endpoint. Points at the Talos VIP."
}

variable "gateway" {
  type        = string
  default     = "192.168.227.1"
  description = "Default gateway for production Talos nodes."
}

variable "talos_physical_subnet" {
  type        = string
  default     = "192.168.227.0/24"
  description = "Production LAN subnet to pin kubelet node IPs and etcd advertised peer URLs to."
}

variable "talos_version" {
  type        = string
  default     = "v1.12.6"
  description = "Talos release tag. Determines the Image Factory artifact URL and machine config schema."
}

variable "kubernetes_version" {
  type        = string
  default     = "v1.35.2"
  description = "Kubernetes version to install. Must be supported by the chosen Talos version."
}

variable "bootstrap_node_name" {
  type        = string
  default     = "talos-prod-01"
  description = "Node name used for the one-time etcd bootstrap and initial kubeconfig retrieval."
}

variable "vm_bridge" {
  type        = string
  default     = "vmbr0"
  description = "Production Proxmox bridge used by Talos VM NICs."
}

variable "hosts" {
  type = map(object({
    image_datastore = string
    os_pool         = string
    data_pool       = string
  }))
  default = {
    pve-prod-1 = { image_datastore = "local", os_pool = "local-lvm", data_pool = "local-lvm" }
    pve-prod-2 = { image_datastore = "local", os_pool = "local-lvm", data_pool = "local-lvm" }
    pve-prod-3 = { image_datastore = "local", os_pool = "local-lvm", data_pool = "local-lvm" }
  }
  description = "Production Proxmox host storage pools. image_datastore must support ISO content; OS/data pools are node-local VM disk storage."
}

variable "nodes" {
  type = map(object({
    ip             = string
    mac            = string
    host           = string
    machine_type   = string
    vcpu           = number
    mem            = number
    os_disk_size   = number
    data_disk_size = number
    os_pool        = optional(string)
    data_pool      = optional(string)
  }))
  default = {
    talos-prod-01 = {
      ip             = "192.168.227.20"
      mac            = "BC:24:11:27:20:01"
      host           = "pve-prod-1"
      machine_type   = "controlplane"
      vcpu           = 4
      mem            = 12288
      os_disk_size   = 40
      data_disk_size = 80
    }
    talos-prod-02 = {
      ip             = "192.168.227.21"
      mac            = "BC:24:11:27:20:02"
      host           = "pve-prod-2"
      machine_type   = "controlplane"
      vcpu           = 2
      mem            = 6144
      os_disk_size   = 40
      data_disk_size = 50
    }
    talos-prod-03 = {
      ip             = "192.168.227.22"
      mac            = "BC:24:11:27:20:03"
      host           = "pve-prod-3"
      machine_type   = "controlplane"
      vcpu           = 4
      mem            = 12288
      os_disk_size   = 40
      data_disk_size = 100
    }
    talos-prod-04 = {
      ip             = "192.168.227.23"
      mac            = "BC:24:11:27:20:04"
      host           = "pve-prod-1"
      machine_type   = "worker"
      vcpu           = 10
      mem            = 81920
      os_disk_size   = 40
      data_disk_size = 200
    }
    talos-prod-05 = {
      ip             = "192.168.227.24"
      mac            = "BC:24:11:27:20:05"
      host           = "pve-prod-1"
      machine_type   = "worker"
      vcpu           = 10
      mem            = 81920
      os_disk_size   = 40
      data_disk_size = 200
    }
    talos-prod-06 = {
      ip             = "192.168.227.25"
      mac            = "BC:24:11:27:20:06"
      host           = "pve-prod-3"
      machine_type   = "worker"
      vcpu           = 4
      mem            = 24576
      os_disk_size   = 40
      data_disk_size = 300
    }
  }
  description = "Production Talos node topology. Memory is MiB; disk sizes are GiB."

  validation {
    condition     = alltrue([for node in var.nodes : contains(["controlplane", "worker"], node.machine_type)])
    error_message = "Each node.machine_type must be either controlplane or worker."
  }
}
