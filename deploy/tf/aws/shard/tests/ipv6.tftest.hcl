# Nstance <https://nstance.dev>
# Copyright The Nstance Authors
# SPDX-License-Identifier: Apache-2.0

mock_provider "aws" {
  mock_data "aws_region" {
    defaults = { region = "us-west-2" }
  }
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0", latest_version = 1 }
  }
}
mock_provider "random" {}
mock_provider "null" {}
mock_provider "tls" {}
mock_provider "cloudinit" {}

variables {
  cluster = { id = "ipv6-test", bucket = "ipv6-test", secrets_provider = "aws-parameter-store" }
  account = {
    server_iam_role_arn         = "arn:aws:iam::123456789012:role/server"
    agent_iam_role_arn          = "arn:aws:iam::123456789012:role/agent"
    server_instance_profile_arn = "arn:aws:iam::123456789012:instance-profile/server"
    agent_instance_profile_arn  = "arn:aws:iam::123456789012:instance-profile/agent"
  }
  groups = {}
  network = {
    vpc_id        = "vpc-test"
    vpc_cidr_ipv4 = "10.0.0.0/16"
    vpc_cidr_ipv6 = "fd00::/56"
    ipv4_enabled  = false
    ipv6_enabled  = true
    nat_mode      = "none"
    subnets       = { nstance-server = { us-west-2a = [{ id = "subnet-server" }] } }
  }
  shard = "us-west-2a"
  zone  = "us-west-2a"
}

run "ipv6_server_address" {
  override_resource {
    target = aws_network_interface.server_leader
    values = { private_ip = "10.0.1.5", ipv6_addresses = ["fd00::5"] }
  }
  assert {
    condition     = output.server_ips[0] == "fd00::5"
    error_message = "IPv6-only deployments must export the IPv6 leader address, not a private IPv4 address."
  }
  assert {
    condition = alltrue([
      jsondecode(aws_s3_object.shard_config.content).shard.bind.registration_addr == "[fd00::5]:8992",
      jsondecode(aws_s3_object.shard_config.content).shard.advertise.operator_addr == "[fd00::5]:8993",
    ])
    error_message = "Clients and listeners must use bracketed IPv6 endpoints."
  }
}

run "dual_stack_prefers_ipv6" {
  variables {
    network = {
      vpc_id        = "vpc-test"
      vpc_cidr_ipv4 = "10.0.0.0/16"
      vpc_cidr_ipv6 = "fd00::/56"
      ipv4_enabled  = true
      ipv6_enabled  = true
      nat_mode      = "provider"
      subnets       = { nstance-server = { us-west-2a = [{ id = "subnet-server" }] } }
    }
  }
  override_resource {
    target = aws_network_interface.server_leader
    values = { private_ip = "10.0.1.5", ipv6_addresses = ["fd00::5"] }
  }
  assert {
    condition = (
      output.server_ips[0] == "fd00::5" &&
      jsondecode(aws_s3_object.shard_config.content).shard.bind.registration_addr == "[fd00::5]:8992" &&
      jsondecode(aws_s3_object.shard_config.content).shard.advertise.operator_addr == "[fd00::5]:8993"
    )
    error_message = "Dual-stack clients and listeners must prefer the IPv6 leader address."
  }
}

run "ipv4_only_leader" {
  variables {
    network = {
      vpc_id        = "vpc-test"
      vpc_cidr_ipv4 = "10.0.0.0/16"
      vpc_cidr_ipv6 = "fd00::/56"
      ipv4_enabled  = true
      ipv6_enabled  = false
      nat_mode      = "provider"
      subnets       = { nstance-server = { us-west-2a = [{ id = "subnet-server" }] } }
    }
  }
  override_resource {
    target = aws_network_interface.server_leader
    values = { private_ip = "10.0.1.5", ipv6_addresses = [] }
  }
  assert {
    condition = (
      output.server_ips[0] == "10.0.1.5" &&
      jsondecode(aws_s3_object.shard_config.content).shard.advertise.operator_addr == "10.0.1.5:8993"
    )
    error_message = "IPv4-only deployments must use an unbracketed IPv4 leader endpoint."
  }
}
