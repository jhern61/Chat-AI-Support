variable "environment" {
  description = "Environment name (dev, qa, stage, prod, dr). Used in resource names and tags."
  type        = string
}

variable "project_name" {
  description = "Workload name used in resource names."
  type        = string
  default     = "tessera"
}

variable "instance" {
  description = "Instance number used in resource names, e.g. a second copy of the same environment."
  type        = string
  default     = "001"
}

variable "location" {
  description = "Azure region. Must have Azure OpenAI capacity for the chosen models."
  type        = string
}

variable "allowed_ip_ranges" {
  description = "CIDRs allowed to reach the AKS API server and the ACR public endpoint (deploy machine / CI runner)."
  type        = list(string)

  validation {
    condition     = length(var.allowed_ip_ranges) > 0
    error_message = "Provide at least one CIDR (e.g. your public IP as x.x.x.x/32). An empty list would leave the AKS API server open to the internet."
  }
}

variable "vnet_cidr" {
  description = "A /16. Use a distinct range per environment so VNets can be peered later."
  type        = string
}

variable "service_cidr" {
  description = "Kubernetes service CIDR (cluster-internal). Must not overlap the VNet."
  type        = string
  default     = "172.16.0.0/16"
}

variable "dns_service_ip" {
  description = "Must be inside service_cidr."
  type        = string
  default     = "172.16.0.10"
}

variable "aks_node_count" { type = number }
variable "aks_node_vm_size" { type = string }

variable "aks_sku_tier" {
  type    = string
  default = "Free"
}

variable "aks_zones" {
  type    = list(string)
  default = []
}

variable "kubernetes_version" {
  type    = string
  default = null
}

variable "openai_chat_model" {
  type    = string
  default = "gpt-5-mini"
}

variable "openai_chat_model_version" {
  type    = string
  default = "2025-08-07"
}

variable "openai_chat_sku" {
  description = "Deployment type for the chat model: Standard (regional), DataZoneStandard or GlobalStandard."
  type        = string
  default     = "DataZoneStandard"
}

variable "openai_chat_capacity" {
  description = "Capacity in thousands of TPM."
  type        = number
  default     = 10
}

variable "openai_embedding_model" {
  type    = string
  default = "text-embedding-3-small"
}

variable "openai_embedding_model_version" {
  type    = string
  default = "1"
}

variable "openai_embedding_capacity" {
  type    = number
  default = 10
}

variable "k8s_namespace" {
  type    = string
  default = "support" # must match NAMESPACE in scripts/deploy.sh (federated credential subject)
}

variable "k8s_service_account" {
  type    = string
  default = "support-assistant"
}

variable "owner" {
  description = "Team or person accountable for this environment (tag: owner)."
  type        = string
}

variable "cost_center" {
  description = "Cost allocation code (tag: cost-center)."
  type        = string
}

variable "criticality" {
  description = "Business criticality: low, medium or high (tag: criticality)."
  type        = string
}

variable "data_classification" {
  description = "public, internal, confidential or restricted (tag: data-classification)."
  type        = string
}

variable "repository" {
  description = "Source repository URL (tag: repository)."
  type        = string
}

variable "extra_tags" {
  description = "Additional tags merged over the standard set, e.g. { ttl = \"2026-12-31\" } for a dev sandbox."
  type        = map(string)
  default     = {}
}
