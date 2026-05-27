ephemeral "tls_private_key" "cyclecloud_ephemeral" {
  algorithm = "ED25519"
}

ephemeral "tls_public_key" "cyclecloud_ephemeral" {
  private_key_openssh = ephemeral.tls_private_key.cyclecloud_ephemeral.private_key_openssh
}

resource "azurerm_key_vault" "cyclecloud" {
  location                      = var.location
  name                          = substr("${local.naming_token}kv", 0, 24)
  public_network_access_enabled = true
  rbac_authorization_enabled    = true
  resource_group_name           = azurerm_resource_group.cyclecloud.name
  sku_name                      = "standard"
  soft_delete_retention_days    = 7
  tags                          = local.common_tags
  tenant_id                     = data.azurerm_client_config.current.tenant_id

  # Default-deny + bypass=AzureServices keeps the data plane reachable
  # only from the operator (caller IP + var.allowed_ips) and from the VM
  # via its private endpoint. AzureServices bypass is required so the
  # azurerm provider's data-plane reads work via Microsoft-hosted control
  # plane in addition to the operator IP.
  network_acls {
    bypass         = "AzureServices"
    default_action = "Deny"
    ip_rules       = local.allowed_source_ips
  }
}

# The caller needs Key Vault Administrator on the new vault before any
# secret writes will succeed; ARM RBAC propagation can lag a minute or so
# after the role assignment is created, hence the sleep.
resource "time_sleep" "kv_rbac_propagation" {
  depends_on = [azurerm_role_assignment.key_vault]

  create_duration = "60s"
}

resource "azurerm_key_vault_secret" "private_key" {
  depends_on = [time_sleep.kv_rbac_propagation]

  key_vault_id     = azurerm_key_vault.cyclecloud.id
  name             = "${local.naming_token}-cc-private-key"
  value_wo         = ephemeral.tls_private_key.cyclecloud_ephemeral.private_key_openssh
  value_wo_version = 1
}

resource "azurerm_key_vault_secret" "public_key" {
  depends_on = [time_sleep.kv_rbac_propagation]

  key_vault_id     = azurerm_key_vault.cyclecloud.id
  name             = "${local.naming_token}-cc-public-key"
  value_wo         = ephemeral.tls_public_key.cyclecloud_ephemeral.public_key_openssh
  value_wo_version = 1
}

resource "random_password" "cyclecloud_admin" {
  length           = 24
  override_special = "!@#%^*()-_=+"
  special          = true
}

resource "azurerm_key_vault_secret" "cyclecloud_admin_password" {
  depends_on = [time_sleep.kv_rbac_propagation]

  key_vault_id     = azurerm_key_vault.cyclecloud.id
  name             = "${local.naming_token}-cc-admin-password"
  value_wo         = random_password.cyclecloud_admin.result
  value_wo_version = 1
}