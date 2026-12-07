# Nstance <https://nstance.dev>
# Copyright The Nstance Authors
# SPDX-License-Identifier: Apache-2.0

# ============================================================================
# Server Leader IP (Reserved internal IPv4 address or IPv6 range)
# ============================================================================

resource "google_compute_address" "server_leader" {
  name         = "${local.name_prefix}-server-leader-ip-${var.shard}"
  subnetwork   = try(local.filtered_subnets[var.server_leader_subnet][0], "")
  address_type = "INTERNAL"
  ip_version   = var.network.ipv6_enabled ? "IPV6" : "IPV4"
  purpose      = var.network.ipv6_enabled ? "GCE_ENDPOINT" : null
  region       = local.region

  depends_on = [terraform_data.validate_server_subnet]

  lifecycle {
    precondition {
      condition = (
        length(try(local.filtered_subnets[var.server_leader_subnet], [])) > 0 &&
        try(local.filtered_subnets[var.server_leader_subnet][0], "") != local.server_subnet_id
      )
      error_message = "Google leader Dynamic NICs require a separate server_leader_subnet role in network.subnets."
    }
  }
}

data "google_compute_subnetwork" "leader" {
  count   = var.network.ipv6_enabled ? 0 : 1
  name    = basename(google_compute_address.server_leader.subnetwork)
  project = local.project_id
  region  = local.region
}

# ============================================================================
# Server Image (Debian)
# ============================================================================

data "google_compute_image" "debian_amd64" {
  family  = "debian-13"
  project = "debian-cloud"
}

data "google_compute_image" "debian_arm64" {
  family  = "debian-13-arm64"
  project = "debian-cloud"
}

# ============================================================================
# Server Userdata
# ============================================================================

locals {
  server_image = local.server_arch == "arm64" ? data.google_compute_image.debian_arm64.self_link : data.google_compute_image.debian_amd64.self_link

  default_server_userdata = templatefile("${path.module}/templates/server-userdata.sh.tpl", {
    nstance_version     = local.nstance_version
    github_repo         = local.github_repo
    binary_url          = var.nstance_server_binary_url
    provider            = "google"
    storage             = "gcs"
    aws_region          = ""
    google_project      = local.project_id
    bucket              = var.cluster.bucket
    shard               = var.shard
    enable_ssm          = false
    leader_ipv6         = var.network.ipv6_enabled ? google_compute_address.server_leader.address : ""
    leader_ipv4         = var.network.ipv6_enabled ? "" : google_compute_address.server_leader.address
    leader_ipv4_gateway = var.network.ipv6_enabled ? "" : data.google_compute_subnetwork.leader[0].gateway_address
  })
  server_userdata = coalesce(var.server_userdata, local.default_server_userdata)
}

# ============================================================================
# Server Instance Template
# ============================================================================

data "google_compute_subnetwork" "server" {
  name    = basename(local.server_subnet_id)
  project = local.project_id
  region  = local.region
}

resource "google_compute_instance_template" "server" {
  name_prefix  = "${local.name_prefix}-server-${var.shard}-"
  machine_type = var.server_machine_type
  region       = local.region

  disk {
    source_image = local.server_image
    auto_delete  = true
    boot         = true
    disk_size_gb = 20
    disk_type    = "pd-balanced"
  }

  # Each server keeps its own address for election and cloud access.
  # Only the separate leader NIC moves during failover.
  network_interface {
    subnetwork = local.server_subnet_id
    stack_type = var.network.ipv6_enabled ? (var.network.ipv4_enabled ? "IPV4_IPV6" : "IPV6_ONLY") : "IPV4_ONLY"

    dynamic "access_config" {
      for_each = var.network.ipv4_enabled && var.network.nat_mode == "nstance" ? [1] : []
      content {
        network_tier = "PREMIUM"
      }
    }

    dynamic "ipv6_access_config" {
      for_each = !var.network.ipv4_enabled && var.network.ipv6_enabled && var.network.nat_mode != "provider" ? [1] : []
      content {
        network_tier = "PREMIUM"
      }
    }
  }

  service_account {
    email  = var.account.server_iam_role_arn
    scopes = ["cloud-platform"]
  }

  metadata = merge(
    {
      startup-script = local.server_userdata
    },
    var.enable_os_login ? {
      enable-oslogin         = "TRUE"
      block-project-ssh-keys = "TRUE"
    } : {},
    length(var.ssh_keys) > 0 ? {
      ssh-keys = join("\n", var.ssh_keys)
    } : {}
  )

  tags = concat(["nstance-server-${var.shard}"], local.load_balancer_server_tags)

  labels = local.common_tags

  lifecycle {
    create_before_destroy = true
    precondition {
      condition = (
        var.network.ipv4_enabled || !var.network.ipv6_enabled || var.network.nat_mode == "provider" ||
        data.google_compute_subnetwork.server.ipv6_access_type == "EXTERNAL"
      )
      error_message = "IPv6-only Nstance servers without provider NAT require an EXTERNAL IPv6 server subnet for independent bootstrap egress."
    }
  }
}

# ============================================================================
# Server Managed Instance Group
# ============================================================================

resource "google_compute_instance_group_manager" "server" {
  name               = "${local.name_prefix}-server-mig-${var.shard}"
  base_instance_name = "${local.name_prefix}-server-${var.shard}"
  zone               = var.zone
  target_size        = var.server_count

  version {
    instance_template = google_compute_instance_template.server.id
  }

  update_policy {
    type                           = "PROACTIVE"
    minimal_action                 = "REPLACE"
    most_disruptive_allowed_action = "REPLACE"
    max_surge_fixed                = 1
    max_unavailable_fixed          = 0
  }

  depends_on = [
    google_storage_bucket_object.shard_config
  ]
}
