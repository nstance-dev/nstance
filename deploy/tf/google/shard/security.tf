# Nstance <https://nstance.dev>
# Copyright The Nstance Authors
# SPDX-License-Identifier: Apache-2.0

# ============================================================================
# Server Firewall Rules
# ============================================================================

locals {
  # Include external server IPv6 addresses so servers can reach each other for election.
  # External addressing does not authorize inbound traffic from the internet.
  server_ipv6_sources = compact([var.network.vpc_cidr_ipv6, data.google_compute_subnetwork.server.external_ipv6_prefix])
}

# Health check endpoint (HTTP)
resource "google_compute_firewall" "server_health" {
  name    = "${local.name_prefix}-server-health-${var.shard}"
  network = var.network.vpc_id

  allow {
    protocol = "tcp"
    ports    = [local.health_port]
  }

  source_ranges = [var.network.vpc_cidr_ipv4]
  target_tags   = ["nstance-server-${var.shard}"]
}

resource "google_compute_firewall" "server_health_ipv6" {
  count = var.network.ipv6_enabled ? 1 : 0

  name    = "${local.name_prefix}-server-health-ipv6-${var.shard}"
  network = var.network.vpc_id

  allow {
    protocol = "tcp"
    ports    = [local.health_port]
  }

  source_ranges = local.server_ipv6_sources
  target_tags   = ["nstance-server-${var.shard}"]
}

# gRPC APIs (leader election, registration, operator, agent)
resource "google_compute_firewall" "server_grpc" {
  name    = "${local.name_prefix}-server-grpc-${var.shard}"
  network = var.network.vpc_id

  allow {
    protocol = "tcp"
    ports    = ["${local.election_port}-${local.agent_port}"]
  }

  source_ranges = [var.network.vpc_cidr_ipv4]
  target_tags   = ["nstance-server-${var.shard}"]
}

resource "google_compute_firewall" "server_grpc_ipv6" {
  count = var.network.ipv6_enabled ? 1 : 0

  name    = "${local.name_prefix}-server-grpc-ipv6-${var.shard}"
  network = var.network.vpc_id

  allow {
    protocol = "tcp"
    ports    = ["${local.election_port}-${local.agent_port}"]
  }

  source_ranges = local.server_ipv6_sources
  target_tags   = ["nstance-server-${var.shard}"]
}

# ============================================================================
# IAP SSH Access
# ============================================================================

# Allow SSH from IAP tunnel range only (when IAP is enabled)
resource "google_compute_firewall" "iap_ssh" {
  count = var.enable_iap ? 1 : 0

  name    = "${local.name_prefix}-iap-ssh-${var.shard}"
  network = var.network.vpc_id

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }

  # IAP's TCP forwarding uses this IP range
  source_ranges = ["35.235.240.0/20"]
  target_tags   = ["nstance-server-${var.shard}", "nstance-agent-${var.shard}"]
}

# Allow direct IAP tunneling to the private operator API.
resource "google_compute_firewall" "iap_operator" {
  count = var.enable_iap ? 1 : 0

  name    = "${local.name_prefix}-iap-operator-${var.shard}"
  network = var.network.vpc_id

  allow {
    protocol = "tcp"
    ports    = [local.operator_port]
  }

  source_ranges = ["35.235.240.0/20"]
  target_tags   = ["nstance-server-${var.shard}"]
}

# ============================================================================
# Internal Communication
# ============================================================================

# Allow all internal communication within the VPC
resource "google_compute_firewall" "internal" {
  name    = "${local.name_prefix}-internal-${var.shard}"
  network = var.network.vpc_id

  allow {
    protocol = "tcp"
  }

  allow {
    protocol = "udp"
  }

  allow {
    protocol = "icmp"
  }

  source_ranges = [var.network.vpc_cidr_ipv4]
}

resource "google_compute_firewall" "internal_ipv6" {
  count = var.network.ipv6_enabled ? 1 : 0

  name    = "${local.name_prefix}-internal-ipv6-${var.shard}"
  network = var.network.vpc_id

  allow {
    protocol = "tcp"
  }

  allow {
    protocol = "udp"
  }

  allow {
    protocol = "58"
  }

  source_ranges = local.server_ipv6_sources
}
