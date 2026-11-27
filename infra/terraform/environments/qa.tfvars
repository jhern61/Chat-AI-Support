# qa: Automated and manual test environment. Same shape as dev.
environment = "qa"
location    = "eastus2"
vnet_cidr   = "10.21.0.0/16"

aks_node_count   = 1
aks_node_vm_size = "Standard_B2s"
aks_sku_tier     = "Free"
aks_zones        = []

openai_chat_capacity      = 10
openai_embedding_capacity = 10

# allowed_ip_ranges is not set here: scripts/deploy.sh supplies your current IP.

# Tags (see modules/stack for the full standard set)
owner               = "sre-team"
cost_center         = "engineering"
data_classification = "internal"
