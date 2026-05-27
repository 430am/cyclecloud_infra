# cyclecloud_infra

Terraform that deploys an [Azure CycleCloud](https://learn.microsoft.com/azure/cyclecloud/)
server VM (Rocky Linux 8) into an **existing** Azure subscription and
virtual network, along with the supporting Key Vault, Log Analytics +
AMPLS, locker storage account, private endpoints, and IAM plumbing that
CycleCloud needs to manage compute resources in the same subscription.

Adapted from [`430am/cyclecloud_as_code`](https://github.com/430am/cyclecloud_as_code)
(Ubuntu 24.04, greenfield VNet). The key differences here are:

- **Rocky Linux 8** server image (`resf/rockylinux-x86_64/8-base`) with
  cloud-init ported from `apt` to `dnf` / `rpm`.
- **Existing VNet** consumed via data sources; subnets are added to the
  caller's VNet rather than a new one being created.
- **No Bastion / no public IP** on the server VM — access is via the
  existing VNet (or whatever connectivity the caller already has into
  it).

> **Scope:** developer / lab environment. Not production-hardened
> (single region, no HA, NSG only on the server subnet).

## What it deploys

| File | Purpose |
|------|---------|
| [terraform/main.tf](terraform/main.tf) | New resource group (`<naming>-rg`) + the `random_pet` fallback used when `application_name` is empty. |
| [terraform/data.tf](terraform/data.tf) | Caller AAD identity, target subscription, **existing** RG + VNet, ipify operator-IP lookup, KV-secret read-back. |
| [terraform/network.tf](terraform/network.tf) | Three /24 subnets (`cluster`, `private_endpoint`, `server`) added to the existing VNet; NSG on the server subnet allowing 22/8080 from VirtualNetwork and the operator IP list. |
| [terraform/natgateway.tf](terraform/natgateway.tf) | NAT Gateway + public IP, attached to the `cluster` and `server` subnets so package installs / cluster nodes have deterministic egress. |
| [terraform/keyvault.tf](terraform/keyvault.tf) | RBAC-mode Key Vault holding an ephemeral ED25519 SSH key pair (write-only secrets) and an auto-generated CycleCloud web-UI admin password. Default-deny firewall with caller IPs + AzureServices bypass. |
| [terraform/locker.tf](terraform/locker.tf) | Dedicated locker storage account (LRS, RBAC-only, public network disabled) with a private `cyclecloud` container. |
| [terraform/monitor.tf](terraform/monitor.tf) | Log Analytics workspace + linked monitoring storage account + diagnostic settings for KV / VM / monitoring SA / locker SA. |
| [terraform/private_endpoints.tf](terraform/private_endpoints.tf) | Private DNS zones (vnet-linked), AMPLS scope, PEs for Key Vault, monitoring SA (blob + table), locker SA (blob), and AMPLS. |
| [terraform/roles.tf](terraform/roles.tf) | Custom `CycleCloud Orchestrator Role <naming>` at subscription scope, assigned to the VM's system-assigned MI and the user-assigned identity. KV Administrator for the caller; KV Secrets User + Storage Blob Data Contributor for the VM identity. |
| [terraform/cyclecloud.tf](terraform/cyclecloud.tf) | Rocky 8 VM, NIC in the `server` subnet, SystemAssigned + UserAssigned identity, cloud-init from [scripts/build/cloud-config.yaml.tftpl](scripts/build/cloud-config.yaml.tftpl), AzureMonitorLinuxAgent extension. Explicit `depends_on` against the Key Vault private endpoint so cloud-init's first DNS lookup of the vault resolves to the PE, not the deny-by-default public endpoint. |
| [scripts/build/cloud-config.yaml.tftpl](scripts/build/cloud-config.yaml.tftpl) | cloud-init: stops `dnf-makecache.timer` in `bootcmd` to avoid an rpm-lock race, waits for `/var/lib/rpm/.rpm.lock` to be free, pre-imports the Rocky + Microsoft GPG keys with retry, installs OpenJDK 8 + `python3.11` (needed for the CycleCloud CLI installer) + Azure CLI + `cyclecloud8` from the Microsoft `yumrepos/*` channels, sets SELinux permissive for the install, runs the bootstrap script. `firewalld` is intentionally not used — the server-subnet NSG already restricts 22/8080. |
| [scripts/build/cc-bootstrap.sh.tftpl](scripts/build/cc-bootstrap.sh.tftpl) | bash bootstrap rendered to `/usr/local/sbin/cc-bootstrap.sh` — fetches admin password + SSH public key from Key Vault via managed identity (with a resolver-cache-flushing retry loop for PE A-record propagation), bypasses the web wizard via `account_data.json`, runs `cyclecloud initialize` + `cyclecloud account create`, restores SELinux to enforcing, drops `/var/lib/cc-bootstrap.done` on success. |
| [scripts/post/downloadSSH.sh](scripts/post/downloadSSH.sh) | Convenience: pull the generated SSH private key from Key Vault to `~/.ssh/cyclecloud.pem`. |

## Prerequisites

- Terraform ~> 1.15, Azure CLI logged in.
- Owner (or sufficient custom permissions) on the target subscription —
  the deployment creates a custom role definition and several role
  assignments at subscription scope.
- An existing resource group and virtual network in the target
  subscription, in the region you intend to deploy to.
- The VNet's **first address prefix must be /22 or larger** (a
  `postcondition` on the `azurerm_virtual_network` data source enforces
  this at plan time). The first three /24s of that prefix must be free —
  they're carved into the `cluster`, `private_endpoint` and `server`
  subnets at plan time.

## Subnet layout

The first prefix of the existing VNet (read directly from the
`azurerm_virtual_network` data source) is carved into three /24s via
`cidrsubnet`. With a /22 VNet at `172.19.64.0/22`:

| Subnet | Prefix (example /22) | Purpose |
|---|---|---|
| `cluster` | `172.19.64.0/24` | CycleCloud-managed compute nodes. |
| `private_endpoint` | `172.19.65.0/24` | All `azurerm_private_endpoint` NICs. |
| `server` | `172.19.66.0/24` | CycleCloud server VM NIC. NSG-protected. |

Larger VNets (/21, /20, …) work too — the same three /24s are taken from
the start of the first prefix and the rest is left untouched.

## Quickstart

```bash
# 1. Configure: copy the example tfvars and fill in subscription + VNet.
cp scripts/environments/example.tfvars.hcl scripts/environments/local.tfvars.hcl
$EDITOR scripts/environments/local.tfvars.hcl

# 2. Authenticate to Azure.
az login
export ARM_SUBSCRIPTION_ID=<your-sub-id>

# 3. Deploy.
cd terraform
terraform init
terraform apply -var-file=../scripts/environments/local.tfvars.hcl
```

`terraform apply` returns as soon as the VM resource is created — the
in-VM bootstrap then runs for ~10–15 minutes. Tail
`/var/log/cc-bootstrap.log` on the VM (via `az vm run-command invoke` or
SSH) to follow progress; the sentinel file `/var/lib/cc-bootstrap.done`
indicates success.

For a full stage-by-stage walkthrough of what runs on the VM (and
why each stage is shaped the way it is), see
[docs/bootstrap.md](docs/bootstrap.md).

## Post-deploy

```bash
# Retrieve the generated SSH private key from Key Vault.
./scripts/post/downloadSSH.sh

# SSH into the server using the VM's private IP (reachable from inside
# the existing VNet).
ssh -i ~/.ssh/cyclecloud.pem ccadmin@$(terraform -chdir=terraform output -raw cyclecloud_private_ip)

# Web UI: http://<private-ip>:8080 from inside the VNet.
# Username: ccadmin
# Password: az keyvault secret show \
#   --vault-name "$(terraform -chdir=terraform output -raw key_vault_name)" \
#   --name      "$(terraform -chdir=terraform output -raw admin_password_secret_name)" \
#   --query value -o tsv
```

## Known gaps

- The CycleCloud web UI only listens on HTTP 8080 (the `cyclecloud8` RPM
  doesn't ship a TLS keystore). For production use, terminate TLS in
  front of the VM.
- No Azure Bastion or public IP on the server VM — the caller is
  expected to have existing connectivity into the VNet (VPN, ExpressRoute,
  peering, jump host).
- Files-share (NFSv4.1 `sched` / `shared`) from the upstream repo is
  intentionally omitted; add it back if the downstream Slurm scheduler
  needs shared state.

## Troubleshooting

All bootstrap output lands in `/var/log/cloud-init-output.log` (everything
cloud-init runs) and `/var/log/cc-bootstrap.log` (just the bash
bootstrap, with `[ISO-8601] stage N: ...` headers). Two sentinels in
`/var/lib`:

| File | Meaning |
|------|---------|
| `/var/lib/cc-bootstrap.done` | Bootstrap completed end-to-end. |
| `/var/lib/cc-bootstrap.failed` | Bootstrap failed; check the log for the last stage logged before the FATAL line. |

If the bootstrap fails partway through, fix the underlying issue, then
remove the sentinel and re-run the script directly — it's idempotent:

```bash
sudo rm -f /var/lib/cc-bootstrap.failed /var/lib/cc-bootstrap.done
sudo /usr/local/sbin/cc-bootstrap.sh
```

Failure modes that were observed during development and are now guarded
against (see [docs/bootstrap.md](docs/bootstrap.md) for details):

- `Error: GPG check FAILED` / `can't create transaction lock on /var/lib/rpm/.rpm.lock` — `dnf-makecache.timer` racing the `packages:` module.
- `python3: can't open file '/tmp/cyclecloud/cyclecloud-cli-installer/install.py'` — the `packages:` module failed mid-way and `unzip` was never installed.
- `CycleCloud requires Python 3.8.0 or later, found: 3.6.8` — installer invoked with the Rocky 8 system python.
- `Client address is not authorized and caller is not a trusted service` from `az keyvault secret show` — KV private endpoint A record not yet visible to the VM's resolver.
