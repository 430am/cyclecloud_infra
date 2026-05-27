# Example tfvars for deploying CycleCloud into an existing virtual
# network. Copy to environments/local.tfvars.hcl and edit. Do NOT commit
# real credentials, subscription IDs, or operator IP addresses.
#
# ---------------------------------------------------------------------------
# Provider credentials (azurerm provider env vars, NOT Terraform inputs)
# ---------------------------------------------------------------------------
# Skip the CLIENT_* pair entirely if you authenticate via `az login`.
# Export before running terraform, e.g.:
#
#   set -a; source environments/local.tfvars.hcl; set +a
#
# ARM_SUBSCRIPTION_ID = "00000000-0000-0000-0000-000000000000"
# ARM_TENANT_ID       = "00000000-0000-0000-0000-000000000000"
# ARM_CLIENT_ID       = "00000000-0000-0000-0000-000000000000"
# ARM_CLIENT_SECRET   = "replace-with-client-secret"

# ---------------------------------------------------------------------------
# Required: target subscription + existing VNet
# ---------------------------------------------------------------------------
subscription_id      = "00000000-0000-0000-0000-000000000000"
tenant_id            = "00000000-0000-0000-0000-000000000000"
resource_group_name  = "rg-existing-network"   # RG that owns the VNet
virtual_network_name = "vnet-existing"

# The VNet's first address prefix is carved into three /24s
# (cluster, private_endpoint, server) at plan time; the prefix must be
# /22 or larger (a postcondition on the VNet data source enforces
# this). The prefix itself is read from the data source -- you do not
# need to declare it here.

# ---------------------------------------------------------------------------
# Optional: naming + region
# ---------------------------------------------------------------------------
# Leave application_name empty to fall back to a random_pet token (good
# for parallel lab deploys). Set it to a stable string for shared envs.
# application_name = "ccdev"
location           = "eastus2"

# ---------------------------------------------------------------------------
# Optional: extra operator IPs allowed on KV firewall + server NSG
# ---------------------------------------------------------------------------
# The host running terraform is auto-detected via ipify and added
# automatically; only add entries here for teammates / CI runners / jump
# hosts. Bare IPs are normalized to /32.
# allowed_ips = ["203.0.113.10", "198.51.100.0/24"]

# ---------------------------------------------------------------------------
# Optional: VM SKU + tags
# ---------------------------------------------------------------------------
# vm_size = "Standard_D4ds_v5"
# tags = {
#   managed_by  = "terraform"
#   project     = "cyclecloud testing"
#   workload    = "Azure CycleCloud"
#   owner       = "your-team"
# }
