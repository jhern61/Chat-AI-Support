terraform {
  required_providers {
    azurerm = { source = "hashicorp/azurerm", version = "~> 5.6" }
  }
}

resource "azurerm_virtual_network" "this" {
  name                = "vnet-${var.name}"
  resource_group_name = var.resource_group_name
  location            = var.location
  address_space       = [var.vnet_cidr]
  tags                = var.tags
}

# AKS nodes and pods (Azure CNI assigns pod IPs from this subnet).
resource "azurerm_subnet" "aks" {
  name                 = "snet-aks"
  resource_group_name  = var.resource_group_name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [var.aks_subnet_cidr]
}

# Holds private endpoints only.
resource "azurerm_subnet" "private_endpoints" {
  name                 = "snet-private-endpoints"
  resource_group_name  = var.resource_group_name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [var.pe_subnet_cidr]

  private_endpoint_network_policies = "Disabled"
}

# Private DNS zones so public hostnames resolve to private endpoint IPs inside the VNet.
resource "azurerm_private_dns_zone" "zones" {
  for_each            = var.private_dns_zones
  name                = each.value
  resource_group_name = var.resource_group_name
  tags                = var.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "links" {
  for_each              = var.private_dns_zones
  name                  = "link-${each.key}"
  private_dns_zone_id   = azurerm_private_dns_zone.zones[each.key].id
  virtual_network_id    = azurerm_virtual_network.this.id
  tags                  = var.tags
}
