# Nstance <https://nstance.dev>
# Copyright The Nstance Authors
# SPDX-License-Identifier: Apache-2.0

mock_provider "google" {
  mock_data "google_client_config" {
    defaults = { project = "ipv6-test" }
  }
  mock_data "google_compute_subnetwork" {
    defaults = { ipv6_access_type = "EXTERNAL", external_ipv6_prefix = "2600:1900:1::/64" }
  }
}
mock_provider "random" {}
mock_provider "null" {}
mock_provider "tls" {}
mock_provider "cloudinit" {}

variables {
  cluster = { id = "ipv6-test", bucket = "ipv6-test", secrets_provider = "google-secret-manager", project_id = "ipv6-test" }
  account = {
    server_iam_role_arn = "server@ipv6-test.iam.gserviceaccount.com"
    agent_iam_role_arn  = "agent@ipv6-test.iam.gserviceaccount.com"
  }
  groups = {}
  network = {
    vpc_id        = "projects/ipv6-test/global/networks/test"
    vpc_cidr_ipv4 = "10.0.0.0/16"
    vpc_cidr_ipv6 = "fd00::/48"
    ipv4_enabled  = false
    ipv6_enabled  = true
    nat_mode      = "nstance"
    subnets = {
      nstance-server = { us-central1-a = [{ id = "projects/ipv6-test/regions/us-central1/subnetworks/server" }] }
      nstance-leader = { us-central1-a = [{ id = "projects/ipv6-test/regions/us-central1/subnetworks/leader" }] }
    }
  }
  shard = "us-central1-a"
  zone  = "us-central1-a"
}

run "ipv6_server_address" {
  assert {
    condition = (
      length(google_compute_instance_template.server.network_interface[0].ipv6_access_config) == 1 &&
      google_compute_address.server_leader.address_type == "INTERNAL" &&
      toset(google_compute_firewall.server_grpc_ipv6[0].source_ranges) == toset(["fd00::/48", "2600:1900:1::/64"]) &&
      toset(google_compute_firewall.internal_ipv6[0].source_ranges) == toset(["fd00::/48", "2600:1900:1::/64"])
    )
    error_message = "Servers need direct IPv6 egress and peer access without exposing the leader to the internet."
  }
  override_resource {
    target = google_compute_address.server_leader
    values = { address = "fd00::5" }
  }
  assert {
    condition     = output.server_ips[0] == "fd00::5"
    error_message = "The exported server address must match the IPv6 leader address."
  }
  assert {
    condition     = length(google_compute_instance_template.server.network_interface[0].access_config) == 0 && google_compute_instance_template.server.network_interface[0].stack_type == "IPV6_ONLY"
    error_message = "IPv6-only servers must not depend on IPv4 standby NICs."
  }
  assert {
    condition = (
      google_compute_address.server_leader.subnetwork != google_compute_instance_template.server.network_interface[0].subnetwork &&
      jsondecode(google_storage_bucket_object.shard_config.content).shard.leader_network.address_name == google_compute_address.server_leader.name
    )
    error_message = "Leader Dynamic NICs need a named reservation in a separate subnet."
  }
  assert {
    condition = alltrue([
      jsondecode(google_storage_bucket_object.shard_config.content).shard.bind.registration_addr == "[fd00::5]:8992",
      jsondecode(google_storage_bucket_object.shard_config.content).shard.bind.operator_addr == "[fd00::5]:8993",
      jsondecode(google_storage_bucket_object.shard_config.content).shard.bind.agent_addr == "[fd00::5]:8994",
      jsondecode(google_storage_bucket_object.shard_config.content).shard.advertise.operator_addr == "[fd00::5]:8993",
    ])
    error_message = "All listener and advertised endpoints must bracket IPv6 addresses."
  }
}

run "dual_stack_server" {
  plan_options {
    replace = [google_compute_address.server_leader]
  }
  variables {
    network = {
      vpc_id        = "projects/ipv6-test/global/networks/test"
      vpc_cidr_ipv4 = "10.0.0.0/16"
      vpc_cidr_ipv6 = "fd00::/48"
      ipv4_enabled  = true
      ipv6_enabled  = true
      nat_mode      = "provider"
      subnets = {
        nstance-server = { us-central1-a = [{ id = "projects/ipv6-test/regions/us-central1/subnetworks/server" }] }
        nstance-leader = { us-central1-a = [{ id = "projects/ipv6-test/regions/us-central1/subnetworks/leader" }] }
      }
    }
  }
  override_resource {
    target = google_compute_address.server_leader
    values = { address = "fd00::7" }
  }
  assert {
    condition = (
      google_compute_instance_template.server.network_interface[0].stack_type == "IPV4_IPV6" &&
      length(google_compute_instance_template.server.network_interface[0].access_config) == 0 &&
      length(google_compute_instance_template.server.network_interface[0].ipv6_access_config) == 0 &&
      google_compute_address.server_leader.ip_version == "IPV6" &&
      google_compute_address.server_leader.purpose == "GCE_ENDPOINT" &&
      output.server_ips[0] == "fd00::7" &&
      jsondecode(google_storage_bucket_object.shard_config.content).shard.advertise.operator_addr == "[fd00::7]:8993"
    )
    error_message = "Dual-stack servers must prefer an IPv6 leader endpoint."
  }
}

run "dual_stack_nstance_nat" {
  variables {
    network = {
      vpc_id        = "projects/ipv6-test/global/networks/test"
      vpc_cidr_ipv4 = "10.0.0.0/16"
      vpc_cidr_ipv6 = "fd00::/48"
      ipv4_enabled  = true
      ipv6_enabled  = true
      nat_mode      = "nstance"
      subnets = {
        nstance-server = { us-central1-a = [{ id = "projects/ipv6-test/regions/us-central1/subnetworks/server" }] }
        nstance-leader = { us-central1-a = [{ id = "projects/ipv6-test/regions/us-central1/subnetworks/leader" }] }
      }
    }
  }
  assert {
    condition = (
      length(google_compute_instance_template.server.network_interface[0].access_config) == 1 &&
      length(google_compute_instance_template.server.network_interface[0].ipv6_access_config) == 0 &&
      endswith(google_compute_instance_template.server.network_interface[0].subnetwork, "/server")
    )
    error_message = "Nstance NAT must give dual-stack servers external IPv4 without moving them out of the server subnet."
  }
}

run "ipv6_provider_nat" {
  variables {
    network = {
      vpc_id        = "projects/ipv6-test/global/networks/test"
      vpc_cidr_ipv4 = "10.0.0.0/16"
      vpc_cidr_ipv6 = "fd00::/48"
      ipv4_enabled  = false
      ipv6_enabled  = true
      nat_mode      = "provider"
      subnets = {
        nstance-server = { us-central1-a = [{ id = "projects/ipv6-test/regions/us-central1/subnetworks/server" }] }
        nstance-leader = { us-central1-a = [{ id = "projects/ipv6-test/regions/us-central1/subnetworks/leader" }] }
      }
    }
  }
  override_data {
    target = data.google_compute_subnetwork.server
    values = { ipv6_access_type = "INTERNAL", external_ipv6_prefix = "" }
  }
  assert {
    condition = (
      length(google_compute_instance_template.server.network_interface[0].access_config) == 0 &&
      length(google_compute_instance_template.server.network_interface[0].ipv6_access_config) == 0 &&
      google_compute_instance_template.server.network_interface[0].stack_type == "IPV6_ONLY"
    )
    error_message = "Provider NAT servers must retain private IPv6-only interfaces."
  }
}

run "ipv4_nstance_nat" {
  plan_options {
    replace = [google_compute_address.server_leader]
  }
  variables {
    network = {
      vpc_id        = "projects/ipv6-test/global/networks/test"
      vpc_cidr_ipv4 = "10.0.0.0/16"
      vpc_cidr_ipv6 = "fd00::/48"
      ipv4_enabled  = true
      ipv6_enabled  = false
      nat_mode      = "nstance"
      subnets = {
        nstance-server = { us-central1-a = [{ id = "projects/ipv6-test/regions/us-central1/subnetworks/server" }] }
        nstance-leader = { us-central1-a = [{ id = "projects/ipv6-test/regions/us-central1/subnetworks/leader" }] }
      }
    }
  }
  override_resource {
    target = google_compute_address.server_leader
    values = { address = "10.2.0.7" }
  }
  override_data {
    target = data.google_compute_subnetwork.leader
    values = { gateway_address = "10.2.0.1" }
  }
  assert {
    condition = (
      strcontains(google_compute_instance_template.server.metadata["startup-script"], "From=10.2.0.7/32") &&
      strcontains(google_compute_instance_template.server.metadata["startup-script"], "RouteTable=102") &&
      strcontains(google_compute_instance_template.server.metadata["startup-script"], "Destination=0.0.0.0/0\nGateway=10.2.0.1\nGatewayOnLink=true\nTable=102")
    )
    error_message = "IPv4 leader replies need an explicit default route through the leader subnet, which DHCP does not supply."
  }
  assert {
    condition = (
      google_compute_instance_template.server.network_interface[0].stack_type == "IPV4_ONLY" &&
      length(google_compute_instance_template.server.network_interface[0].access_config) == 1 &&
      google_compute_address.server_leader.ip_version == "IPV4"
    )
    error_message = "IPv4-only servers must retain independent IPv4 bootstrap egress."
  }
}

run "reject_private_bootstrap_without_provider_nat" {
  command = plan
  override_data {
    target = data.google_compute_subnetwork.server
    values = { ipv6_access_type = "INTERNAL", external_ipv6_prefix = "" }
  }
  expect_failures = [google_compute_instance_template.server]
}
