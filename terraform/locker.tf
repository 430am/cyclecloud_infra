# Dedicated locker storage account for CycleCloud cluster templates and
# project blobs. Kept separate from the monitoring SA so locker churn
# doesn't pollute diagnostic logs and the VM identity's blob-data role
# stays scoped to one account. Public network access is disabled; the VM
# reaches it through the locker_blob private endpoint.
resource "azurerm_storage_account" "locker" {
  account_replication_type        = "LRS"
  account_tier                    = "Standard"
  allow_nested_items_to_be_public = false
  location                        = var.location
  name                            = substr("${local.naming_token_compact}locker", 0, 24)
  public_network_access_enabled   = false
  resource_group_name             = azurerm_resource_group.cyclecloud.name
  shared_access_key_enabled       = false
  tags                            = local.common_tags
}

resource "azurerm_storage_container" "locker" {
  container_access_type = "private"
  name                  = "cyclecloud"
  storage_account_id    = azurerm_storage_account.locker.id
}

resource "azurerm_monitor_diagnostic_setting" "locker_blob" {
  log_analytics_workspace_id = azurerm_log_analytics_workspace.monitoring.id
  name                       = "${local.naming_token}-diag-locker-blob"
  target_resource_id         = "${azurerm_storage_account.locker.id}/blobServices/default"

  enabled_log {
    category = "StorageRead"
  }

  enabled_log {
    category = "StorageWrite"
  }

  enabled_log {
    category = "StorageDelete"
  }

  enabled_metric {
    category = "Transaction"
  }
}
