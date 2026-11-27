# AI Customer Support Assistant (Azure AKS take-home)

A RAG-based customer support assistant for a fictional product, "CloudSync".
It answers questions grounded in a knowledge base with citations, keeps
per-session conversation context, and escalates unresolved or out-of-policy
questions to a human support queue. See `PRD.md` for product behavior and
`DESIGN_NOTES.md` for architecture decisions, trade-offs, and limitations.
![Architecture](docs/architecture.svg)

Architecture diagram: `docs/architecture.svg`. Evidence of the live Azure run:
`sample-conversations/azure-deployment-run.md` (also as `docs/evidence.pdf`).

## Knowledge base
`app/kb_data/articles.json` holds 15 sample articles for a fictional file-sync
product, CloudSync, mixing FAQs, product docs and release notes:

| Category | Articles |
|---|---|
| Getting Started | kb-001 What is CloudSync?, kb-002 Supported platforms |
| Billing | kb-003 Pricing plans, kb-004 Downgrade or cancel, kb-005 Refund policy |
| Sync & Storage | kb-006 Sync conflicts, kb-007 Version history and file recovery, kb-008 Selective sync |
| Troubleshooting | kb-009 Why is sync slow or stuck |
| Account & Security | kb-010 Two-factor setup, kb-011 Account recovery, kb-012 Encryption and privacy |
| Collaboration | kb-013 Sharing files and folders |
| Release Notes | kb-014 Version 4.2 |
| Developer | kb-015 API access and automation |

At startup `app/kb.py` loads the file and embeds each article with
`text-embedding-3-small`; each question is matched by cosine similarity and the
top articles above `MIN_RELEVANCE_SCORE` are passed to the model as grounding.
Answers cite article ids (`kb-003`). `/readyz` reports the article count once
loading finishes. To use a different knowledge base, point `KB_PATH` at a JSON
file with the same shape (`id`, `title`, `category`, `content`).

## Repo layout
```
app/              FastAPI application (chat API + static UI)
helm/             Helm chart for the AKS deployment
infra/terraform/  Terraform root + modules; per-environment settings in environments/<env>.tfvars
scripts/          bootstrap-state.sh / deploy.sh / cleanup.sh / capture-evidence.sh
tests/            Mock-mode smoke tests (no Azure credentials needed)
sample-conversations/  Evidence of successful runs
docs/             Architecture diagram
```

## Quick start — local, no Azure required
This runs the full app in `MOCK_MODE` (a deterministic stand-in for Azure
OpenAI), useful for reviewing the API/UI/escalation flow without provisioning
anything.

```bash
docker compose up --build
# open http://localhost:8080
```

Or without Docker:
```bash
pip install -r app/requirements.txt          # from the repo root
MOCK_MODE=true DB_PATH=./data/support.db uvicorn app.main:app --reload --port 8080
```

Run the smoke tests (also mock-mode, no credentials):
```bash
python3 -m venv .venv && source .venv/bin/activate
pip install -r app/requirements-dev.txt
pytest tests/ -v
```

## Running with real Azure OpenAI (no AKS)
```bash
# Local runs only. The AKS deployment has NO key: key auth is disabled and the pod uses workload identity.
# Locally you can either set a key (on a non-private test resource) or rely on `az login`.
export AZURE_OPENAI_ENDPOINT="https://<your-resource>.openai.azure.com/"
export AZURE_OPENAI_API_KEY="<key>"   # omit to use Entra ID via `az login`
export AZURE_OPENAI_CHAT_DEPLOYMENT="gpt-5-mini"
export AZURE_OPENAI_EMBEDDING_DEPLOYMENT="text-embedding-3-small"
uvicorn app.main:app --reload --port 8080   # from the repo root
```

## Deploying to Azure (AKS)

**Prerequisites:** `az` CLI (logged in: `az login`), `terraform` >= 1.6 (latest recommended; azurerm 5.x),
`docker`, `helm` >= 3, `kubectl`. An Azure subscription with Azure OpenAI
access enabled in the target region (`eastus2` by default — change
`infra/terraform/environments/<env>.tfvars` (`location`) if your subscription's OpenAI access is in a
different region).

Deploy from your own machine (macOS or Linux, Docker daemon running):

```bash
az login
az account set --subscription "<your subscription>"   # you need Owner, or Contributor + User Access Administrator
./scripts/bootstrap-state.sh   # once: Azure Storage account for Terraform state (optional; skip for local state)
./scripts/deploy.sh dev        # dev | qa | stage | prod | dr
```
The image is built for `linux/amd64` even on Apple Silicon, since AKS nodes are amd64.
Your public IP is added to the AKS API and ACR allow lists automatically; if it changes, rerun `deploy.sh`.
Additional prerequisite: `jq`. See `docs/ENVIRONMENTS.md` for how environments differ, guardrails on stage/prod/dr, and the DR design and its limits.

This runs, in order:
1. `terraform apply` — provisions a resource group, a VNet, an AKS cluster
   (1-node `Standard_B2s`, workload identity enabled), a Premium Azure
   Container Registry, and an Azure OpenAI resource with chat + embedding
   deployments. Azure OpenAI is **private-only with key auth disabled**
   (private endpoint + private DNS zones). The AKS API server and ACR public
   endpoint are restricted to your current public IP (auto-detected).
2. `az aks get-credentials` — points `kubectl`/`helm` at the new cluster.
3. Builds the app image and pushes it to the new ACR, tagged with the git SHA
   (or SHA + timestamp for an uncommitted tree), so every build is a new tag.
4. `helm upgrade --install` into the `support` namespace (Pod Security
   `baseline` enforced, `restricted` warned): a service account federated to a
   managed identity (no secrets), a PVC for SQLite, and a default-deny
   NetworkPolicy.
5. Waits for the rollout, then prints the `kubectl port-forward` command to
   reach it.

```bash
kubectl -n support port-forward svc/support-assistant 8080:80
open http://localhost:8080
```

**Network model:** pod -> private endpoint (Azure OpenAI) and node -> private
endpoint (ACR pulls) stay on the VNet. Your machine reaches only the AKS API
server and ACR push endpoint, and only from the allowed IP. If your IP changes,
rerun `terraform apply` (or set `ALLOWED_IP_RANGES`). Because OpenAI is private,
real-model runs happen in the cluster; use `MOCK_MODE` locally.

Review `infra/terraform/modules/` and `infra/terraform/environments/dev.tfvars` and `helm/tessera-support/` before running —
`deploy.sh` creates real, billable Azure resources in your subscription.

### Testing the deployment
```bash
kubectl -n support get pods,svc,pvc
kubectl -n support logs deployment/support-assistant
curl -s http://localhost:8080/readyz
```
`./scripts/capture-evidence.sh dev` runs a set of live checks and writes the output to
`sample-conversations/evidence/` (plus UI screenshots if Chrome is installed).

`sample-conversations/azure-deployment-run.md` (also `docs/evidence.pdf`) is the
evidence from the live run: grounded answers, follow-ups, session isolation,
policy-exception escalation (which mock mode can't meaningfully test), data
persisting across a pod replacement, and the issues the live run surfaced with
their fixes.

## Cleanup
```bash
./scripts/cleanup.sh dev       # stage/prod/dr need FORCE=yes
```
Uninstalls the Helm release and runs `terraform destroy`, which removes the
AKS cluster, ACR, Azure OpenAI resource, and the resource group itself.
**Azure OpenAI deployments and AKS nodes are the cost drivers here — don't
leave this running longer than needed for review.** Confirm in the Azure
Portal that the resource group is gone after running this. The state storage account is
separate; remove it last with `./scripts/bootstrap-state.sh destroy`.

## API reference
| Method | Path | Purpose |
|---|---|---|
| POST | `/chat` | `{session_id, message}` → grounded answer, citations, confidence, escalation status |
| GET | `/escalations` | List escalations (optional `?status=open`) |
| GET | `/escalations/{id}` | Full escalation detail incl. transcript |
| PATCH | `/escalations/{id}` | `{status}` → update escalation status (`open`/`in_progress`/`resolved`/`closed`) |
| GET | `/healthz` | Liveness |
| GET | `/readyz` | Readiness (KB loaded) |

Full interactive docs at `/docs` once the app is running.

## Configuration (environment variables)
| Variable | Default | Notes |
|---|---|---|
| `AZURE_OPENAI_ENDPOINT` | — | required unless `MOCK_MODE=true` |
| `AZURE_OPENAI_API_KEY` | — | optional, local dev only. If unset, Entra ID (workload identity in AKS, `az login` locally) is used |
| `AZURE_OPENAI_API_VERSION` | `2025-04-01-preview` | needed for the gpt-5 family |
| `AZURE_OPENAI_CHAT_DEPLOYMENT` | `gpt-5-mini` | must match a deployment name in your Azure OpenAI resource |
| `AZURE_OPENAI_EMBEDDING_DEPLOYMENT` | `text-embedding-3-small` | same |
| `MOCK_MODE` | `false` | `true` runs with no Azure dependency, deterministic responses |
| `RETRIEVAL_TOP_K` | `4` | KB chunks retrieved per query |
| `MIN_RELEVANCE_SCORE` | `0.40` (real) / `0.18` (mock) | cosine-similarity floor before a chunk counts as relevant |
| `KB_PATH` | `app/kb_data/articles.json` | knowledge base file (JSON list of `id`, `title`, `category`, `content`) |
| `DB_PATH` | `/data/support_assistant.db` | SQLite file location |
| `SESSION_TTL_SECONDS` | `7200` | in-memory session expiry |
| `MAX_HISTORY_TURNS` | `8` | conversation turns kept in the model context window |

## Known limitations
See `DESIGN_NOTES.md` for the full list (single replica, no ticketing
integration, no public endpoint, DR without data replication, static KB, etc.)
and what would change at production scale, including the Azure Front Door design
for external access.
