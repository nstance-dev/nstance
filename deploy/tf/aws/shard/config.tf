# Nstance <https://nstance.dev>
# Copyright The Nstance Authors
# SPDX-License-Identifier: Apache-2.0

# ============================================================================
# Agent Userdata Template
# ============================================================================

locals {
  nstance_version = var.nstance_version != "" ? var.nstance_version : "latest"
  github_repo     = "nstance-dev/nstance"
  leader_ip       = var.network.ipv6_enabled ? one(aws_network_interface.server_leader.ipv6_addresses) : aws_network_interface.server_leader.private_ip
  leader_host     = var.network.ipv6_enabled ? "[${local.leader_ip}]" : local.leader_ip

  agent_userdata_vars = {
    nstance_version       = local.nstance_version
    github_repo           = local.github_repo
    binary_url            = var.nstance_agent_binary_url
    provider              = "aws"
    enable_ssm            = var.enable_ssm
    agent_debug           = var.agent_debug
    agent_environment     = var.agent_environment
    agent_identity_mode   = "0600"
    agent_keys_mode       = "0640"
    agent_recv_mode       = "0640"
    agent_report_interval = var.cluster.server_config.health_check_interval != null ? var.cluster.server_config.health_check_interval : ""
    agent_spot_poll       = var.agent_spot_poll_interval
  }

  # Agent userdata is stored in S3 config and interpolated by nstance-server at instance creation.
  agent_userdata_template = templatefile("${path.module}/templates/agent-userdata.sh.tpl", merge(local.agent_userdata_vars, {
    configure_nat = false
    nat64_enabled = false
  }))
  nat_userdata_template = templatefile("${path.module}/templates/agent-userdata.sh.tpl", merge(local.agent_userdata_vars, {
    configure_nat = true
    nat64_enabled = !var.network.ipv4_enabled
  }))

  cluster_leader_election_config = merge(
    var.cluster.server_config.cluster_leader_election.frequent_interval != null ? { frequent_interval = var.cluster.server_config.cluster_leader_election.frequent_interval } : {},
    var.cluster.server_config.cluster_leader_election.infrequent_interval != null ? { infrequent_interval = var.cluster.server_config.cluster_leader_election.infrequent_interval } : {},
    var.cluster.server_config.cluster_leader_election.leader_timeout != null ? { leader_timeout = var.cluster.server_config.cluster_leader_election.leader_timeout } : {}
  )

  shard_leader_election_config = merge(
    var.cluster.server_config.shard_leader_election.frequent_interval != null ? { frequent_interval = var.cluster.server_config.shard_leader_election.frequent_interval } : {},
    var.cluster.server_config.shard_leader_election.infrequent_interval != null ? { infrequent_interval = var.cluster.server_config.shard_leader_election.infrequent_interval } : {},
    var.cluster.server_config.shard_leader_election.leader_timeout != null ? { leader_timeout = var.cluster.server_config.shard_leader_election.leader_timeout } : {}
  )

  garbage_collection_config = merge(
    var.cluster.server_config.garbage_collection.interval != null ? { interval = var.cluster.server_config.garbage_collection.interval } : {},
    var.cluster.server_config.garbage_collection.registration_timeout != null ? { registration_timeout = var.cluster.server_config.garbage_collection.registration_timeout } : {},
    var.cluster.server_config.garbage_collection.deleted_record_retention != null ? { deleted_record_retention = var.cluster.server_config.garbage_collection.deleted_record_retention } : {}
  )

  expiry_config = merge(
    var.cluster.server_config.expiry.eligible_age != null && var.cluster.server_config.expiry.eligible_age != "" ? { eligible_age = var.cluster.server_config.expiry.eligible_age } : {},
    var.cluster.server_config.expiry.forced_age != null && var.cluster.server_config.expiry.forced_age != "" ? { forced_age = var.cluster.server_config.expiry.forced_age } : {},
    var.cluster.server_config.expiry.ondemand_age != null && var.cluster.server_config.expiry.ondemand_age != "" ? { ondemand_age = var.cluster.server_config.expiry.ondemand_age } : {}
  )

  error_exit_jitter_config = merge(
    var.cluster.server_config.error_exit_jitter.min_delay != null ? { min_delay = var.cluster.server_config.error_exit_jitter.min_delay } : {},
    var.cluster.server_config.error_exit_jitter.max_delay != null ? { max_delay = var.cluster.server_config.error_exit_jitter.max_delay } : {}
  )

  shard_optional_config = merge(
    var.cluster.server_config.request_timeout != null ? { request_timeout = var.cluster.server_config.request_timeout } : {},
    var.cluster.server_config.create_rate_limit != null && var.cluster.server_config.create_rate_limit != "" ? { create_rate_limit = var.cluster.server_config.create_rate_limit } : {},
    var.cluster.server_config.health_check_interval != null ? { health_check_interval = var.cluster.server_config.health_check_interval } : {},
    var.cluster.server_config.default_drain_timeout != null ? { default_drain_timeout = var.cluster.server_config.default_drain_timeout } : {},
    var.cluster.server_config.image_refresh_interval != null ? { image_refresh_interval = var.cluster.server_config.image_refresh_interval } : {},
    var.cluster.server_config.shutdown_timeout != null ? { shutdown_timeout = var.cluster.server_config.shutdown_timeout } : {},
    length(local.garbage_collection_config) > 0 ? { garbage_collection = local.garbage_collection_config } : {},
    length(local.expiry_config) > 0 ? { expiry = local.expiry_config } : {},
    length(local.shard_leader_election_config) > 0 ? { leader_election = local.shard_leader_election_config } : {},
    length(local.error_exit_jitter_config) > 0 ? { error_exit_jitter = local.error_exit_jitter_config } : {}
  )


  # Use default template if none specified. Custom templates inherit the default
  # userdata and image args unless explicitly overridden.
  template_names = length(var.templates) == 0 ? toset(["default"]) : toset(keys(var.templates))
  templates = {
    for name in local.template_names : name => merge(
      {
        kind     = try(var.templates[name].kind, "dft")
        arch     = try(var.templates[name].arch, "arm64")
        userdata = { content = try(var.templates[name].kind, "dft") == "nat" ? local.nat_userdata_template : local.agent_userdata_template }
        args = {
          ImageId = try(var.templates[name].arch, "arm64") == "amd64" ? "{{ .Image.debian_13_amd64 }}" : "{{ .Image.debian_13_arm64 }}"
        }
      },
      try(length(var.templates[name].instance_type), 0) > 0 ? { instance_type = var.templates[name].instance_type } : {},
      try(length(var.templates[name].args), 0) > 0 ? { args = var.templates[name].args } : {},
      try(length(var.templates[name].vars), 0) > 0 ? { vars = { for key, value in var.templates[name].vars : key => tostring(value) } } : {},
      try(length(var.templates[name].files), 0) > 0 ? { files = var.templates[name].files } : {},
      try(var.templates[name].userdata, null) != null ? { userdata = var.templates[name].userdata } : {}
    )
  }
}

# ============================================================================
# Shard Config Upload
# ============================================================================

# Upload shard config file
resource "aws_s3_object" "shard_config" {
  bucket       = var.cluster.bucket
  key          = "shard/${var.shard}/config.jsonc"
  content_type = "application/json"

  content = jsonencode(merge(
    {
      cluster = merge(
        {
          id = var.cluster.id
          secrets = var.cluster.secrets_provider == "object-storage" ? {
            provider = "object-storage"
            prefix   = "secret/"
            encryption_key = {
              provider = var.cluster.encryption_key_provider
              source   = var.cluster.encryption_key_source
            }
            } : {
            provider       = var.cluster.secrets_provider
            encryption_key = null
            prefix = var.cluster.secrets_prefix != "" ? var.cluster.secrets_prefix : (
              var.cluster.secrets_provider == "aws-parameter-store" ? "/${var.cluster.id}/" : "${var.cluster.id}/"
            )
          }
        },
        length(local.cluster_leader_election_config) > 0 ? { leader_election = local.cluster_leader_election_config } : {}
      )
      shard = merge(
        {
          id = var.shard
          infra = {
            provider = "aws"
            region   = local.region
            zone     = var.zone
          }
          leader_network = {
            ip           = local.leader_ip
            interface_id = aws_network_interface.server_leader.id
          }
          bind = {
            health_addr       = var.network.ipv4_enabled ? var.cluster.server_config.bind.health_addr : "[::]:${local.health_port}"
            election_addr     = var.network.ipv4_enabled ? var.cluster.server_config.bind.election_addr : "[::]:${local.election_port}"
            registration_addr = "${local.leader_host}:${local.registration_port}"
            operator_addr     = "${local.leader_host}:${local.operator_port}"
            agent_addr        = "${local.leader_host}:${local.agent_port}"
          }
          advertise = {
            health_addr       = ":${local.health_port}"
            election_addr     = ":${local.election_port}"
            registration_addr = "${local.leader_host}:${local.registration_port}"
            operator_addr     = "${local.leader_host}:${local.operator_port}"
            agent_addr        = "${local.leader_host}:${local.agent_port}"
          }
          subnet_pools         = local.filtered_subnets
          dynamic_subnet_pools = var.dynamic_subnet_pools
        },
        local.shard_optional_config
      )
      certificates = var.certificates
      templates    = local.templates
      tunnels = {
        for name, tunnel in var.tunnels : name => {
          for key, value in tunnel : key => value if key != "listeners"
        }
      }
      load_balancers = merge(
        {
          for lb_key, lb in var.network.load_balancers : lb_key => {
            provider      = "aws"
            target_groups = lb.target_groups
          }
        },
        {
          for name, tunnel in var.tunnels : name => {
            provider  = "tunnel"
            listeners = tunnel.listeners
          }
        }
      )
      groups = {
        # Groups are nested by tenant: { tenant -> { group_name -> GroupConfig } }
        for tenant, tenant_groups in var.groups : tenant => {
          for group_name, group in tenant_groups : group_name => merge(
            {
              template       = group.template
              size           = group.size
              instance_type  = group.instance_type
              subnet_pool    = group.subnet_pool
              load_balancers = group.load_balancers
              args = merge({
                IamInstanceProfile = {
                  Arn = var.account.agent_instance_profile_arn
                }
                SecurityGroupIds = [
                  try(var.templates[group.template].kind, "dft") == "nat" ? aws_security_group.nat[0].id : aws_security_group.agent.id
                ]
                TagSpecifications = [
                  {
                    ResourceType = "instance"
                    Tags = [
                      { Key = "Name", Value = "{{ .Instance.ID }}" }
                    ]
                  }
                ]
                },
                var.network.ipv6_enabled ? { Ipv6AddressCount = 1 } : {},
              )
            },
            # Add group vars if configured
            length(group.vars) > 0 ? { vars = group.vars } : {},
            # Add drain timeout if configured
            group.drain_timeout != null ? { drain_timeout = group.drain_timeout } : {}
          )
        }
      }
      images = {
        debian_13_arm64 = {
          provider = "aws"
          filters = [
            { name = "name", values = ["debian-13-arm64-*"] },
            { name = "virtualization-type", values = ["hvm"] },
            { name = "architecture", values = ["arm64"] }
          ]
          owners = ["136693071363"]
          sort   = "creation-date"
          order  = "desc"
        }
        debian_13_amd64 = {
          provider = "aws"
          filters = [
            { name = "name", values = ["debian-13-amd64-*"] },
            { name = "virtualization-type", values = ["hvm"] },
            { name = "architecture", values = ["x86_64"] }
          ]
          owners = ["136693071363"]
          sort   = "creation-date"
          order  = "desc"
        }
      }
      nat = var.network.nat_mode == "nstance" ? {
        for tenant, config in var.nat : tenant => merge(config, {
          mode = var.network.ipv4_enabled ? "nat44" : "nat64"
        })
      } : {}
    }
  ))

  depends_on = [
    aws_network_interface.server_leader,
    aws_security_group.agent,
    aws_security_group.nat
  ]

  lifecycle {
    precondition {
      condition     = length(setintersection(toset(keys(var.network.load_balancers)), toset(keys(var.tunnels)))) == 0
      error_message = "Tunnel and cloud load balancer names must be distinct."
    }
  }
}
