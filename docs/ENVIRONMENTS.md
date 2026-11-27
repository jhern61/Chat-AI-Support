# Environments and disaster recovery

Every environment is an independent instantiation of the same module
(`infra/terraform/modules/stack`), with its own Terraform state, VNet, AKS
cluster, ACR, Azure OpenAI account, and managed identity. Nothing is shared
between environments, so a mistake in dev cannot touch prod.

```
infra/terraform/
  main.tf  variables.tf        one root: provider, backend, a single `module "stack"` call
  environments/
    dev.tfvars qa.tfvars stage.tfvars prod.tfvars dr.tfvars    all per-environment settings
  modules/
    network/   VNet, subnets, private DNS zones + VNet links
    acr/       Premium registry, IP-restricted public endpoint, private endpoint
    aks/       cluster (workload identity, OIDC, authorized IPs), subnet + AcrPull roles
    openai/    private-only, keyless account, private endpoint, chat + embedding deployments
    identity/  managed identity, federated credential, "OpenAI User" role
    stack/     composes the above into one environment
  backend/<env>.hcl            remote state settings per environment (generated, git-ignored)
  state/<env>.tfstate          local state, only if no backend/<env>.hcl exists (git-ignored)
```

## What differs per environment

| Env | Region | VNet | Nodes | AKS tier | Zones | OpenAI capacity (K TPM) |
|---|---|---|---|---|---|---|
| dev | eastus2 | 10.20.0.0/16 | 1 x B2s | Free | none | 10 |
| qa | eastus2 | 10.21.0.0/16 | 1 x B2s | Free | none | 10 |
| stage | eastus2 | 10.22.0.0/16 | 2 x D2s_v5 | Standard | none | 30 |
| prod | eastus2 | 10.30.0.0/16 | 3 x D2s_v5 | Standard | 1,2,3 | 50 |
| dr | centralus | 10.31.0.0/16 | 2 x D2s_v5 | Standard | 1,2,3 | 30 |

Non-overlapping VNet ranges keep future peering or hub-spoke possible. To add an
environment, copy a `.tfvars` file, change the values, and add the name to the
`environment` validation list in `variables.tf`.

## Naming

Names follow the Cloud Adoption Framework pattern
`<type>-<workload>-<environment>-<region>-<instance>` with CAF abbreviations:

| Resource | Example (dev, eastus2) |
|---|---|
| Resource group | `rg-tessera-dev-eus2-001` |
| Virtual network | `vnet-tessera-dev-eus2-001` |
| Subnets | `snet-aks`, `snet-private-endpoints` |
| AKS cluster / node resource group | `aks-tessera-dev-eus2-001` / `rg-tessera-dev-eus2-001-aks-nodes` |
| Container registry | `acrtesseradeveus2<suffix>` (no hyphens allowed) |
| Azure OpenAI account | `oai-tessera-dev-eus2-<suffix>` |
| Managed identity | `id-tessera-dev-eus2-001` |
| Private endpoints | `pep-<resource name>` |
| State storage account | `st` + `tessera` + hash |

ACR and the Azure OpenAI account use a random 5 character suffix instead of `001`
because their names are global (the OpenAI name is its DNS subdomain). Region
abbreviations are a small map in `modules/stack` (CAF leaves them to you). Private DNS
zones use the required `privatelink.*` domain names. Deployment names are the model
names, and role assignments have no friendly names in Azure.

## Tags

Every taggable resource gets the same set, built once in `modules/stack`:

| Tag | Value |
|---|---|
| project | `tessera-support-assistant` |
| environment | dev, qa, stage, prod or dr |
| region | the environment's Azure region |
| owner | `owner` in tfvars (team or person) |
| cost-center | `cost_center` in tfvars |
| criticality | low, medium or high (per environment) |
| data-classification | internal or confidential (conversation history is stored) |
| dr-role | primary (prod), standby (dr), none |
| managed-by | terraform |
| repository | source repo URL |
| created-on | date of first apply, frozen in state |

`created-on` uses `time_static`, not `timestamp()`, so it does not change on later
applies. A git SHA or deploy time is deliberately not a tag: it would change on every
deploy and touch every resource. The image tag and Helm release carry that instead.
Add one-off tags (for example `ttl` on a dev sandbox) with `extra_tags` in a tfvars file.
Role assignments and federated credentials do not support tags in Azure.

## Terraform state

State is stored in Azure Storage, one blob per environment (`tessera-<env>.tfstate`),
split across two accounts so non-prod credentials never touch prod state:

| Tier | Environments | Resource group |
|---|---|---|
| nonprod | dev, qa, stage | `rg-tessera-tfstate-nonprod-eus2-001` |
| prod | prod, dr | `rg-tessera-tfstate-prod-eus2-001` |

Run `./scripts/bootstrap-state.sh` once: it creates both accounts (GRS, TLS 1.2, no
public blobs, shared keys disabled, blob versioning and 30 day soft delete), grants you
Storage Blob Data Contributor, and writes `infra/terraform/backend/<env>.hcl`. Access is
Entra ID only, and locking uses blob leases. When `backend/<env>.hcl` exists the scripts
generate `backend_override.tf` (`backend "azurerm"`), unset any `ARM_ACCESS_KEY` or
`ARM_SAS_TOKEN` in the environment, and run `init -reconfigure`. Without the file they
fall back to local state in `state/<env>.tfstate`, which needs no setup.

Driving Terraform by hand against remote state:

```bash
cd infra/terraform
printf 'terraform {\n  backend "azurerm" {}\n}\n' > backend_override.tf
terraform init -reconfigure -backend-config=backend/dev.hcl
terraform plan -var-file=environments/dev.tfvars
```

In a real team, grant the prod account's role to a small group or a pipeline identity,
and put prod in its own subscription so the separation is also a billing and RBAC
boundary. Remove the state accounts with `./scripts/bootstrap-state.sh destroy` only
after every environment has been cleaned up.

## Usage

Everything that varies is in the tfvars file, so you can also drive Terraform directly:

```bash
cd infra/terraform
export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)
export TF_VAR_allowed_ip_ranges='["203.0.113.7/32"]'
terraform init -reconfigure -backend-config="path=state/dev.tfstate"
terraform plan -var-file=environments/dev.tfvars
```

Always pass the matching `-backend-config` and `-var-file` together: the state file
is what separates environments, so mixing them would plan changes against the
wrong environment's state. The scripts do this for you, and force `environment` to
the argument you gave them. To use your own settings file:
`VAR_FILE=/path/to/mine.tfvars ./scripts/deploy.sh dev`.

```bash
./scripts/deploy.sh dev          # applies without a prompt
./scripts/deploy.sh prod         # shows a plan, then requires typing "prod" to apply
./scripts/cleanup.sh dev
FORCE=yes ./scripts/cleanup.sh prod
```

Each environment gets its own kube context (`tessera-<env>`), and scripts pass
`--context`/`--kube-context` explicitly, so a deploy never lands on whichever
cluster `kubectl` happens to point at. Images are tagged with the git SHA, so
promotion is "deploy the same tag to the next environment", not a rebuild.
Per-environment Helm overrides go in `helm/tessera-support/values-<env>.yaml`
(picked up automatically if present).

## Disaster recovery (warm standby)

The `dr` environment is a second full stack in the paired region (centralus), kept
running at reduced size. Failover is: scale up, point traffic at it.

What this gives you: the platform (network, cluster, registry, model access) is
already provisioned and tested in another region, so a regional outage does not
require building infrastructure under pressure.

What it does **not** give you yet, stated plainly:
- **No data replication.** Conversation history and escalations live in SQLite
  on a zonal managed disk, per cluster. After failover the DR environment starts
  with an empty database. Real DR needs the database moved to Azure Database for
  PostgreSQL with geo-redundant backup or a cross-region read replica (same work
  as the multi-replica item in DESIGN_NOTES.md). Active sessions are in memory
  and are lost on any restart regardless.
- **No traffic failover.** The demo is reached by port-forward. Production would
  put Azure Front Door or Traffic Manager in front of both regions' ingress.
- **Images are pushed per region.** DR has its own ACR, so the pipeline must push
  each image to both registries (or enable ACR geo-replication with a DR private
  endpoint). Deploy the same tag to `dr` whenever you deploy it to `prod`.
- **Azure OpenAI is regional.** DR has its own account and quota; request quota in
  both regions ahead of time, since capacity cannot be assumed during an outage.
- **Not rehearsed.** RTO/RPO are untested targets until a failover game day is run.

## Other gaps

- No CI/CD pipeline. A real setup would run plan on PRs, apply with approvals per
  environment, and run the deploy script's steps from a runner whose IP (or a
  private runner in the VNet) is in `allowed_ip_ranges`.
- Environments are subscription-local. Production-grade isolation usually puts
  prod in its own subscription with separate RBAC.
