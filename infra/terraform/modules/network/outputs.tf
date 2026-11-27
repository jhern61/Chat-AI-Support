output "vnet_id" { value = azurerm_virtual_network.this.id }
output "aks_subnet_id" { value = azurerm_subnet.aks.id }
output "pe_subnet_id" { value = azurerm_subnet.private_endpoints.id }

output "dns_zone_ids" {
  value = { for k, z in azurerm_private_dns_zone.zones : k => z.id }
}
