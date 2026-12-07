# Nstance <https://nstance.dev>
# Copyright The Nstance Authors
# SPDX-License-Identifier: Apache-2.0

# Server Leader ENI (Stable IP for shard leader)
resource "aws_network_interface" "server_leader" {
  subnet_id          = local.server_subnet_id
  security_groups    = [aws_security_group.server.id]
  source_dest_check  = var.network.nat_mode != "nstance"
  ipv6_address_count = var.network.ipv6_enabled ? 1 : 0

  description = "Stable ENI for Nstance Server shard leader (${var.shard})"

  tags = merge(local.common_tags, {
    Name                = "${local.name_prefix}-server-leader-eni-${var.shard}"
    "nstance:component" = "server-leader-eni"
  })

  depends_on = [terraform_data.validate_server_subnet]
}

# Server AMI (Debian)
data "aws_ami" "debian_arm64" {
  most_recent = true
  owners      = ["136693071363"] # Debian

  filter {
    name   = "name"
    values = ["debian-13-arm64-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }

  filter {
    name   = "architecture"
    values = ["arm64"]
  }
}

data "aws_ami" "debian_amd64" {
  most_recent = true
  owners      = ["136693071363"] # Debian

  filter {
    name   = "name"
    values = ["debian-13-amd64-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }

  filter {
    name   = "architecture"
    values = ["x86_64"]
  }
}

locals {
  server_ami_id = local.server_arch == "arm64" ? data.aws_ami.debian_arm64.id : data.aws_ami.debian_amd64.id

  # Server userdata - rendered from template with Terraform variables
  default_server_userdata = templatefile("${path.module}/templates/server-userdata.sh.tpl", {
    nstance_version     = local.nstance_version
    github_repo         = local.github_repo
    binary_url          = var.nstance_server_binary_url
    provider            = "aws"
    storage             = "s3"
    aws_region          = local.region
    google_project      = ""
    bucket              = var.cluster.bucket
    shard               = var.shard
    enable_ssm          = var.enable_ssm
    leader_ipv6         = ""
    leader_ipv4         = ""
    leader_ipv4_gateway = ""
  })
  server_userdata = coalesce(var.server_userdata, local.default_server_userdata)
}

# Server Launch Template
resource "aws_launch_template" "server" {
  name_prefix   = "${local.name_prefix}-server-${var.shard}-"
  image_id      = local.server_ami_id
  instance_type = var.server_instance_type

  iam_instance_profile {
    arn = var.account.server_instance_profile_arn
  }

  network_interfaces {
    associate_public_ip_address = local.server_subnet_public && var.network.ipv4_enabled
    security_groups             = [aws_security_group.server.id]
    ipv6_address_count          = var.network.ipv6_enabled ? 1 : 0
  }

  key_name = var.ssh_key_name != "" ? var.ssh_key_name : null

  # Create a launch-template version whenever the generated shard configuration changes.
  # Hash the content so the marker is known during planning and stays stable during apply.
  user_data = base64encode("${local.server_userdata}\n# nstance-config-sha256: ${sha256(aws_s3_object.shard_config.content)}\n")

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
    instance_metadata_tags      = "enabled"
  }

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_size           = 20
      volume_type           = "gp3"
      delete_on_termination = true
      encrypted             = true
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags = merge(local.common_tags, {
      Name                = "${local.name_prefix}-server-${var.shard}"
      "nstance:component" = "server"
    })
  }

  tag_specifications {
    resource_type = "volume"
    tags = merge(local.common_tags, {
      Name = "${local.name_prefix}-server-volume-${var.shard}"
    })
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-server-lt-${var.shard}"
  })

  lifecycle {
    create_before_destroy = true
  }
}

# Server Auto-Scaling Group
resource "aws_autoscaling_group" "server" {
  name                = "${local.name_prefix}-server-asg-${var.shard}"
  vpc_zone_identifier = [local.server_subnet_id]
  desired_capacity    = var.server_count
  min_size            = 1
  max_size            = var.server_count + 1 # +1 allows rolling updates

  launch_template {
    id      = aws_launch_template.server.id
    version = aws_launch_template.server.latest_version
  }

  health_check_type         = "EC2"
  health_check_grace_period = 300

  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 50
      instance_warmup        = var.server_instance_warmup_seconds
    }
  }

  tag {
    key                 = "Name"
    value               = "${local.name_prefix}-server-${var.shard}"
    propagate_at_launch = true
  }

  tag {
    key                 = "nstance:shard"
    value               = var.shard
    propagate_at_launch = true
  }

  tag {
    key                 = "nstance:component"
    value               = "server"
    propagate_at_launch = true
  }

  lifecycle {
    create_before_destroy = true
  }

  depends_on = [
    aws_s3_object.shard_config
  ]
}
