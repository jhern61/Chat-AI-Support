from typing import List, Optional

from pydantic import BaseModel, Field


class ChatRequest(BaseModel):
    session_id: str = Field(..., description="Client-generated opaque session identifier")
    message: str = Field(..., min_length=1, max_length=4000)


class ChatResponse(BaseModel):
    session_id: str
    answer: str
    citations: List[str]
    confidence: str
    escalated: bool
    escalation_id: Optional[str] = None


class EscalationSummary(BaseModel):
    id: str
    session_id: str
    status: str
    summary: str
    reason: str
    last_user_message: str
    created_at: str
    updated_at: str


class EscalationDetail(EscalationSummary):
    transcript: list


class EscalationStatusUpdate(BaseModel):
    status: str = Field(..., pattern="^(open|in_progress|resolved|closed)$")
