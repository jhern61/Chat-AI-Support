terraform {
  required_providers {
    azurerm = { source = "hashicorp/azurerm", version = "~> 5.6" }
    random  = { source = "hashicorp/random", version = "~> 3.6" }
    time    = { source = "hashicorp/time", version = "~> 0.12" }
  }
}

# One complete, isolated copy of the platform (network, registry, cluster, OpenAI,
# identity). Each environment is one instantiation of this module with its own
# sizing, CIDR, and region, and its own Terraform state.

data "azurerm_client_config" "current" {}

resource "random_string" "suffix" {
  length  = 5
  special = false
  upper   = false
}

# Recorded once on first apply and then frozen in state. Using timestamp() here would
# change the tag on every plan and show a diff on every resource.
resource "time_static" "created" {}

locals {
  # CAF convention: <type>-<workload>-<environment>-<region>-<instance>.
  # Region abbreviations are our own list (CAF leaves them to you); unknown regions fall back to the full name.
  region_abbr = lookup({
    eastus2   = "eus2"
    eastus    = "eus"
    centralus = "cus"
    westus2   = "wus2"
    westus3   = "wus3"
  }, var.location, var.location)

  base = "${var.project_name}-${var.environment}-${local.region_abbr}"
  name = "${local.base}-${var.instance}"

  # Globally unique names (ACR, Azure OpenAI custom subdomain) swap the instance number
  # for a random suffix, since "001" would collide across subscriptions.
  global_name = "${local.base}-${random_string.suffix.result}"

  # Standard tags on every taggable resource. extra_tags wins on conflicts.
  tags = merge({
    project             = "tessera-support-assistant"
    environment         = var.environment
    region              = var.location
    owner               = var.owner
    cost-center         = var.cost_center
    criticality         = var.criticality
    data-classification = var.data_classification
    dr-role             = var.environment == "dr" ? "standby" : (var.environment == "prod" ? "primary" : "none")
    managed-by          = "terraform"
    repository          = var.repository
    created-on          = formatdate("YYYY-MM-DD", time_static.created.rfc3339)
  }, var.extra_tags)

  # Derived from the VNet CIDR (/16): AKS gets a /22, private endpoints a /24.
  aks_subnet_cidr = cidrsubnet(var.vnet_cidr, 6, 0)
  pe_subnet_cidr  = cidrsubnet(var.vnet_cidr, 8, 8)
}

resource "azurerm_resource_group" "this" {
  name     = "rg-${local.name}"
  location = var.location
  tags     = local.tags
}

module "network" {
  source              = "../network"
  name                = local.name
  resource_group_name = azurerm_resource_group.this.name
  location            = var.location
  vnet_cidr           = var.vnet_cidr
  aks_subnet_cidr     = local.aks_subnet_cidr
  pe_subnet_cidr      = local.pe_subnet_cidr
  tags                = local.tags
}

module "acr" {
  source              = "../acr"
  name                = replace("acr${local.global_name}", "-", "")
  resource_group_name = azurerm_resource_group.this.name
  location            = var.location
  pe_subnet_id        = module.network.pe_subnet_id
  private_dns_zone_id = module.network.dns_zone_ids["acr"]
  allowed_ip_ranges   = var.allowed_ip_ranges
  tags                = local.tags
}

module "aks" {
  source              = "../aks"
  name                = "aks-${local.name}"
  node_resource_group = "rg-${local.name}-aks-nodes"
  resource_group_name = azurerm_resource_group.this.name
  location            = var.location
  subnet_id           = module.network.aks_subnet_id
  acr_id              = module.acr.id
  allowed_ip_ranges   = var.allowed_ip_ranges
  node_count          = var.aks_node_count
  vm_size             = var.aks_node_vm_size
  sku_tier            = var.aks_sku_tier
  zones               = var.aks_zones
  kubernetes_version  = var.kubernetes_version
  service_cidr        = var.service_cidr
  dns_service_ip      = var.dns_service_ip
  tags                = local.tags
}

module "openai" {
  source               = "../openai"
  name                 = "oai-${local.global_name}"
  resource_group_name  = azurerm_resource_group.this.name
  location             = var.location
  pe_subnet_id         = module.network.pe_subnet_id
  private_dns_zone_ids = [module.network.dns_zone_ids["openai"], module.network.dns_zone_ids["cognitiveservices"]]
  chat_model           = var.openai_chat_model
  chat_model_version   = var.openai_chat_model_version
  chat_capacity        = var.openai_chat_capacity
  chat_sku             = var.openai_chat_sku
  embedding_model      = var.openai_embedding_model
  embedding_model_version = var.openai_embedding_model_version
  embedding_capacity   = var.openai_embedding_capacity
  tags                 = local.tags
}

module "identity" {
  source              = "../identity"
  name                = "id-${local.name}"
  resource_group_name = azurerm_resource_group.this.name
  location            = var.location
  oidc_issuer_url     = module.aks.oidc_issuer_url
  k8s_namespace       = var.k8s_namespace
  k8s_service_account = var.k8s_service_account
  openai_account_id   = module.openai.id
  tags                = local.tags
}
