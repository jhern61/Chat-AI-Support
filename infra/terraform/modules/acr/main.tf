terraform {
  required_providers {
    azurerm = { source = "hashicorp/azurerm", version = "~> 5.6" }
  }
}

# Premium is required for private endpoints. Public access is limited to the
# deployer IPs so `docker push` works; AKS pulls through the private endpoint.
resource "azurerm_container_registry" "this" {
  name                          = var.name
  resource_group_name           = var.resource_group_name
  location                      = var.location
  sku                           = "Premium"
  admin_enabled                 = false
  public_network_access_enabled = true
  tags                          = var.tags

  network_rule_set {
    default_action = "Deny"

    # List syntax on purpose: `dynamic` blocks are not expanded for ip_rule (validate reports
    # 'There is no variable named "var"'), so it is built as an attribute.
    ip_rule = [
      for cidr in var.allowed_ip_ranges : {
        action   = "Allow"
        ip_range = cidr
      }
    ]
  }
}

resource "azurerm_private_endpoint" "this" {
  name                = "pep-${var.name}"
  resource_group_name = var.resource_group_name
  location            = var.location
  subnet_id           = var.pe_subnet_id
  tags                = var.tags

  private_service_connection {
    name                           = "psc-acr"
    private_connection_resource_id = azurerm_container_registry.this.id
    subresource_names              = ["registry"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "acr-dns"
    private_dns_zone_ids = [var.private_dns_zone_id]
  }
}
