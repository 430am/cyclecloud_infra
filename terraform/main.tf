resource "random_pet" "naming" {
  length    = 2
  separator = ""
}

resource "azurerm_resource_group" "cyclecloud" {
  location = var.location
  name     = "${local.naming_token}-rg"
  tags     = local.common_tags
}