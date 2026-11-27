# Everything that differs between environments lives in environments/<env>.tfvars.
# Usage: terraform plan -var-file=environments/dev.tfvars

variable "environment" {
  description = "Environment name. Used in resource names and tags."
  type        = string

  validation {
    condition     = contains(["dev", "qa", "stage", "prod", "dr"], var.environment)
    error_message = "environment must be one of: dev, qa, stage, prod, dr."
  }
}

variable "location" {
  description = "Azure region. Must have Azure OpenAI capacity for the chosen models."
  type        = string
}

variable "allowed_ip_ranges" {
  description = "CIDRs allowed to reach the AKS API server and the ACR public endpoint. scripts/deploy.sh sets this (TF_VAR_allowed_ip_ranges) to your current IP; or put it in a git-ignored *.auto.tfvars."
  type        = list(string)
}

variable "vnet_cidr" {
  description = "A /16. Use a distinct range per environment so VNets can be peered later."
  type        = string
}

variable "aks_node_count" {
  type = number
}

variable "aks_node_vm_size" {
  type = string
}

variable "aks_sku_tier" {
  description = "Free or Standard. Standard adds the uptime SLA."
  type        = string
  default     = "Free"
}

variable "aks_zones" {
  description = "Availability zones for the node pool, e.g. [\"1\", \"2\", \"3\"]."
  type        = list(string)
  default     = []
}

variable "kubernetes_version" {
  description = "null tracks the AKS default."
  type        = string
  default     = null
}

variable "openai_chat_model" {
  description = "Chat model. Azure retires models on a schedule, so check availability first: az cognitiveservices model list -l <region> -o table"
  type        = string
  default     = "gpt-5-mini"
}

variable "openai_chat_model_version" {
  type    = string
  default = "2025-08-07"
}

variable "openai_embedding_model" {
  type    = string
  default = "text-embedding-3-small"
}

variable "openai_embedding_model_version" {
  type    = string
  default = "1"
}

variable "openai_chat_sku" {
  description = "Chat deployment type. gpt-5-mini is not offered as regional Standard in eastus2: DataZoneStandard keeps processing inside the US data zone, GlobalStandard may process in any region."
  type        = string
  default     = "DataZoneStandard"

  validation {
    condition     = contains(["Standard", "DataZoneStandard", "GlobalStandard"], var.openai_chat_sku)
    error_message = "openai_chat_sku must be Standard, DataZoneStandard or GlobalStandard."
  }
}

variable "openai_chat_capacity" {
  description = "Chat model capacity in thousands of tokens per minute."
  type        = number
  default     = 10
}

variable "openai_embedding_capacity" {
  description = "Embedding model capacity in thousands of tokens per minute."
  type        = number
  default     = 10
}

# Tags. Every resource gets the standard set built in modules/stack (project, environment,
# region, owner, cost-center, criticality, data-classification, dr-role, managed-by,
# repository, created-on). Defaults are placeholders: set real values in the tfvars files.
variable "owner" {
  description = "Team or person accountable for this environment."
  type        = string
  default     = "sre-team"
}

variable "cost_center" {
  description = "Cost allocation code."
  type        = string
  default     = "engineering"
}

variable "criticality" {
  description = "low, medium or high."
  type        = string
  default     = "low"

  validation {
    condition     = contains(["low", "medium", "high"], var.criticality)
    error_message = "criticality must be low, medium or high."
  }
}

variable "data_classification" {
  description = "public, internal, confidential or restricted. Conversation history is stored, so prod is confidential."
  type        = string
  default     = "internal"

  validation {
    condition     = contains(["public", "internal", "confidential", "restricted"], var.data_classification)
    error_message = "data_classification must be public, internal, confidential or restricted."
  }
}

variable "repository" {
  description = "Source repository URL."
  type        = string
  default     = "https://github.com/jhern/tessera-support-assistant"
}

variable "extra_tags" {
  description = "Additional tags merged over the standard set, e.g. { ttl = \"2026-12-31\" }."
  type        = map(string)
  default     = {}
}
