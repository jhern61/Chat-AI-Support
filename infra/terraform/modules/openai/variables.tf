variable "name" { type = string }
variable "resource_group_name" { type = string }
variable "location" { type = string }
variable "pe_subnet_id" { type = string }
variable "private_dns_zone_ids" { type = list(string) }
variable "tags" { type = map(string) }

variable "chat_model" { type = string }
variable "chat_model_version" { type = string }
variable "chat_capacity" { type = number }
variable "chat_sku" { type = string }

variable "embedding_model" { type = string }
variable "embedding_model_version" { type = string }
variable "embedding_capacity" { type = number }
