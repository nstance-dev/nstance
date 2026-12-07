#!/bin/bash
# Nstance <https://nstance.dev>
# Copyright The Nstance Authors
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
echo "=== Userdata Script Started at $(date) ==="

ARCH=$(dpkg --print-architecture)

for command in curl python3; do
  if ! command -v "$command" >/dev/null 2>&1; then
    echo "ERROR: Debian 13 image is missing required command: $command" >&2
    exit 1
  fi
done

# Install runtime dependencies
apt-get update -o Acquire::Retries=3
apt-get install -y -o Acquire::Retries=3 sqlite3

# Provider-specific setup
%{ if provider == "aws" && enable_ssm ~}
# If enabled, ensure SSM Agent is installed and running
if command -v snap >/dev/null 2>&1 && snap list amazon-ssm-agent >/dev/null 2>&1; then
  snap start amazon-ssm-agent
elif dpkg -s amazon-ssm-agent >/dev/null 2>&1; then
  systemctl enable --now amazon-ssm-agent
else
  curl -fsSL -o /tmp/amazon-ssm-agent.deb \
    "https://s3.amazonaws.com/ec2-downloads-windows/SSMAgent/latest/debian_$${ARCH}/amazon-ssm-agent.deb"
  dpkg -i /tmp/amazon-ssm-agent.deb
  rm -f /tmp/amazon-ssm-agent.deb
  systemctl enable --now amazon-ssm-agent
fi
%{ endif ~}
%{ if provider == "google" ~}
# Dynamic NICs require VLAN management in the Google guest agent.
apt-get install -y -o Acquire::Retries=3 google-guest-agent iproute2
GUEST_AGENT_VERSION=$(dpkg-query -W -f='$${Version}' google-guest-agent)
dpkg --compare-versions "$GUEST_AGENT_VERSION" ge 20251205.00 || {
  echo "ERROR: Google Dynamic NICs require google-guest-agent 20251205.00 or later" >&2
  exit 1
}
GUEST_CONFIG_CHANGED=$(python3 - <<'PY'
import configparser
import pathlib

path = pathlib.Path('/etc/default/instance_configs.cfg')
config = configparser.ConfigParser(interpolation=None)
config.read(path)
section = 'NetworkInterfaces'
keys = ('vlan_setup_enabled', 'manage_primary_nic')
if not all(config.getboolean(section, key, fallback=False) for key in keys):
    if not config.has_section(section):
        config.add_section(section)
    for key in keys:
        config.set(section, key, 'true')
    with path.open('w') as output:
        config.write(output)
    print('changed')
PY
)
if [ "$GUEST_CONFIG_CHANGED" = changed ]; then
  # New images run the core agent as a plugin. Starting the legacy service
  # alongside it would leave two agents managing the same interfaces.
  if systemctl is-active --quiet google-guest-agent-manager.service; then
    systemctl restart google-guest-agent-manager.service
  else
    systemctl restart google-guest-agent.service
  fi
fi
PRIMARY_MAC=$(curl -fsS --max-time 10 -H "Metadata-Flavor: Google" \
  http://metadata.google.internal/computeMetadata/v1/instance/network-interfaces/0/mac)
PRIMARY_IFACE=""
for path in /sys/class/net/*; do
  if [ "$(cat "$path/address")" = "$PRIMARY_MAC" ]; then
    PRIMARY_IFACE=$(basename "$path")
    break
  fi
done
[ -n "$PRIMARY_IFACE" ] || { echo "ERROR: Cannot find Google's primary NIC" >&2; exit 1; }

# Debian's wildcard Netplan configuration wins over the guest agent's NIC
# configuration, hiding its VLAN declarations. Keep a backup, but only retire
# the fallback after the agent has written its replacement for the primary NIC.
if [ -f /etc/netplan/90-default.yaml ]; then
  for _ in $(seq 1 30); do
    [ -s "/run/systemd/network/10-netplan-$PRIMARY_IFACE.network" ] && break
    sleep 1
  done
  [ -s "/run/systemd/network/10-netplan-$PRIMARY_IFACE.network" ] || {
    echo "ERROR: Google guest agent has not configured the primary NIC" >&2
    exit 1
  }
  mv /etc/netplan/90-default.yaml /etc/netplan/90-default.yaml.disabled
  netplan apply
fi

# Reconfiguration can briefly remove the primary address. Wait for its address
# family before downloading; otherwise curl can stall on an unusable IPv4 route.
/usr/lib/systemd/systemd-networkd-wait-online --interface="$PRIMARY_IFACE:routable" \
  --${leader_ipv6 != "" ? "ipv6" : "ipv4"} --timeout=60

# Keep replies from the leader address on its Dynamic NIC. Networkd manages
# the source rule and learned routes; detaching the NIC removes its routes.
systemctl is-active --quiet systemd-networkd || {
  echo "ERROR: Leader routing requires systemd-networkd (the Debian 13 default)" >&2
  exit 1
}

# Google generates networkd files directly or through Netplan. Drop-ins keep
# its MAC, MTU and DHCP configuration intact. VLAN 2 is Nstance's leader NIC.
for config in "10-netplan-gcp.$PRIMARY_IFACE.2" "10-netplan-a-gcp.$PRIMARY_IFACE.2" "20-gcp.$PRIMARY_IFACE.2-google-guest-agent"; do
  mkdir -p "/etc/systemd/network/$config.network.d"
  cat > "/etc/systemd/network/$config.network.d/90-nstance-routing.conf" <<'NETWORK'
# Nstance <https://nstance.dev>
# Copyright The Nstance Authors
# SPDX-License-Identifier: Apache-2.0

%{ if leader_ipv6 != "" ~}
[IPv6AcceptRA]
RouteTable=102
UseDNS=false

# Nstance adds the missing default through the router learned in this table.

[RoutingPolicyRule]
From=${leader_ipv6}/128
%{ else ~}
[DHCPv4]
RouteTable=102
UseDNS=false
UseNTP=false

# Google supplies subnet routes over DHCP, but no default route for this NIC.
[Route]
Destination=0.0.0.0/0
Gateway=${leader_ipv4_gateway}
GatewayOnLink=true
Table=102

[RoutingPolicyRule]
From=${leader_ipv4}/32
%{ endif ~}
Table=102
Priority=102
NETWORK
done
networkctl reload
%{ endif ~}

# Create data directory
mkdir -p /var/lib/nstance-server

# Get instance ID
%{ if provider == "google" ~}
INSTANCE_ID=$(curl -sf -H "Metadata-Flavor: Google" http://metadata.google.internal/computeMetadata/v1/instance/name || true)
%{ else ~}
INSTANCE_ID=$(cat /var/lib/cloud/data/instance-id 2>/dev/null || true)
%{ endif ~}
if [ -z "$INSTANCE_ID" ]; then
  echo "ERROR: Failed to determine instance ID"
  exit 1
fi

# Determine download URL
BINARY_URL="${binary_url}"
if [ -n "$BINARY_URL" ]; then
  echo "Using fixed binary URL..."
  DOWNLOAD_URL="$BINARY_URL"
else
  VERSION="${nstance_version}"
  GITHUB_REPO="${github_repo}"

  if [ "$VERSION" = "latest" ]; then
    echo "Fetching latest release..."
    VERSION=$(curl -fsSL "https://api.github.com/repos/$GITHUB_REPO/releases/latest" | python3 -c 'import json, sys; print(json.load(sys.stdin)["tag_name"])')
  fi

  echo "Installing nstance-server $VERSION..."
  DOWNLOAD_URL="https://github.com/$GITHUB_REPO/releases/download/$VERSION/nstance-server_$${VERSION#v}_linux_$ARCH.tar.gz"
fi

# Download and extract
echo "Downloading from: $DOWNLOAD_URL"
curl -fsSL "$DOWNLOAD_URL" | tar -xz -C /usr/local/bin nstance-server
chmod +x /usr/local/bin/nstance-server

# Create the shared socket group and unprivileged proxy user.
getent group nstance >/dev/null || groupadd --system nstance
id -u nstance-proxy >/dev/null 2>&1 ||
  useradd --system --gid nstance --no-create-home --shell /usr/sbin/nologin nstance-proxy

# Create systemd service
cat > /etc/systemd/system/nstance-server.service <<SYSTEMD
[Unit]
Description=Nstance Server
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
Group=nstance
Environment=NSTANCE_PROVIDER=${provider}
Environment=AWS_REGION=${aws_region}
Environment=GOOGLE_PROJECT=${google_project}
ExecStart=/usr/local/bin/nstance-server --storage ${storage} --bucket ${bucket} --shard ${shard} --id $INSTANCE_ID --cachedir /var/lib/nstance-server/cache
Restart=always
RestartSec=5
TimeoutStopSec=15
StandardOutput=journal
StandardError=journal

# Hardening
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
RuntimeDirectory=nstance
RuntimeDirectoryMode=0750
ReadWritePaths=/var/lib/nstance-server

[Install]
WantedBy=multi-user.target
SYSTEMD

# The proxy reads listener configuration only through the server's Unix socket.
cat > /etc/systemd/system/nstance-proxy.service <<'SYSTEMD'
[Unit]
Description=Nstance Wake Proxy
Requires=nstance-server.service
After=nstance-server.service
PartOf=nstance-server.service

[Service]
Type=simple
User=nstance-proxy
Group=nstance
ExecStart=/usr/local/bin/nstance-server proxy
Restart=always
RestartSec=5
TimeoutStopSec=35
NoNewPrivileges=true
CapabilityBoundingSet=
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6
InaccessiblePaths=/var/lib/nstance-server -/var/lib/cloud
# Block AWS and Google metadata endpoints, including their IPv6 addresses.
IPAddressDeny=169.254.169.254/32 fd00:ec2::254/128 fd20:ce::254/128

[Install]
WantedBy=multi-user.target
SYSTEMD

# Enable and start both services.
systemctl daemon-reload
systemctl enable --now nstance-server nstance-proxy

echo "=== Userdata Script Completed at $(date) ==="
