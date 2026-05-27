resource "azurerm_private_dns_zone" "zones" {
  for_each = toset(local.private_dns_names)

  name                = each.key
  resource_group_name = azurerm_resource_group.cyclecloud.name
  tags                = local.common_tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "zones" {
  for_each = toset(local.private_dns_names)

  name                  = "${each.key}-link"
  private_dns_zone_name = each.key
  resource_group_name   = azurerm_resource_group.cyclecloud.name
  virtual_network_id    = data.azurerm_virtual_network.current.id
}

resource "azurerm_monitor_private_link_scope" "ampls" {
  ingestion_access_mode = "PrivateOnly"
  name                  = "${local.naming_token}-ampls"
  resource_group_name   = azurerm_resource_group.cyclecloud.name
}

resource "azurerm_monitor_private_link_scoped_service" "ampls" {
  # Both this resource and azurerm_log_analytics_linked_storage_account.monitoring
  # mutate the same LA workspace. Running them in parallel produces
  # `ConflictingConcurrentWriteNotAllowed` (409) from the LA control
  # plane, so serialize by waiting for the linked storage account first.
  depends_on = [azurerm_log_analytics_linked_storage_account.monitoring]

  linked_resource_id  = azurerm_log_analytics_workspace.monitoring.id
  name                = "${local.naming_token}-ampls-svc"
  resource_group_name = azurerm_resource_group.cyclecloud.name
  scope_name          = azurerm_monitor_private_link_scope.ampls.name
}

# AMPLS scope provisioning lags after the API returns; sleep before
# attaching the private endpoint.
resource "time_sleep" "ampls_wait" {
  depends_on = [azurerm_monitor_private_link_scope.ampls]

  create_duration = "60s"
}

resource "azurerm_private_endpoint" "ampls" {
  depends_on = [time_sleep.ampls_wait]

  location            = var.location
  name                = "${local.naming_token}-pe-ampls"
  resource_group_name = azurerm_resource_group.cyclecloud.name
  subnet_id           = azurerm_subnet.cyclecloud["private_endpoint"].id
  tags                = local.common_tags

  private_dns_zone_group {
    name                 = "${local.naming_token}-pdzg-ampls"
    private_dns_zone_ids = [for zone in local.ampls_private_dns_zones : azurerm_private_dns_zone.zones[zone].id]
  }

  private_service_connection {
    is_manual_connection           = false
    name                           = "${local.naming_token}-psc-ampls"
    private_connection_resource_id = azurerm_monitor_private_link_scope.ampls.id
    subresource_names              = ["azuremonitor"]
  }
}

resource "azurerm_private_endpoint" "key_vault" {
  location            = var.location
  name                = "${local.naming_token}-pe-kv"
  resource_group_name = azurerm_resource_group.cyclecloud.name
  subnet_id           = azurerm_subnet.cyclecloud["private_endpoint"].id
  tags                = local.common_tags

  private_dns_zone_group {
    name                 = "${local.naming_token}-pdzg-kv"
    private_dns_zone_ids = [azurerm_private_dns_zone.zones["privatelink.vaultcore.azure.net"].id]
  }

  private_service_connection {
    is_manual_connection           = false
    name                           = "${local.naming_token}-psc-kv"
    private_connection_resource_id = azurerm_key_vault.cyclecloud.id
    subresource_names              = ["vault"]
  }
}

resource "azurerm_private_endpoint" "monitoring_blob" {
  location            = var.location
  name                = "${local.naming_token}-pe-mon-blob"
  resource_group_name = azurerm_resource_group.cyclecloud.name
  subnet_id           = azurerm_subnet.cyclecloud["private_endpoint"].id
  tags                = local.common_tags

  private_dns_zone_group {
    name                 = "${local.naming_token}-pdzg-mon-blob"
    private_dns_zone_ids = [azurerm_private_dns_zone.zones["privatelink.blob.core.windows.net"].id]
  }

  private_service_connection {
    is_manual_connection           = false
    name                           = "${local.naming_token}-psc-mon-blob"
    private_connection_resource_id = azurerm_storage_account.monitoring.id
    subresource_names              = ["blob"]
  }
}

resource "azurerm_private_endpoint" "monitoring_table" {
  location            = var.location
  name                = "${local.naming_token}-pe-mon-table"
  resource_group_name = azurerm_resource_group.cyclecloud.name
  subnet_id           = azurerm_subnet.cyclecloud["private_endpoint"].id
  tags                = local.common_tags

  private_dns_zone_group {
    name                 = "${local.naming_token}-pdzg-mon-table"
    private_dns_zone_ids = [azurerm_private_dns_zone.zones["privatelink.table.core.windows.net"].id]
  }

  private_service_connection {
    is_manual_connection           = false
    name                           = "${local.naming_token}-psc-mon-table"
    private_connection_resource_id = azurerm_storage_account.monitoring.id
    subresource_names              = ["table"]
  }
}

# Dedicated blob private endpoint for the CycleCloud locker storage
# account. Keeps locker traffic on its own NIC / DNS entry rather than
# sharing the monitoring SA's PE.
resource "azurerm_private_endpoint" "locker_blob" {
  location            = var.location
  name                = "${local.naming_token}-pe-locker-blob"
  resource_group_name = azurerm_resource_group.cyclecloud.name
  subnet_id           = azurerm_subnet.cyclecloud["private_endpoint"].id
  tags                = local.common_tags

  private_dns_zone_group {
    name                 = "${local.naming_token}-pdzg-locker-blob"
    private_dns_zone_ids = [azurerm_private_dns_zone.zones["privatelink.blob.core.windows.net"].id]
  }

  private_service_connection {
    is_manual_connection           = false
    name                           = "${local.naming_token}-psc-locker-blob"
    private_connection_resource_id = azurerm_storage_account.locker.id
    subresource_names              = ["blob"]
  }
}