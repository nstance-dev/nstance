# Nstance Shard Module (Google Cloud)

Deploys a single Nstance shard including firewall rules, server instances (via Managed Instance Groups), shard configuration, and group definitions for agent instance pools.

Set `server_userdata` to use a complete external server image configuration,
including optional proxy and tunnel services. When omitted, the module
uses its built-in nstance-server installer.

Servers use the `nstance-server` subnet; the movable leader address uses a
separate, internal `nstance-leader` subnet.

The built-in userdata configures IPv4 replies to leave through the leader NIC,
without changing the server's default route. Custom userdata must also configure
this source-based routing and include `iproute2`; the server checks the return
route before starting leader services.

With Nstance-managed NAT, servers need direct internet access so they can start
before the NAT instances they manage. The network and shard modules configure
this automatically for `nstance-server`: external IPv4 when IPv4 is enabled,
otherwise external IPv6. With provider-managed NAT, servers use private addresses
and reach the internet through Cloud NAT.

If you reference a subnet using `existing`, or use a server role name other than
`nstance-server`, configure its internet access yourself. Servers must be able to
start before the NAT instances they manage.

## Usage

```hcl
module "shard" {
  source  = "nstance-dev/nstance/google//modules/shard"
  version = "~> 2.0"

  cluster = module.cluster
  account = module.account
  network = module.network

  shard = "us-central1-a"
  zone  = "us-central1-a"

  groups = {
    "default" = {
      "workers" = {
        size        = 1
        subnet_pool = "workers"
      }
    }
  }
}
```

See the [full documentation](https://nstance.dev/docs/reference/opentofu-terraform/) for detailed usage, examples, and architecture.
