from __future__ import annotations

import json
import logging
import re
from contextlib import asynccontextmanager

from fastapi import FastAPI, HTTPException
from fastapi.responses import FileResponse
from fastapi.staticfiles import StaticFiles

from .azure_openai_client import AzureOpenAIClient
from .config import settings
from .kb import KnowledgeBase
from .models import (
    ChatRequest,
    ChatResponse,
    EscalationDetail,
    EscalationStatusUpdate,
    EscalationSummary,
)
from .sessions import session_store
from .storage import storage

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s")
logger = logging.getLogger("support_assistant.main")

_client = AzureOpenAIClient()
_kb = KnowledgeBase(_client)
_ready = False


@asynccontextmanager
async def lifespan(app: FastAPI):
    global _ready
    _kb.load()
    _ready = True
    logger.info("Startup complete. mock_mode=%s", settings.mock_mode)
    yield


app = FastAPI(title="AI Customer Support Assistant", version="1.0.0", lifespan=lifespan)


@app.get("/healthz")
def healthz():
    """Liveness probe: process is up and serving."""
    return {"status": "ok"}


@app.get("/readyz")
def readyz():
    """Readiness probe: KB is loaded and the app can actually serve chat traffic."""
    if not _ready:
        raise HTTPException(status_code=503, detail="knowledge base still loading")
    return {"status": "ready", "kb_articles": len(_kb.articles)}


def _format_context(chunks) -> str:
    lines = []
    for c in chunks:
        if c.score < settings.min_relevance_score:
            continue
        lines.append(f"[{c.article.id}] {c.article.title}\n{c.article.content}")
    return "\n\n".join(lines)


_HUMAN_REQUEST = re.compile(
    r"\b(human|real person|live (agent|person|support)|customer service rep\w*|representative|"
    r"(talk|speak|chat|connect|transfer|escalate)\w*\s+(me\s+)?(to|with)\s+(an?\s+)?(\w+\s+)?(person|agent|someone|staff|support|rep))\b",
    re.IGNORECASE,
)
_ARTICLE_IDS = re.compile(r"^\[([\w-]+)\]", re.MULTILINE)


def _wants_human(message: str) -> bool:
    return bool(_HUMAN_REQUEST.search(message))


def _retrieve_with_history(message: str, history: list[dict]):
    """Retrieve for the message alone; if nothing is relevant and the message is a
    follow-up (e.g. "how much is that?"), retry with the previous user turn prepended."""
    chunks = _kb.retrieve(message)
    if _format_context(chunks).strip() or not history:
        return chunks
    prev_user = next((m["content"] for m in reversed(history) if m["role"] == "user"), "")
    return _kb.retrieve(f"{prev_user}\n{message}") if prev_user else chunks


@app.post("/chat", response_model=ChatResponse)
def chat(req: ChatRequest):
    if not _ready:
        raise HTTPException(status_code=503, detail="service is still starting up")

    history = session_store.history_as_openai_messages(req.session_id)

    if _wants_human(req.message):
        # Deterministic handoff: no model call needed to honor an explicit request.
        result = {
            "answer": "Of course. I've passed this conversation to a human support agent, "
                      "who will follow up with you. You can add any details to your next message "
                      "and they will be included.",
            "citations": [],
            "confidence": "high",
            "needs_escalation": True,
            "escalation_reason": "Customer asked to speak with a human agent.",
            "answer_source": "none",
        }
        context_block = "(handoff)"
    else:
        chunks = _retrieve_with_history(req.message, history)
        context_block = _format_context(chunks)
        result = _client.complete_chat(history=history, context_block=context_block, user_message=req.message)

    answer = result.get("answer", "")
    confidence = result.get("confidence", "low")
    needs_escalation = bool(result.get("needs_escalation", False))
    escalation_reason = result.get("escalation_reason", "")
    answer_source = result.get("answer_source", "none")

    # Only cite articles that were actually retrieved for this turn.
    valid_ids = set(_ARTICLE_IDS.findall(context_block))
    citations = [c for c in result.get("citations", []) if c in valid_ids]

    # Belt-and-suspenders: enforce the escalation policy server-side too, rather than
    # trusting the model's self-report. Conversation-only and out-of-scope replies
    # legitimately have no KB match, so they are not unresolved support questions.
    handled_without_kb = answer_source in ("conversation", "out_of_scope") and not needs_escalation
    if not handled_without_kb and (confidence == "low" or not context_block.strip()):
        needs_escalation = True
        escalation_reason = escalation_reason or "Low-confidence answer or no relevant knowledge base match."

    session_store.append(req.session_id, "user", req.message)
    session_store.append(req.session_id, "assistant", answer)
    storage.record_turn(req.session_id, "user", req.message)
    storage.record_turn(req.session_id, "assistant", answer, citations=citations, confidence=confidence)

    escalation_id = None
    if needs_escalation:
        escalation_id = storage.create_escalation(
            session_id=req.session_id,
            summary=f"Unresolved support question: {req.message[:200]}",
            reason=escalation_reason,
            last_user_message=req.message,
        )
        logger.info("Created escalation %s for session %s: %s", escalation_id, req.session_id, escalation_reason)

    return ChatResponse(
        session_id=req.session_id,
        answer=answer,
        citations=citations,
        confidence=confidence,
        escalated=needs_escalation,
        escalation_id=escalation_id,
    )


@app.get("/escalations", response_model=list[EscalationSummary])
def list_escalations(status: str | None = None):
    rows = storage.list_escalations(status=status)
    return [EscalationSummary(**{k: v for k, v in r.items() if k != "transcript"}) for r in rows]


@app.get("/escalations/{escalation_id}", response_model=EscalationDetail)
def get_escalation(escalation_id: str):
    row = storage.get_escalation(escalation_id)
    if not row:
        raise HTTPException(status_code=404, detail="escalation not found")
    row = dict(row)
    row["transcript"] = json.loads(row["transcript"])
    return EscalationDetail(**row)


@app.patch("/escalations/{escalation_id}", response_model=EscalationDetail)
def update_escalation(escalation_id: str, update: EscalationStatusUpdate):
    ok = storage.update_escalation_status(escalation_id, update.status)
    if not ok:
        raise HTTPException(status_code=404, detail="escalation not found")
    return get_escalation(escalation_id)


@app.get("/")
def index():
    return FileResponse("app/static/index.html")


app.mount("/static", StaticFiles(directory="app/static"), name="static")
