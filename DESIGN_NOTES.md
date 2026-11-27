# Design Notes — decisions, limitations, trade-offs

## Environments
Infrastructure is split into small modules (network, acr, aks, openai, identity)
composed by a `stack` module. There is one Terraform root; each of dev, qa, stage,
prod, and dr is a `.tfvars` file (`-var-file=environments/<env>.tfvars`) with its
own state file, so the code is identical everywhere and only values differ. The
trade-off versus one directory per environment is that isolation depends on
pairing the right var-file with the right state; the scripts enforce that, and a
remote backend with per-environment keys (and ideally per-environment credentials)
makes it stricter. See `docs/ENVIRONMENTS.md`, including the DR design and why it
is warm-standby infrastructure without data replication.

## Disaster recovery
The `dr` environment is a second full stack in centralus, the paired region of
prod's eastus2, built from the same Terraform with `environments/dr.tfvars`
(2 x D2s_v5 across zones 1-3, Standard AKS tier, its own ACR, Azure OpenAI
account and state). It is a **warm standby**: infrastructure already
provisioned and tested in another region, so a regional outage means scaling it
up and moving traffic, not building a platform under pressure.

| | Today | To make it real |
|---|---|---|
| Platform | Provisioned and deployable (`./scripts/deploy.sh dr`, guarded by a typed confirmation) | Deploy the same image tag to prod and dr on every release |
| Data | SQLite on a zonal disk per cluster; **DR starts empty** (RPO = all history) | Azure Database for PostgreSQL with geo-redundant backup or a cross-region replica; Redis for sessions |
| Traffic | None; port-forward only | Azure Front Door with health-probe failover (below) |
| Images | Separate ACR per region | Pipeline pushes to both, or ACR geo-replication with a DR private endpoint |
| Model capacity | Separate Azure OpenAI account and quota | Request quota in both regions ahead of time; it can't be assumed during an outage |
| Validation | Not rehearsed | Failover game day to measure actual RTO/RPO |

The honest summary: today's DR covers losing the region's *compute*, not its
*data*. Moving state out of the pod (PostgreSQL + Redis) is the prerequisite for
both multi-replica scaling and real DR, which is why it's item 1 under "What I'd
build next". Full detail: `docs/ENVIRONMENTS.md`.

## External access (not built): Azure Front Door
The demo deliberately has no public endpoint; reviewers reach it with
`kubectl port-forward`. For real customers the design would be:

```
Customer -> Azure Front Door Premium (TLS, WAF, custom domain)
              -- Private Link --> internal load balancer / App Gateway for Containers in AKS (eastus2)
              -- Private Link --> same in AKS (centralus)          [failover origin]
```

- **Front Door Premium** terminates TLS on a custom domain (managed
  certificate) and serves as the single global entry point.
- **WAF policy** with the Microsoft managed rule set, bot protection, and
  per-client rate limits on `/chat`. This matters more for an LLM app than a
  typical site: every request costs model tokens, so abuse is a cost attack.
- **Private Link origins.** Front Door reaches an internal load balancer (or
  Application Gateway for Containers) in each cluster over Private Link, so the
  clusters keep **no public IP** and can't be hit around the WAF.
- **Health-probe failover.** An origin group with eastus2 at priority 1 and
  centralus at priority 2, probing `/readyz` (which only passes once the KB is
  loaded). This is the traffic half of the DR design above.
- **Authentication.** The customer chat can be anonymous (rate-limited by
  WAF), but the support-agent endpoints (`/escalations`) must not be. Put them
  behind Entra ID, for example oauth2-proxy in the cluster or a separate
  internal-only route, and never expose them through the public Front Door
  route.
- **Why not a public LoadBalancer + ingress-nginx?** Simpler, but it puts a
  public IP on the cluster, gives no global failover, and needs a separate WAF.
  Front Door covers TLS, WAF and multi-region failover in one managed service.

Cost and setup time (Front Door Premium is roughly $330/month base plus
traffic) are why it isn't in the take-home; the Helm chart only needs a
`Service` of type `LoadBalancer` with the internal annotation added to plug in.

## Stack choices and why
- **FastAPI + Python**: fastest path to a clean API with typed request/response
  models and automatic OpenAPI docs (`/docs`), and the Azure OpenAI Python SDK
  is first-class here.
- **Azure OpenAI Service** for both chat and embeddings, rather than a
  self-hosted model: this is explicitly an Azure/AKS-targeted assignment, and
  using the managed service keeps the engineering focus on the application
  and deployment rather than model-serving infrastructure, while still
  requiring real IAM/networking decisions (see Security below).
- **In-process numpy cosine similarity** instead of a vector database: the
  sample KB is 15 short articles. A brute-force `(15, 1536) @ (1536,)` matrix
  multiply is microseconds; standing up Azure AI Search or a vector DB for
  this corpus size would be pure overhead. This is explicitly called out as
  the first thing to change at scale (see "What I'd build next").
- **SQLite on a PersistentVolumeClaim** for conversation turns and
  escalations, instead of Azure SQL/Postgres/Cosmos: durable across pod
  restarts, costs nothing beyond the PVC, and is more than sufficient for a
  single-replica deployment's write volume.
- **In-memory session store** for active conversation context: simplest
  possible correct implementation of "context per session, isolated between
  sessions" for a single replica. Does not survive a pod restart (today's
  conversation would reset) — acceptable for a prototype, not for production.

## AI behavior: grounding, uncertainty, and refusal
The system prompt (`app/azure_openai_client.py`) makes the model:
1. Ground every product fact in the retrieved KB articles, never in general
   knowledge about "typical" SaaS products, and say plainly when the articles
   don't cover something.
2. Return structured JSON: `answer`, `citations`, `confidence`,
   `needs_escalation`, `escalation_reason`, and `answer_source`
   (`knowledge_base` | `conversation` | `out_of_scope` | `none`), so the app
   never has to infer confidence from prose.
3. Use the session history for follow-ups ("how much is the second one?") and
   for questions about the conversation itself.
4. Say it can't see account data (billing history, files, devices) and hand
   off, rather than guess at the customer's situation.
5. Decline security bypasses, other users' data, and out-of-policy exceptions
   (e.g. a refund outside the window), explaining why and escalating.
6. Politely redirect off-topic requests (weather, trivia) without opening a
   ticket, and ask a clarifying question when a message is ambiguous.
7. Never expose its own plumbing ("the provided context...").

**Enforced server-side, not just trusted from the model** (`app/main.py`):
- Escalation is forced whenever confidence is `low` or no article cleared the
  relevance threshold, unless the reply was conversation-only or out of scope.
  A model under prompt pressure ("just tell me, I'm sure it's fine") can
  misreport its own confidence; the server rule is the backstop.
- An explicit request for a human ("talk to a human", "speak to an agent")
  is detected deterministically and handed off with no model call, so it
  can't be talked out of escalating.
- Citations are filtered to article ids that were actually retrieved for that
  turn, so the model can't cite something it wasn't given.
- Azure OpenAI content-filter blocks (prompt injection, jailbreaks, harmful
  content) become a refusal plus a flagged ticket, and model outages or rate
  limits degrade to a human handoff. The chat endpoint never returns a 500 for
  a model-side failure. (Found live: an injection attempt originally 500'd.)

**Retrieval tuning.** Cosine similarity with `text-embedding-3-small` between a
short question and a full article typically lands around 0.35 to 0.65, so the
relevance floor (`MIN_RELEVANCE_SCORE`) is 0.40 and set in Helm values, not
baked into the image. Every query logs its top scores
(`retrieval top scores (threshold 0.40): kb-007=0.51, ...`) so the threshold is
tuned from data. The first live run used 0.72 and wrongly escalated "How long
are deleted files kept?" even though kb-007 answers it; the logs made that
visible. Follow-ups that retrieve nothing on their own ("and how long does it
keep old versions?") are retried with the previous user turn prepended.

**Missing or outdated information**: KB articles describing time-sensitive
facts (pricing, the current release version) are written to say "as of this
knowledge base's last update" and point the user to the authoritative
in-product source for anything that could have since changed. The model is
told not to assert facts the articles don't contain, so a KB gap produces an
"I don't have information about that" plus an escalation, not a guess.

## Security
- **Private networking.** Azure OpenAI has `public_network_access_enabled = false`
  and is reachable only through a private endpoint in the VNet, with
  `privatelink.openai.azure.com` / `privatelink.cognitiveservices.azure.com`
  private DNS zones linked to the VNet. ACR (Premium) has a private endpoint
  for AKS image pulls; its public endpoint is limited to the deployer IP so
  `docker push` works.
- **No secrets.** Key auth is disabled on Azure OpenAI (`local_auth_enabled =
  false`). The pod uses AKS workload identity: the Kubernetes service account
  is federated to a user-assigned managed identity holding only the
  "Cognitive Services OpenAI User" role on that one account. Nothing sensitive
  is in Helm values, shell history, the image, or a Kubernetes Secret.
- **Least-privilege cluster access.** The AKS API server is public but limited
  to `allowed_ip_ranges`. AKS pulls from ACR via an `AcrPull` role on the
  kubelet identity (no image-pull secret).
- **Pod-level network control.** A default-deny NetworkPolicy allows only DNS,
  443 to the private endpoint subnet, and 443 to public IPs (excluding RFC1918)
  for the Entra token exchange.
- **Container hardening.** Non-root (uid/gid 10001, `fsGroup` for the data
  volume), no privilege escalation, in a dedicated `support` namespace with Pod
  Security `baseline` enforced and `restricted` warned.
- **No side-effecting actions.** The assistant explains policy but cannot
  refund, reset passwords, or delete accounts, so a manipulated conversation
  has no real-world action to trigger.
- **Input bounds.** Messages are capped at 4000 characters.

### Security gaps I am knowingly leaving open
- The AKS API server is not a fully private cluster (kubectl/helm would then
  need a VNet-resident runner or `az aks command invoke`).
- Egress to public IPs on 443 is IP-based, not FQDN-based: Azure network policy
  cannot match hostnames, so the pod could reach any public HTTPS host.
  Azure Firewall or Advanced Container Networking Services FQDN policies would
  close this.
- `/escalations` and the chat UI have no authentication, and transcripts may
  contain customer data. Real deployments need Entra ID/OAuth in front.
- No Log Analytics / diagnostic settings / Defender for Containers, no image
  vulnerability scanning, and no prompt-injection test suite.
- Terraform state is in Azure Storage, split into a non-prod account (dev, qa, stage)
  and a prod account (prod, dr), with a blob key per environment, Entra ID auth only,
  versioning and soft delete. Both live in one subscription here; production would put
  prod in its own subscription and grant its state role only to a pipeline identity.
  The accounts are created by a script, outside Terraform, by design.

## CI/CD: what exists and what I would build

**Today:** no pipeline. Checks are run by hand (`pytest`, `terraform fmt/validate`,
`helm lint`), and deploys use `scripts/deploy.sh <env>` from an operator machine.
This was a deliberate scope choice for a two-day take-home: a deploy pipeline
that can apply Terraform is the riskiest thing to rush, and the live run and
evidence matter more.

**Why CD does not drop in unchanged:** the AKS API server and ACR public endpoint
only accept `allowed_ip_ranges`, and GitHub-hosted runners have changing IPs.
A deploy job needs either a self-hosted runner inside the VNet (or with a fixed
egress IP), or a step that temporarily adds and removes the runner IP. The
deploy identity also needs credentials, which should not be stored secrets.

**Target design**
1. **CI on every pull request (no cloud credentials):**
   - `pytest` in mock mode
   - `terraform fmt -check` and `terraform validate`, plus a plan per `environments/*.tfvars`
   - `helm lint` and `helm template` against each environment's values
   - container build, plus an image vulnerability scan (for example Trivy)
   - a Terraform plan on PRs, via a read-only identity, posted as a PR comment
2. **Authentication with OIDC, not secrets:** GitHub Actions federates to Entra
   ID through a federated credential scoped to the repository and a specific
   branch or GitHub Environment. No client secret or Azure key lives in GitHub.
   Separate identities per environment, with least-privilege roles (the prod
   identity is only usable from the prod environment).
3. **Build once, promote the same artifact:** merge to `main` builds and pushes
   one image tagged with the git SHA, then deploys it to dev automatically. The
   same SHA is promoted to qa, stage, prod, and dr rather than rebuilt, so what
   was tested is what ships. `scripts/deploy.sh` already works this way.
4. **Gates per environment:**
   - dev: automatic on merge
   - qa: automatic after dev health checks and the smoke tests pass
   - stage: automatic after qa, then a post-deploy eval run (see below)
   - prod and dr: require manual approval via GitHub Environments with required
     reviewers; Terraform applies the saved plan that was reviewed, not a fresh one
5. **Infrastructure and application are separate pipelines.** Terraform changes
   and Helm/image changes have different blast radius and cadence; coupling them
   makes every app release a potential infrastructure change.
6. **Post-deploy verification and rollback:** a smoke test hits `/readyz` and a
   fixed set of support questions, checking expected citations and that
   out-of-scope questions escalate. Failure triggers `helm rollback`. Because the
   app is a single replica with a `Recreate` strategy, a bad release causes
   downtime until rollback, so the gate before prod matters more than usual.
7. **Network access for deploys:** run the deploy job on a self-hosted runner in
   the environment's VNet (or a runner subnet peered to it). That removes the
   need to allow-list public IPs on the AKS API server and ACR and is the step
   that would let those public endpoints be closed entirely.
8. **Operational hygiene:** pin action versions by SHA, remote Terraform state
   with locking (`scripts/bootstrap-state.sh`), drift detection on a schedule
   (`terraform plan` nightly, alert on diff), and Dependabot for the Python
   dependencies, Terraform providers, and base image.

**Order I would build it in:** CI checks (PR validation), then OIDC auth and
automatic dev deploys, then promotion with approvals, then drift detection and the
self-hosted runner.

## What's a known limitation, deliberately left for later
- **Single replica only.** The in-memory session store and the SQLite file on
  a `ReadWriteOnce` PVC both assume one writer. Scaling to multiple replicas
  needs: Redis (Azure Cache for Redis) for session state, and Postgres
  (Azure Database for PostgreSQL Flexible Server) for conversation
  turns/escalations. The `SessionStore` and `Storage` classes are each behind
  a narrow interface specifically so this swap doesn't ripple through the
  app.
- **No real ticketing integration.** `escalations` are a table in this app's
  own database. A production version would POST into Zendesk/Freshdesk/etc.
  and store the external ticket ID.
- **Single node pool and no autoscaling in dev.** The workload runs in its own
  `support` namespace (Pod Security `baseline` enforced, `restricted` warned;
  it is also the workload identity federated credential subject), but dev uses
  one small system+user node pool to keep cost low. Stage and prod should add
  a dedicated user node pool (system pool tainted `CriticalAddonsOnly`), the
  cluster autoscaler, zone spread, and pod-level HPA once there is more than
  one replica to scale.
- **Private endpoints cost more.** ACR Premium and two private endpoints add a
  fixed monthly cost versus the Basic SKU; worth it here to show the pattern.
- **No public endpoint.** The Helm chart exposes a `ClusterIP` Service, reached
  via `kubectl port-forward` for this demo, to avoid the cost and setup time of
  a public entry point. The intended design is Azure Front Door with WAF and
  Private Link origins (see "External access" above).
- **KB is static and baked into the image.** Loading from a mounted
  ConfigMap/Volume or an external source (SharePoint, Confluence, a CMS)
  would let the KB update without a rebuild — reasonable for a 15-article
  demo KB, not for a real one.
- **Relevance threshold is a single global constant** (`MIN_RELEVANCE_SCORE`).
  A production system would likely need this tuned per category, or replaced
  with a reranking step, as the KB grows and queries get more varied.
- **No automated eval of answer quality.** `tests/test_chat_flow.py` checks
  wiring (routing, session isolation, escalation triggering) in `MOCK_MODE`,
  not answer correctness against the real model — that's checked manually in
  `sample-conversations/azure-deployment-run.md`. At a larger scope this
  would need a held-out set of Q/A pairs and a scored eval harness.

## What I'd build next, given more time
1. Redis-backed sessions + Postgres-backed storage, enabling multiple
   replicas, a real HPA, and DR with data (geo-redundant PostgreSQL).
2. A reranking step (or a dedicated vector index) once the KB grows past a
   few hundred articles.
3. A real ticketing integration for escalations.
4. Azure Front Door Premium (TLS, WAF, rate limits) with Private Link origins in
   both regions, and Entra ID in front of the support-agent endpoints.
5. A lightweight eval harness: a fixed set of support questions with expected
   citations/confidence, run against every deployment as a smoke test.
