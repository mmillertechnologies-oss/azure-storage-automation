terraform {
  required_version = ">= 1.5"
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 3.90"
    }
  }
  backend "azurerm" {
    resource_group_name  = "tfstate-rg"
    storage_account_name = "tfstateaccount"
    container_name       = "tfstate"
    key                  = "storage-automation.tfstate"
  }
}

provider "azurerm" {
  features {}
}

data "azurerm_resource_group" "main" {
  name = var.resource_group_name
}

# Azure NetApp Files account
resource "azurerm_netapp_account" "main" {
  name                = "${var.prefix}-netapp"
  resource_group_name = data.azurerm_resource_group.main.name
  location            = data.azurerm_resource_group.main.location
  tags                = var.tags
}

# Capacity pool — adjust service_level per workload (Standard / Premium / Ultra)
resource "azurerm_netapp_pool" "main" {
  name                = "${var.prefix}-pool"
  account_name        = azurerm_netapp_account.main.name
  resource_group_name = data.azurerm_resource_group.main.name
  location            = data.azurerm_resource_group.main.location
  service_level       = var.service_level
  size_in_tb          = var.pool_size_tb
  tags                = var.tags
}

# Volumes — one per workload with independent quotas and export policies
resource "azurerm_netapp_volume" "workloads" {
  for_each = var.volumes

  name                = "${var.prefix}-${each.key}"
  account_name        = azurerm_netapp_account.main.name
  pool_name           = azurerm_netapp_pool.main.name
  resource_group_name = data.azurerm_resource_group.main.name
  location            = data.azurerm_resource_group.main.location
  volume_path         = each.value.mount_path
  service_level       = var.service_level
  subnet_id           = var.delegated_subnet_id
  protocols           = each.value.protocols
  storage_quota_in_gb = each.value.size_gb

  export_policy_rule {
    rule_index          = 1
    allowed_clients     = each.value.allowed_cidr
    protocols_enabled   = each.value.protocols
    unix_read_write     = true
    root_access_enabled = false
  }

  tags = var.tags
}

# Alert: capacity pool utilization > 80%
resource "azurerm_monitor_metric_alert" "pool_capacity" {
  name                = "${var.prefix}-pool-capacity-alert"
  resource_group_name = data.azurerm_resource_group.main.name
  scopes              = [azurerm_netapp_pool.main.id]
  description         = "NetApp capacity pool utilization above 80%"
  severity            = 2
  frequency           = "PT5M"
  window_size         = "PT15M"

  criteria {
    metric_namespace = "Microsoft.NetApp/netAppAccounts/capacityPools"
    metric_name      = "VolumePoolAllocatedUsed"
    aggregation      = "Average"
    operator         = "GreaterThan"
    threshold        = 80
  }

  action {
    action_group_id = var.alert_action_group_id
  }
}
