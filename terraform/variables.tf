variable "admin_username" {
  type        = string
  description = "Local Linux account created on the CycleCloud server VM and used as the CycleCloud web-UI admin."
  default     = "ccadmin"
}

variable "allowed_ips" {
  type        = list(string)
  description = <<-EOT
    Additional IPv4 addresses / CIDR blocks allowed on the Key Vault
    firewall and the server-subnet NSG (ports 22/8080 inbound). The live
    IP address of the host running Terraform is auto-detected via ipify
    and merged into the list at plan time, so this variable only needs
    entries for teammates / CI runners / jump hosts. Bare IPs are
    normalized to /32 automatically.
  EOT
  default     = []

  validation {
    condition = alltrue([
      for ip in var.allowed_ips :
      can(regex("^([0-9]{1,3}\\.){3}[0-9]{1,3}(/([0-9]|[12][0-9]|3[0-2]))?$", ip))
    ])
    error_message = "Each entry must be a bare IPv4 address or CIDR block (e.g., 1.2.3.4 or 1.2.3.0/24)."
  }
}

variable "application_name" {
  type        = string
  description = <<-EOT
    Product / application name used as the leading token in every resource
    name (`<application_name>-<abbrev>...`). Lowercase letters, numbers
    and hyphens only; 2-20 chars to keep within Azure resource length
    limits (Key Vault and storage account cap at 24 chars).

    Leave empty (the default) to fall back to a generated `random_pet`
    value, which is convenient for throwaway lab deployments where
    collisions across parallel runs would otherwise cause naming
    conflicts.
  EOT
  default     = ""

  validation {
    condition     = var.application_name == "" || can(regex("^[a-z][a-z0-9-]{1,19}$", var.application_name))
    error_message = "application_name must be empty or 2-20 chars of lowercase letters/numbers/hyphens, starting with a letter."
  }
}

variable "location" {
  type        = string
  description = "Azure region into which the CycleCloud resource group and all child resources are deployed. Must match the region of the existing VNet."
  default     = "eastus2"
}

variable "resource_group_name" {
  type        = string
  description = "Name of the existing resource group that owns the target virtual network. Subnets created here are placed in this RG (subnets must share an RG with their VNet)."
}

variable "subscription_id" {
  type        = string
  description = "ID of the Azure subscription that owns the existing VNet and will host the CycleCloud deployment."
}

variable "tags" {
  type        = map(string)
  description = "Tags merged onto every taggable resource. A `deployed_by` tag (the caller's AAD display name) is added automatically."
  default = {
    environment = "Test"
    managed_by  = "Terraform"
    project     = "CycleCloud Benchmarking"
  }
}

variable "tenant_id" {
  type        = string
  description = "Azure AD tenant ID for the target subscription."
}

variable "virtual_network_name" {
  type        = string
  description = "Name of the existing virtual network. CycleCloud subnets are added to this VNet."
}

variable "vm_size" {
  type        = string
  description = "Azure VM SKU for the CycleCloud server. Default targets a general-purpose D-series with local SSD; CycleCloud's footprint is modest so this is sized for headroom."
  default     = "Standard_D4alds_v6"
}

variable "vnet_address_space" {
  type        = list(string)
  description = "Address space of the existing virtual network. The first prefix is carved into three /24s (cluster, private_endpoint, server); those subranges must be free in the existing VNet."
  default     = ["172.19.64.0/22"]
}