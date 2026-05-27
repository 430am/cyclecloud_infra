output "resource_group_name" {
  description = "Resource group that owns the CycleCloud deployment."
  value       = azurerm_resource_group.cyclecloud.name
}

output "cyclecloud_vm_name" {
  description = "Name of the CycleCloud server VM."
  value       = azurerm_linux_virtual_machine.cyclecloud.name
}

output "cyclecloud_private_ip" {
  description = "Private IP of the CycleCloud server NIC; reach the web UI on http://<ip>:8080 from inside the VNet."
  value       = azurerm_network_interface.cyclecloud.private_ip_address
}

output "key_vault_name" {
  description = "Key Vault holding the generated SSH key pair and the CycleCloud web-UI admin password."
  value       = azurerm_key_vault.cyclecloud.name
}

output "admin_password_secret_name" {
  description = "Key Vault secret name for the generated CycleCloud admin password."
  value       = azurerm_key_vault_secret.cyclecloud_admin_password.name
}

output "ssh_private_key_secret_name" {
  description = "Key Vault secret name holding the OpenSSH-formatted private key for the VM admin user."
  value       = azurerm_key_vault_secret.private_key.name
}

output "locker_storage_account" {
  description = "Storage account backing the CycleCloud locker."
  value       = azurerm_storage_account.locker.name
}
