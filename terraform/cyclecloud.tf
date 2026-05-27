# Marketplace agreement is required for the Rocky Linux 8 image even
# though it's a free SKU; accepting it via the provider keeps the
# deployment idempotent across subscriptions.
resource "azurerm_marketplace_agreement" "rocky" {
  offer     = "rockylinux-x86_64"
  plan      = "8-base"
  publisher = "resf"
}

# cloud-init bundle: the bash bootstrap is rendered first and then
# inlined into the cloud-config YAML via the `bootstrap_script` template
# variable. The two-step rendering keeps secrets out of cloud-init's
# write_files content (they're fetched from Key Vault by the bootstrap at
# first boot via managed identity).
data "cloudinit_config" "cyclecloud" {
  gzip          = true
  base64_encode = true

  part {
    content_type = "text/cloud-config"
    filename     = "cloud-config.yaml"
    content = templatefile("${path.module}/../scripts/build/cloud-config.yaml.tftpl", {
      admin_user             = var.admin_username
      location               = var.location
      locker_identity_id     = azurerm_user_assigned_identity.cyclecloud.id
      resource_group_name    = azurerm_resource_group.cyclecloud.name
      storage_account_name   = azurerm_storage_account.locker.name
      storage_container_name = azurerm_storage_container.locker.name
      subscription_id        = var.subscription_id
      bootstrap_script = templatefile("${path.module}/../scripts/build/cc-bootstrap.sh.tftpl", {
        admin_user         = var.admin_username
        key_vault_name     = azurerm_key_vault.cyclecloud.name
        pubkey_secret_name = azurerm_key_vault_secret.public_key.name
        pwd_secret_name    = azurerm_key_vault_secret.cyclecloud_admin_password.name
      })
    })
  }
}

resource "azurerm_network_interface" "cyclecloud" {
  location            = var.location
  name                = "${local.naming_token}-nic-cc"
  resource_group_name = azurerm_resource_group.cyclecloud.name
  tags                = local.common_tags

  ip_configuration {
    name                          = "${local.naming_token}-ipconfig-cc"
    private_ip_address_allocation = "Dynamic"
    subnet_id                     = azurerm_subnet.cyclecloud["server"].id
  }
}

resource "azurerm_linux_virtual_machine" "cyclecloud" {
  # The Rocky marketplace agreement is a hard prerequisite. The Key
  # Vault private endpoint is too: cloud-init resolves the vault
  # hostname on first boot and Azure DNS only returns the
  # privatelink (PE) address once the PE -> private DNS zone A record
  # is in place. Without this dependency the VM can boot, resolve the
  # *public* KV endpoint, get cached, and then have every `az keyvault`
  # call rejected by the vault's deny-by-default firewall.
  depends_on = [
    azurerm_marketplace_agreement.rocky,
    azurerm_private_endpoint.key_vault,
  ]

  admin_username        = var.admin_username
  custom_data           = data.cloudinit_config.cyclecloud.rendered
  location              = var.location
  name                  = "${local.naming_token}-vm-cyclecloud"
  network_interface_ids = [azurerm_network_interface.cyclecloud.id]
  resource_group_name   = azurerm_resource_group.cyclecloud.name
  size                  = var.vm_size
  tags                  = local.common_tags

  admin_ssh_key {
    public_key = trimspace(data.azurerm_key_vault_secret.public_key.value)
    username   = var.admin_username
  }

  # Use the Azure-managed boot diagnostics storage account (no
  # storage_account_uri set) so serial console + screenshot are available
  # in the portal without provisioning a dedicated SA.
  boot_diagnostics {}

  # SystemAssigned provides the principal we grant the orchestrator role
  # to. The UAI is also attached so it's available for future cluster
  # nodes / CycleCloud account configuration.
  identity {
    type         = "SystemAssigned, UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.cyclecloud.id]
  }

  os_disk {
    caching              = "ReadWrite"
    name                 = "${local.naming_token}-disk-os"
    storage_account_type = "Premium_LRS"
    disk_size_gb         = 256
  }

  source_image_reference {
    publisher = "resf"
    offer     = "rockylinux-x86_64"
    sku       = "8-base"
    version   = "latest"
  }

  # Marketplace images require matching plan information on the VM
  # resource in addition to the accepted marketplace agreement above.
  plan {
    name      = "8-base"
    product   = "rockylinux-x86_64"
    publisher = "resf"
  }
}

resource "azurerm_virtual_machine_extension" "ama" {
  auto_upgrade_minor_version = true
  automatic_upgrade_enabled  = true
  name                       = "AzureMonitorLinuxAgent"
  publisher                  = "Microsoft.Azure.Monitor"
  type                       = "AzureMonitorLinuxAgent"
  type_handler_version       = "1.41"
  virtual_machine_id         = azurerm_linux_virtual_machine.cyclecloud.id
}