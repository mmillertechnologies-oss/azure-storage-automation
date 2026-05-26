variable "resource_group_name" {
  description = "Name of the existing resource group."
  type        = string
}

variable "prefix" {
  description = "Naming prefix applied to all resources."
  type        = string
}

variable "service_level" {
  description = "NetApp service level: Standard, Premium, or Ultra."
  type        = string
  default     = "Premium"
  validation {
    condition     = contains(["Standard", "Premium", "Ultra"], var.service_level)
    error_message = "service_level must be Standard, Premium, or Ultra."
  }
}

variable "pool_size_tb" {
  description = "Capacity pool size in TiB (min 4)."
  type        = number
  default     = 4
}

variable "delegated_subnet_id" {
  description = "Subnet ID delegated to Microsoft.NetApp/volumes."
  type        = string
}

variable "volumes" {
  description = "Map of volume configurations."
  type = map(object({
    size_gb      = number
    mount_path   = string
    protocols    = list(string)
    allowed_cidr = list(string)
  }))
  default = {}
}

variable "alert_action_group_id" {
  description = "Azure Monitor action group ID for capacity alerts."
  type        = string
}

variable "tags" {
  description = "Tags applied to all resources."
  type        = map(string)
  default     = {}
}
