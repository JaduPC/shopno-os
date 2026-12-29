# Self-hosted ISO-builder runner VM. One VM per terraform workspace,
# workspace named after var.name, so a canary and the production
# runner never share state or resource names. Run it through
# create-runner.sh, which sizes the VM from the host (see README.md).
#
# Provider schema note: 0.9.x is attribute-style (os/devices maps,
# memory in KiB, capacity in bytes) per upstream v0.9.9 examples and
# docs, not the pre-0.9 nested-block style.

terraform {
  required_version = ">= 1.5"

  required_providers {
    libvirt = {
      source  = "dmacvicar/libvirt"
      version = "~> 0.9"
    }
  }
}

provider "libvirt" {
  uri = "qemu:///system"
}

locals {
  # Pinned live-build + keyring floor (ADR-011). build-iso.yml reads
  # the same file and checks the runner against it.
  toolchain = jsondecode(file("${path.module}/toolchain.json"))

  # Everything cloud-init.yaml needs except the token.
  seed_vars = {
    runner_name        = var.name
    runner_labels      = join(",", var.runner_labels)
    live_build_version = local.toolchain.live_build.version
    live_build_url     = local.toolchain.live_build.url
    live_build_sha256  = local.toolchain.live_build.sha256
  }

  # cloud-init runs once per instance-id. Deriving it from the seed
  # (template + non-secret inputs) means any seed change gets a new id
  # and runs, instead of relying on a hand-bumped counter. The token is
  # left out: it changes every apply and is not a config change.
  instance_id = "${var.name}-${substr(sha256(join("\n", [
    file("${path.module}/cloud-init.yaml"),
    jsonencode(local.seed_vars),
  ])), 0, 12)}"
}

# Stock Debian trixie cloud image. Never written to directly: the boot
# disk below overlays it, so destroy/apply re-clones from a clean base.
# Per-VM name, so two runners never fight over one base volume.
resource "libvirt_volume" "base" {
  name = "${var.name}-base-debian-13-genericcloud-amd64.qcow2"
  pool = var.storage_pool

  target = {
    format = {
      type = "qcow2"
    }
  }

  create = {
    content = {
      url = var.image_url
    }
  }
}

resource "libvirt_volume" "runner" {
  name     = "${var.name}.qcow2"
  pool     = var.storage_pool
  capacity = var.disk_gib * 1073741824

  target = {
    format = {
      type = "qcow2"
    }
  }

  backing_store = {
    path = libvirt_volume.base.path
    format = {
      type = "qcow2"
    }
  }
}

# Cloud-init seed: rendered from cloud-init.yaml with the token from
# TF_VAR_github_token, so the secret never touches git. Follows the
# upstream pattern (cloudinit disk -> iso volume -> cdrom).
resource "libvirt_cloudinit_disk" "runner" {
  name = "${var.name}-cloudinit"
  user_data = templatefile("${path.module}/cloud-init.yaml",
  merge(local.seed_vars, { github_token = var.github_token }))

  meta_data = <<-EOT
    instance-id: ${local.instance_id}
    local-hostname: ${var.name}
  EOT

  network_config = <<-EOT
    version: 2
    ethernets:
      id0:
        match:
          # Kernel driver name, not the virtio model string.
          driver: virtio_net
        dhcp4: true
  EOT
}

resource "libvirt_volume" "cloudinit" {
  name = "${var.name}-cloudinit.iso"
  pool = var.storage_pool

  # No target.format: the provider auto-detects the seed as iso
  # (forcing qcow2 made the seed unreadable; forcing raw trips a
  # provider read-back bug). Guest cdrom reads the ISO directly.

  create = {
    content = {
      url = libvirt_cloudinit_disk.runner.path
    }
  }
}

# Memory is KiB in the 0.9 schema.
resource "libvirt_domain" "runner" {
  name   = var.name
  vcpu   = var.vcpu
  memory = var.memory_gib * 1048576
  type   = "kvm"

  # Unconfined, matching this host's established pattern (existing
  # domains carry no seclabel): virt-aa-helper emits no .files list
  # for this layout, so confinement denies every disk open quietly.
  sec_label = [
    {
      type = "none"
    }
  ]

  # host-passthrough: the guest keeps the host CPU's svm/vmx flag, so
  # nested KVM works. Without it the domain defaults to qemu64 and
  # the kvm label is a lie (boot gate would fall back to TCG).
  cpu = {
    mode = "host-passthrough"
  }

  os = {
    type         = "hvm"
    type_arch    = "x86_64"
    type_machine = "q35"
  }

  devices = {
    disks = [
      {
        source = {
          volume = {
            pool   = libvirt_volume.runner.pool
            volume = libvirt_volume.runner.name
          }
        }
        target = {
          bus = "virtio"
          dev = "vda"
        }
        driver = {
          type = "qcow2"
        }
      },
      # Cloud-init seed disk (auto-detected, no driver stanza).
      {
        device = "cdrom"
        source = {
          volume = {
            pool   = libvirt_volume.cloudinit.pool
            volume = libvirt_volume.cloudinit.name
          }
        }
        target = {
          bus = "sata"
          dev = "sda"
        }
      }
    ]

    # The network is shared and lives outside terraform (network.xml),
    # so destroying this VM never takes it from another runner.
    interfaces = [
      {
        type  = "network"
        model = { type = "virtio" }
        source = {
          network = {
            network = var.network_name
          }
        }
      }
    ]

    graphics = [
      {
        vnc = {
          auto_port = true
          listen    = "127.0.0.1"
        }
      }
    ]

    # Guest-agent channel: full guest diagnostics (file reads, exec)
    # without SSH — the T3 outages proved SSH alone is not enough.
    channels = [
      {
        # No explicit socket path: libvirt auto-allocates it.
        # (A hardcoded path fails start when the dir is absent.)
        source = { unix = {} }
        target = {
          virt_io = {
            name = "org.qemu.guest_agent.0"
          }
        }
      }
    ]
  }

  running = true
}

output "vm_name" {
  value = libvirt_domain.runner.name
}

output "runner_labels" {
  value = join(",", var.runner_labels)
}

output "ssh" {
  value = "virsh --connect qemu:///system domifaddr ${var.name}  # then: ssh builder@<ip>"
}
