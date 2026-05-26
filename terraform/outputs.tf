output "netapp_account_id" {
  value = azurerm_netapp_account.main.id
}

output "pool_id" {
  value = azurerm_netapp_pool.main.id
}

output "volume_mount_paths" {
  description = "NFS mount paths for each provisioned volume."
  value = {
    for k, v in azurerm_netapp_volume.workloads : k => v.mount_ip_addresses
  }
}
