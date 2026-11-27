# dr: Warm standby in the paired region of prod (eastus2 <-> centralus).
environment = "dr"
location    = "centralus"
vnet_cidr   = "10.31.0.0/16"

aks_node_count   = 2
aks_node_vm_size = "Standard_D2s_v5"
aks_sku_tier     = "Standard"
aks_zones        = ["1", "2", "3"]

openai_chat_capacity      = 30
openai_embedding_capacity = 30

# allowed_ip_ranges is not set here: scripts/deploy.sh supplies your current IP.

# Tags (see modules/stack for the full standard set)
owner               = "sre-team"
cost_center         = "engineering"
data_classification = "confidential"
