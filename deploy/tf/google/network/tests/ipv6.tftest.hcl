# Nstance <https://nstance.dev>
# Copyright The Nstance Authors
# SPDX-License-Identifier: Apache-2.0

mock_provider "google" {}

variables {
  project_id   = "ipv6-test"
  region       = "us-central1"
  cluster      = { id = "ipv6-test", name_prefix = "ipv6-test", shards = ["us-central1-a"], secrets_provider = "google-secret-manager" }
  ipv4_enabled = false
  ipv6_enabled = true
  nat_mode     = "provider"
  subnets = {
    public         = { us-central1-a = [{ ipv4_cidr = "10.0.0.0/24", ipv6_cidr = "fd00::/64", public = true, nat_gateway = true }] }
    nstance-server = { us-central1-a = [{ ipv4_cidr = "10.0.1.0/24", ipv6_cidr = "fd00:0:0:1::/64" }] }
    workers        = { us-central1-a = [{ ipv4_cidr = "10.0.2.0/24", ipv6_cidr = "fd00:0:0:2::/64", nat_subnet = "public" }] }
  }
}

run "ipv6_servers_and_workloads" {
  assert {
    condition = (
      google_compute_subnetwork.managed["workers/us-central1-a/0"].stack_type == "IPV6_ONLY" &&
      google_compute_subnetwork.managed["nstance-server/us-central1-a/0"].stack_type == "IPV6_ONLY" &&
      google_compute_subnetwork.managed["public/us-central1-a/0"].ip_cidr_range == "10.0.0.0/24"
    )
    error_message = "Only NAT infrastructure needs to retain IPv4; servers and workloads can be IPv6-only."
  }
  assert {
    condition = (
      length(google_compute_router_nat.main[0].subnetwork) == 0 &&
      toset([for subnet in google_compute_router_nat.main[0].nat64_subnetwork : subnet.name]) == toset([
        google_compute_subnetwork.managed["nstance-server/us-central1-a/0"].name,
        google_compute_subnetwork.managed["workers/us-central1-a/0"].name,
      ]) &&
      length(google_dns_policy.dns64) == 1
    )
    error_message = "Cloud NAT must provide DNS64/NAT64 for both servers and workloads."
  }
}

run "independent_server_egress" {
  variables {
    nat_mode = "nstance"
    subnets = {
      public         = { us-central1-a = [{ ipv4_cidr = "10.0.0.0/24", ipv6_cidr = "fd00::/64", public = true, nat_gateway = true }] }
      nstance-server = { us-central1-a = [{ ipv4_cidr = "10.0.1.0/24", nat_subnet = "public" }] }
      nstance-leader = { us-central1-a = [{ ipv6_cidr = "fd00:0:0:3::/64" }] }
      workers        = { us-central1-a = [{ ipv4_cidr = "10.0.2.0/24", ipv6_cidr = "fd00:0:0:2::/64", nat_subnet = "public" }] }
    }
  }
  assert {
    condition = (
      google_compute_subnetwork.managed["nstance-server/us-central1-a/0"].stack_type == "IPV6_ONLY" &&
      google_compute_subnetwork.managed["nstance-server/us-central1-a/0"].ipv6_access_type == "EXTERNAL" &&
      google_compute_subnetwork.managed["nstance-leader/us-central1-a/0"].ipv6_access_type == "INTERNAL" &&
      length(google_compute_router_nat.main) == 0 &&
      length(google_compute_router.main) == 0
    )
    error_message = "IPv6-only servers need external IPv6 without provider NAT; the leader must remain private."
  }
}

run "enable_subnet_ipv4" {
  variables {
    subnets = {
      public         = { us-central1-a = [{ ipv4_cidr = "10.0.0.0/24", ipv6_cidr = "fd00::/64", public = true, nat_gateway = true }] }
      nstance-server = { us-central1-a = [{ ipv4_cidr = "10.0.1.0/24", ipv6_cidr = "fd00:0:0:1::/64" }] }
      workers        = { us-central1-a = [{ ipv4_cidr = "10.0.2.0/24", ipv6_cidr = "fd00:0:0:2::/64", nat_subnet = "public" }] }
      services       = { us-central1-a = [{ ipv4_enabled = true, ipv4_cidr = "10.0.3.0/24", ipv6_cidr = "fd00:0:0:3::/64", nat_subnet = "public" }] }
    }
  }
  assert {
    condition = (
      google_compute_subnetwork.managed["services/us-central1-a/0"].stack_type == "IPV4_IPV6" &&
      google_compute_subnetwork.managed["services/us-central1-a/0"].ip_cidr_range == "10.0.3.0/24" &&
      google_compute_subnetwork.managed["workers/us-central1-a/0"].stack_type == "IPV6_ONLY"
    )
    error_message = "A subnet can enable IPv4 without changing the network default."
  }
}

run "server_access_without_nat" {
  variables {
    nat_mode = "none"
  }
  assert {
    condition = (
      google_compute_subnetwork.managed["nstance-server/us-central1-a/0"].ipv6_access_type == "EXTERNAL" &&
      google_compute_subnetwork.managed["nstance-server/us-central1-a/0"].stack_type == "IPV6_ONLY" &&
      length(google_compute_router_nat.main) == 0 &&
      length(google_dns_policy.dns64) == 0
    )
    error_message = "Servers without NAT must receive direct IPv6 internet access automatically."
  }
}

run "disable_subnet_ipv4" {
  variables {
    ipv4_enabled = true
    subnets = {
      public         = { us-central1-a = [{ ipv4_cidr = "10.0.0.0/24", ipv6_cidr = "fd00::/64", public = true, nat_gateway = true }] }
      nstance-server = { us-central1-a = [{ ipv4_cidr = "10.0.1.0/24", ipv6_cidr = "fd00:0:0:1::/64" }] }
      workers        = { us-central1-a = [{ ipv4_enabled = false, ipv4_cidr = "10.0.2.0/24", ipv6_cidr = "fd00:0:0:2::/64", nat_subnet = "public" }] }
    }
  }
  assert {
    condition = (
      google_compute_subnetwork.managed["workers/us-central1-a/0"].stack_type == "IPV6_ONLY" &&
      google_compute_subnetwork.managed["nstance-server/us-central1-a/0"].stack_type == "IPV4_IPV6" &&
      google_compute_router_nat.main[0].source_subnetwork_ip_ranges_to_nat64 == "LIST_OF_IPV6_SUBNETWORKS" &&
      length(google_dns_policy.dns64) == 1
    )
    error_message = "An explicit false must override the network default; omitted settings must inherit it."
  }
}
