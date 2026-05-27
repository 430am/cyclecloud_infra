data "azuread_user" "current_user" {
  object_id = data.azurerm_client_config.current.object_id
}

data "azurerm_client_config" "current" {}

data "azurerm_subscription" "current" {
  subscription_id = var.subscription_id
}

# The caller-supplied VNet that we deploy CycleCloud's subnets, NSGs,
# private endpoints and the server VM into. The VNet (and the RG it lives
# in) must already exist; we only read it.
data "azurerm_resource_group" "virtual_network" {
  name = var.resource_group_name
}

data "azurerm_virtual_network" "current" {
  name                = var.virtual_network_name
  resource_group_name = data.azurerm_resource_group.virtual_network.name

  # The first prefix of the VNet is carved into three /24s
  # (cluster, private_endpoint, server) by cidrsubnet() in locals.tf.
  # A /22 leaves exactly four /24s -- three for us plus one for the
  # caller -- so anything smaller (numerically greater) than /22 cannot
  # accommodate the layout. Anything /22 or larger (e.g. /21, /20) is
  # fine; the caller is still responsible for ensuring the first three
  # /24s of the first prefix are not already in use.
  lifecycle {
    postcondition {
      condition     = tonumber(split("/", self.address_space[0])[1]) <= 22
      error_message = "The first address prefix of the supplied VNet (${self.name}) must be /22 or larger to fit the cluster, private_endpoint and server /24 subnets. Got: ${self.address_space[0]}."
    }
  }
}

data "http" "detected_ip" {
  url = "https://api.ipify.org"

  retry {
    attempts     = 3
    max_delay_ms = 2000
    min_delay_ms = 500
  }
}

# Read the SSH public key back out of Key Vault. The matching secret is
# written with value_wo so the cleartext never lands in state; this data
# source is the only way to surface the value for the VM admin_ssh_key
# and the cloud-init account_data.json payload.
data "azurerm_key_vault_secret" "public_key" {
  depends_on = [azurerm_key_vault_secret.public_key]

  key_vault_id = azurerm_key_vault.cyclecloud.id
  name         = azurerm_key_vault_secret.public_key.name
}