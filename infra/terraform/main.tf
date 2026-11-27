terraform {
  required_version = ">= 1.6.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.6"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    time = {
      source  = "hashicorp/time"
      version = "~> 0.12"
    }
  }

  # Local state by default, one file per environment. scripts/deploy.sh runs:
  #   terraform init -reconfigure -backend-config="path=state/<env>.tfstate"
  # For shared use, replace this block with an azurerm backend (see backend.tf.example).
  backend "local" {}
}

# Subscription comes from ARM_SUBSCRIPTION_ID (scripts/deploy.sh sets it from `az account show`).
# 5.x defaults resource_provider_registrations to "none"; "legacy" keeps the 4.x behaviour of
# registering the providers this stack needs (ContainerService, CognitiveServices, ...).
provider "azurerm" {
  resource_provider_registrations = "legacy"

  features {
    resource_group {
      prevent_deletion_if_contains_resources = false
    }
    cognitive_account {
      purge_soft_delete_on_destroy = true
    }
  }
}

module "stack" {
  source = "./modules/stack"

  environment       = var.environment
  location          = var.location
  allowed_ip_ranges = var.allowed_ip_ranges

  vnet_cidr          = var.vnet_cidr
  aks_node_count     = var.aks_node_count
  aks_node_vm_size   = var.aks_node_vm_size
  aks_sku_tier       = var.aks_sku_tier
  aks_zones          = var.aks_zones
  kubernetes_version = var.kubernetes_version

  openai_chat_sku                = var.openai_chat_sku
  openai_chat_model              = var.openai_chat_model
  openai_chat_model_version      = var.openai_chat_model_version
  openai_embedding_model         = var.openai_embedding_model
  openai_embedding_model_version = var.openai_embedding_model_version

  openai_chat_capacity      = var.openai_chat_capacity
  openai_embedding_capacity = var.openai_embedding_capacity

  owner               = var.owner
  cost_center         = var.cost_center
  criticality         = var.criticality
  data_classification = var.data_classification
  repository          = var.repository
  extra_tags          = var.extra_tags
}

output "stack" {
  value = module.stack
}
