variable "name" { type = string }
variable "resource_group_name" { type = string }
variable "location" { type = string }
variable "vnet_cidr" { type = string }
variable "aks_subnet_cidr" { type = string }
variable "pe_subnet_cidr" { type = string }
variable "tags" { type = map(string) }

variable "private_dns_zones" {
  description = "Map of short key => private DNS zone name."
  type        = map(string)
  default = {
    openai            = "privatelink.openai.azure.com"
    cognitiveservices = "privatelink.cognitiveservices.azure.com"
    acr               = "privatelink.azurecr.io"
  }
}
