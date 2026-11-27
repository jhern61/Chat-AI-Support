variable "name" { type = string }
variable "resource_group_name" { type = string }
variable "location" { type = string }
variable "subnet_id" { type = string }
variable "acr_id" { type = string }
variable "allowed_ip_ranges" { type = list(string) }
variable "tags" { type = map(string) }

variable "node_count" { type = number }
variable "vm_size" { type = string }

variable "sku_tier" {
  description = "Free or Standard. Standard adds the uptime SLA; use it for stage/prod/dr."
  type        = string
  default     = "Free"
}

variable "zones" {
  description = "Availability zones for the node pool (e.g. [\"1\",\"2\",\"3\"]). Empty for regions/SKUs without zones."
  type        = list(string)
  default     = []
}

variable "kubernetes_version" {
  type    = string
  default = null
}

variable "service_cidr" { type = string }
variable "dns_service_ip" { type = string }

variable "node_resource_group" {
  description = "Name of the AKS-managed node resource group (default would be MC_...)."
  type        = string
}
