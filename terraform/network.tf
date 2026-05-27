# Subnets must live in the same resource group as their parent VNet, so
# they're created in the caller-supplied RG -- not in the new CycleCloud
# RG that owns everything else.
resource "azurerm_subnet" "cyclecloud" {
  for_each = local.subnets

  address_prefixes     = [each.value]
  name                 = "${local.naming_token}-snet-${each.key}"
  resource_group_name  = data.azurerm_resource_group.virtual_network.name
  virtual_network_name = data.azurerm_virtual_network.current.name
}

resource "azurerm_network_security_group" "server" {
  location            = var.location
  name                = "${local.naming_token}-nsg-server"
  resource_group_name = azurerm_resource_group.cyclecloud.name
  tags                = local.common_tags

  # SSH + CycleCloud web UI from anywhere inside the VNet (lets cluster
  # nodes reach the scheduler/web UI without a public IP).
  security_rule {
    access                     = "Allow"
    destination_address_prefix = "VirtualNetwork"
    destination_port_ranges    = local.server_inbound_ports
    direction                  = "Inbound"
    name                       = "allow-server-ports-from-vnet"
    priority                   = 100
    protocol                   = "Tcp"
    source_address_prefix      = "VirtualNetwork"
    source_port_range          = "*"
  }

  # SSH + CycleCloud web UI from the operator's IP and any caller-allowed
  # CIDRs. Only emitted when at least one operator IP is known (the
  # detected ipify result is always present, so in practice this rule is
  # always created).
  dynamic "security_rule" {
    for_each = length(local.allowed_source_ips) > 0 ? [1] : []

    content {
      access                     = "Allow"
      destination_address_prefix = "*"
      destination_port_ranges    = local.server_inbound_ports
      direction                  = "Inbound"
      name                       = "allow-server-ports-from-operator"
      priority                   = 110
      protocol                   = "Tcp"
      source_address_prefixes    = local.allowed_source_ips
      source_port_range          = "*"
    }
  }
}

resource "azurerm_subnet_network_security_group_association" "server" {
  network_security_group_id = azurerm_network_security_group.server.id
  subnet_id                 = azurerm_subnet.cyclecloud["server"].id
}