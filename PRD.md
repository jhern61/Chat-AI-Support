# PRD — AI Customer Support Assistant

## Problem
Support volume for CloudSync (our example product) includes a large share of
repetitive, well-documented questions (pricing, sync behavior, account
recovery, troubleshooting steps). Customers wait on queue for answers that
already exist in the knowledge base, and support engineers spend time on
lookups instead of judgment calls.

## Goal
Give customers an immediate, accurate answer to questions the knowledge base
already covers, with visible sources so they can verify it themselves, and
make sure anything the assistant can't confidently answer reaches a human
with full context — not a dead end.

## Non-goals (for this prototype)
- Taking account-specific actions (processing a real refund, resetting a
  password, changing a subscription). The assistant can explain policy but
  not execute account changes.
- Multi-language support.
- Public internet exposure. The prototype is reached by port-forward; the
  intended Azure Front Door design is in DESIGN_NOTES.md.
- A production-grade ticketing system integration — escalations are modeled
  as records in the assistant's own store, meant to represent the handoff
  point where a real system (Zendesk, Freshdesk, etc.) would take over.

## User workflow
1. A customer opens the chat UI (or calls the API directly) and asks a
   question in plain language.
2. The assistant retrieves the most relevant knowledge base articles and
   generates an answer grounded in that content, citing article IDs.
3. The customer can ask follow-up questions; the assistant has access to the
   full conversation so far within that session.
4. If the assistant doesn't have a confident, policy-compliant answer — the
   KB doesn't cover it, the request needs account-specific data, or it's a
   policy exception requiring human judgment — it says so plainly and
   creates an escalation record instead of guessing. Asking for a human
   ("talk to a person") always hands off immediately. Questions unrelated to
   the product get a polite redirect, and ambiguous ones a clarifying
   question, without opening a ticket.
5. A support engineer can list open escalations (`GET /escalations`), open
   one to see the full transcript and the reason it was flagged
   (`GET /escalations/{id}`), and update its status as they work it
   (`PATCH /escalations/{id}`).

## Functional requirements
| # | Requirement |
|---|---|
| 1 | Load a sample knowledge base (15 CloudSync support articles across Getting Started, Billing, Sync & Storage, Troubleshooting, Account & Security, Collaboration, Release Notes, Developer). |
| 2 | Accept chat messages via `POST /chat` with a `session_id`. |
| 3 | Retrieve relevant KB content per message and include it as grounding context for the model. |
| 4 | Every answer returns a list of citation IDs referencing the KB articles actually used. |
| 5 | Conversation history is maintained per `session_id` and is not shared across sessions. |
| 6 | The assistant distinguishes "the KB supports this" from "I'm not sure" and never fabricates product facts (pricing, limits, policy specifics). |
| 7 | Low-confidence, no-match, or policy-exception answers are escalated automatically — not only when the user asks for a human. |
| 8 | Escalations capture a summary, a reason, the triggering message, and the full transcript up to that point. |
| 9 | Support engineers can list, view, and update the status of escalations. |
| 10 | The system runs on Azure Kubernetes Service, provisioned via Terraform. |

## Success criteria
- A customer asking a KB-covered question gets a correct, cited answer
  without escalation.
- A customer asking something the KB doesn't cover, or something requiring
  policy judgment outside stated rules, gets escalated rather than a
  confident-sounding wrong answer.
- Two concurrent users never see each other's conversation history.
- The whole stack (app + KB + model) can be stood up on a clean Azure
  subscription with one script and torn down with one script, leaving no
  billable resources behind.

## Key assumptions
- The knowledge base is small, static, and trusted (no need to handle
  conflicting or user-submitted content in this prototype).
- One pod replica is acceptable for a prototype; this constrains the session
  store and database choices (see DESIGN_NOTES.md).
- "Escalation" means creating a reviewable record visible to support
  engineers, not integrating with a specific ticketing vendor.
