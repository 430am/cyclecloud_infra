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
| [terraform/cyclecloud.tf](terraform/cyclecloud.tf) | Rocky 8 VM, NIC in the `server` subnet, SystemAssigned + UserAssigned identity, cloud-init from [scripts/build/cloud-config.yaml.tftpl](scripts/build/cloud-config.yaml.tftpl), AzureMonitorLinuxAgent extension. |
| [scripts/build/cloud-config.yaml.tftpl](scripts/build/cloud-config.yaml.tftpl) | cloud-init: installs OpenJDK 8 + Azure CLI + `cyclecloud8` from the Microsoft `yumrepos/*` channels, opens 8080 in firewalld, sets SELinux permissive for the install, runs the bootstrap script. |
| [scripts/build/cc-bootstrap.sh.tftpl](scripts/build/cc-bootstrap.sh.tftpl) | bash bootstrap rendered to `/usr/local/sbin/cc-bootstrap.sh` — fetches admin password + SSH public key from Key Vault via managed identity, bypasses the web wizard via `account_data.json`, runs `cyclecloud initialize` + `cyclecloud account create`, restores SELinux to enforcing, drops `/var/lib/cc-bootstrap.done` on success. |
| [scripts/post/downloadSSH.sh](scripts/post/downloadSSH.sh) | Convenience: pull the generated SSH private key from Key Vault to `~/.ssh/cyclecloud.pem`. |

## Prerequisites

- Terraform ~> 1.15, Azure CLI logged in.
- Owner (or sufficient custom permissions) on the target subscription —
  the deployment creates a custom role definition and several role
  assignments at subscription scope.
- An existing resource group and virtual network in the target
  subscription, in the region you intend to deploy to.
- The first prefix of the VNet (default `172.19.64.0/22`) must have
  three /24s free: `x.x.0/24`, `x.x.1/24`, `x.x.2/24`.

## Subnet layout

`var.vnet_address_space[0]` is carved into three /24s via `cidrsubnet`:

| Subnet | Prefix (default VNet) | Purpose |
|---|---|---|
| `cluster` | `172.19.64.0/24` | CycleCloud-managed compute nodes. |
| `private_endpoint` | `172.19.65.0/24` | All `azurerm_private_endpoint` NICs. |
| `server` | `172.19.66.0/24` | CycleCloud server VM NIC. NSG-protected. |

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
