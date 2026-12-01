# Nstance <https://nstance.dev>
# Copyright The Nstance Authors
# SPDX-License-Identifier: Apache-2.0

mock_provider "aws" {}

variables {
  cluster       = { id = "server-test", secrets_provider = "aws-parameter-store" }
  vpc_cidr_ipv4 = "10.0.0.0/16"
  ipv4_enabled  = true
  ipv6_enabled  = false
  nat_mode      = "nstance"
  subnets = {
    public         = { us-west-2a = [{ ipv4_cidr = "10.0.0.0/24", public = true, nat_gateway = true }] }
    nstance-server = { us-west-2a = [{ ipv4_cidr = "10.0.1.0/24", nat_subnet = "public" }] }
    workers        = { us-west-2a = [{ ipv4_cidr = "10.0.2.0/24", nat_subnet = "public" }] }
  }
}

run "nstance_nat_server_access" {
  assert {
    condition = (
      output.subnets["nstance-server"]["us-west-2a"][0].public &&
      aws_subnet.managed["nstance-server/us-west-2a/0"].map_public_ip_on_launch &&
      aws_route_table_association.public["nstance-server/us-west-2a/0"].route_table_id == aws_route_table.public[0].id &&
      !contains(keys(aws_route_table.private), "nstance-server/us-west-2a/0") &&
      contains(keys(aws_route_table.private), "workers/us-west-2a/0")
    )
    error_message = "Servers must use direct internet access, even with an old NAT setting; workers must still use Nstance NAT."
  }
}

run "provider_nat_server_access" {
  variables {
    nat_mode = "provider"
    subnets = {
      public         = { us-west-2a = [{ ipv4_cidr = "10.0.0.0/24", public = true, nat_gateway = true }] }
      nstance-server = { us-west-2a = [{ ipv4_cidr = "10.0.1.0/24" }] }
      workers        = { us-west-2a = [{ ipv4_cidr = "10.0.2.0/24", nat_subnet = "public" }] }
    }
  }
  assert {
    condition = (
      !output.subnets["nstance-server"]["us-west-2a"][0].public &&
      !aws_subnet.managed["nstance-server/us-west-2a/0"].map_public_ip_on_launch &&
      contains(keys(aws_route_table.private_provider), "nstance-server/us-west-2a/0")
    )
    error_message = "Provider NAT must be configured automatically for private server subnets."
  }
}

run "ipv6_server_access" {
  variables {
    ipv4_enabled = false
    ipv6_enabled = true
    subnets = {
      public         = { us-west-2a = [{ ipv4_cidr = "10.0.0.0/24", ipv6_cidr = "2001:db8::/64", public = true, nat_gateway = true }] }
      nstance-server = { us-west-2a = [{ ipv4_cidr = "10.0.1.0/24", ipv6_cidr = "2001:db8:0:1::/64" }] }
    }
  }
  assert {
    condition = (
      aws_subnet.managed["nstance-server/us-west-2a/0"].ipv6_native &&
      !aws_subnet.managed["nstance-server/us-west-2a/0"].map_public_ip_on_launch &&
      aws_route_table_association.public["nstance-server/us-west-2a/0"].route_table_id == aws_route_table.public[0].id &&
      anytrue([for route in aws_route_table.public[0].route : route.ipv6_cidr_block == "::/0" && route.gateway_id == aws_internet_gateway.main[0].id])
    )
    error_message = "IPv6-only servers must reach the internet directly without public IPv4 or Nstance NAT."
  }
}
