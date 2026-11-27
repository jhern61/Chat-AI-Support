variable "name" { type = string }
variable "resource_group_name" { type = string }
variable "location" { type = string }
variable "pe_subnet_id" { type = string }
variable "private_dns_zone_id" { type = string }
variable "allowed_ip_ranges" { type = list(string) }
variable "tags" { type = map(string) }
