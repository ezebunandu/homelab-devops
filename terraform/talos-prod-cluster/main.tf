resource "proxmox_virtual_environment_download_file" "talos_image" {
  for_each = var.hosts

  content_type            = "iso"
  datastore_id            = each.value.image_datastore
  node_name               = each.key
  url                     = data.talos_image_factory_urls.this.urls.disk_image
  file_name               = "talos-${talos_image_factory_schematic.this.id}-${var.talos_version}.img"
  decompression_algorithm = "zst"
}

resource "proxmox_virtual_environment_vm" "talos" {
  for_each = var.nodes

  name      = each.key
  node_name = each.value.host
  tags      = ["homelab", "talos", "terraform", "k8s", "production"]

  machine       = "q35"
  scsi_hardware = "virtio-scsi-pci"
  bios          = "seabios"

  agent {
    enabled = true
  }

  cpu {
    cores = each.value.vcpu
    type  = "host"
  }

  memory {
    dedicated = each.value.mem
  }

  # scsi0 — Talos system disk. The boot image is staged onto each production
  # PVE host with proxmox_virtual_environment_download_file before VM creation.
  disk {
    datastore_id = coalesce(each.value.os_pool, var.hosts[each.value.host].os_pool)
    file_id      = proxmox_virtual_environment_download_file.talos_image[each.value.host].id
    interface    = "scsi0"
    size         = each.value.os_disk_size
    discard      = "on"
    ssd          = true
  }

  # scsi1 — node-local data disk mounted by Talos at /var/lib/longhorn.
  disk {
    datastore_id = coalesce(each.value.data_pool, var.hosts[each.value.host].data_pool)
    file_format  = "raw"
    interface    = "scsi1"
    size         = each.value.data_disk_size
    discard      = "on"
  }

  boot_order = ["scsi0"]

  network_device {
    bridge      = var.vm_bridge
    model       = "virtio"
    mac_address = each.value.mac
  }

  operating_system {
    type = "l26"
  }

  # The file_id (boot image) is ignored after initial creation — node OS upgrades
  # should be done with `talosctl upgrade`, not by replacing VM disks in Terraform.
  lifecycle {
    ignore_changes = [disk[0].file_id]
  }
}
