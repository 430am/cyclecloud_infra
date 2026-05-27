resource "azurerm_log_analytics_workspace" "monitoring" {
  location            = var.location
  name                = substr("${local.naming_token}-la", 0, 63)
  resource_group_name = azurerm_resource_group.cyclecloud.name
  retention_in_days   = 30
  sku                 = "PerGB2018"
  tags                = local.common_tags

  identity {
    type = "SystemAssigned"
  }
}

resource "azurerm_storage_account" "monitoring" {
  account_replication_type        = "LRS"
  account_tier                    = "Standard"
  allow_nested_items_to_be_public = false
  location                        = var.location
  name                            = substr("${local.naming_token_compact}stmon", 0, 24)
  public_network_access_enabled   = false
  resource_group_name             = azurerm_resource_group.cyclecloud.name
  shared_access_key_enabled       = false
  tags                            = local.common_tags

  # Access is via the private endpoints in private_endpoints.tf; with
  # public network disabled, network_rules is ignored, so it's omitted.
}

# The linked storage account write needs the LA workspace identity to
# have Storage Blob / Table Data Contributor on the SA; ARM RBAC
# propagation can lag, so sleep briefly before creating the link.
resource "time_sleep" "linked_storage_wait" {
  depends_on = [azurerm_role_assignment.monitoring]

  create_duration = "60s"
}

resource "azurerm_log_analytics_linked_storage_account" "monitoring" {
  depends_on = [time_sleep.linked_storage_wait]

  data_source_type    = "Ingestion"
  resource_group_name = azurerm_resource_group.cyclecloud.name
  storage_account_ids = [azurerm_storage_account.monitoring.id]
  workspace_id        = azurerm_log_analytics_workspace.monitoring.id
}

# Diagnostic settings route audit / metric data to the Log Analytics
# workspace for traceability.
resource "azurerm_monitor_diagnostic_setting" "key_vault" {
  log_analytics_workspace_id = azurerm_log_analytics_workspace.monitoring.id
  name                       = "${local.naming_token}-diag-kv"
  target_resource_id         = azurerm_key_vault.cyclecloud.id

  enabled_log {
    category = "AuditEvent"
  }

  enabled_log {
    category = "AzurePolicyEvaluationDetails"
  }

  enabled_metric {
    category = "AllMetrics"
  }
}

resource "azurerm_monitor_diagnostic_setting" "cyclecloud_vm" {
  log_analytics_workspace_id = azurerm_log_analytics_workspace.monitoring.id
  name                       = "${local.naming_token}-diag-vm"
  target_resource_id         = azurerm_linux_virtual_machine.cyclecloud.id

  enabled_metric {
    category = "AllMetrics"
  }
}

resource "azurerm_monitor_diagnostic_setting" "monitoring_blob" {
  log_analytics_workspace_id = azurerm_log_analytics_workspace.monitoring.id
  name                       = "${local.naming_token}-diag-blob"
  target_resource_id         = "${azurerm_storage_account.monitoring.id}/blobServices/default"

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

resource "azurerm_monitor_diagnostic_setting" "monitoring_table" {
  log_analytics_workspace_id = azurerm_log_analytics_workspace.monitoring.id
  name                       = "${local.naming_token}-diag-table"
  target_resource_id         = "${azurerm_storage_account.monitoring.id}/tableServices/default"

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