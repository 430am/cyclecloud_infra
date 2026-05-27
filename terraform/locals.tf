locals {
  # Naming token used as leading `<product>` segment in every resource
  # name. Falls back to `random_pet.naming.id` when `var.application_name`
  # is left empty (default).
  naming_token         = coalesce(var.application_name, random_pet.naming.id)
  naming_token_compact = replace(local.naming_token, "-", "")

  common_tags = merge(var.tags, {
    deployed_by = data.azuread_user.current_user.display_name
  })

  # The operator's live public IP is auto-detected via ipify and merged
  # into the configured allow-list. Bare IPs are normalized to /32 so they
  # can be used directly in Azure firewall rules.
  detected_ip = trimspace(data.http.detected_ip.response_body)
  allowed_source_ips = distinct([
    for ip in concat(var.allowed_ips, [local.detected_ip]) :
    strcontains(ip, "/") ? ip : "${ip}/32"
    if length(trimspace(ip)) > 0
  ])

  # Subnets are carved out of the first prefix of the existing VNet,
  # read directly from the azurerm_virtual_network data source. A
  # postcondition on that data source asserts the prefix is /22 or
  # larger so the three /24s below always fit; the caller is still
  # responsible for ensuring those /24s aren't already in use.
  base_cidr               = data.azurerm_virtual_network.current.address_space[0]
  cluster_subnet          = cidrsubnet(local.base_cidr, 2, 0)
  private_endpoint_subnet = cidrsubnet(local.base_cidr, 2, 1)
  server_subnet           = cidrsubnet(local.base_cidr, 2, 2)

  subnets = {
    cluster          = local.cluster_subnet
    private_endpoint = local.private_endpoint_subnet
    server           = local.server_subnet
  }

  server_inbound_ports = ["22", "8080"]

  # All private DNS zones we create + link to the existing VNet. AMPLS
  # needs a subset (the monitor / opinsights / agentsvc zones plus blob
  # and table for the linked storage account).
  private_dns_names = [
    "privatelink.agentsvc.azure-automation.net",
    "privatelink.blob.core.windows.net",
    "privatelink.monitor.azure.com",
    "privatelink.ods.opinsights.azure.com",
    "privatelink.oms.opinsights.azure.com",
    "privatelink.table.core.windows.net",
    "privatelink.vaultcore.azure.net",
  ]

  ampls_private_dns_zones = [
    "privatelink.agentsvc.azure-automation.net",
    "privatelink.blob.core.windows.net",
    "privatelink.monitor.azure.com",
    "privatelink.ods.opinsights.azure.com",
    "privatelink.oms.opinsights.azure.com",
    "privatelink.table.core.windows.net",
  ]
}