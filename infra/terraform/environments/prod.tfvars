# prod: Zone-spread nodes and the AKS uptime SLA.
environment = "prod"
location    = "eastus2"
vnet_cidr   = "10.30.0.0/16"

aks_node_count   = 3
aks_node_vm_size = "Standard_D2s_v5"
aks_sku_tier     = "Standard"
aks_zones        = ["1", "2", "3"]

openai_chat_capacity      = 50
openai_embedding_capacity = 50

# allowed_ip_ranges is not set here: scripts/deploy.sh supplies your current IP.

# Tags (see modules/stack for the full standard set)
owner               = "sre-team"
cost_center         = "engineering"
data_classification = "confidential"
