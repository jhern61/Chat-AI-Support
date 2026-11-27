"""In-memory, per-process session store.

Trade-off (documented in DESIGN_NOTES.md): this keeps conversation context
scoped strictly to a session_id and is trivial to reason about, but it does
NOT survive pod restarts and does NOT work across multiple replicas, since
each pod has its own memory. The Helm chart therefore runs a single replica.
A production version would move this to Redis (Azure Cache for Redis) keyed
by session_id with the same TTL semantics, which is a drop-in swap behind
the SessionStore interface below.
"""
from __future__ import annotations

import threading
import time
from dataclasses import dataclass, field
from typing import Dict, List

from .config import settings


@dataclass
class Message:
    role: str  # "user" | "assistant"
    content: str


@dataclass
class Session:
    session_id: str
    messages: List[Message] = field(default_factory=list)
    last_active: float = field(default_factory=time.time)


class SessionStore:
    def __init__(self):
        self._sessions: Dict[str, Session] = {}
        self._lock = threading.Lock()

    def get_or_create(self, session_id: str) -> Session:
        with self._lock:
            self._evict_expired()
            session = self._sessions.get(session_id)
            if session is None:
                session = Session(session_id=session_id)
                self._sessions[session_id] = session
            return session

    def append(self, session_id: str, role: str, content: str) -> None:
        with self._lock:
            session = self._sessions.setdefault(session_id, Session(session_id=session_id))
            session.messages.append(Message(role=role, content=content))
            session.last_active = time.time()

    def history_as_openai_messages(self, session_id: str) -> List[dict]:
        with self._lock:
            session = self._sessions.get(session_id)
            if not session:
                return []
            trimmed = session.messages[-(settings.max_history_turns * 2):]
            return [{"role": m.role, "content": m.content} for m in trimmed]

    def _evict_expired(self) -> None:
        now = time.time()
        expired = [
            sid for sid, s in self._sessions.items()
            if now - s.last_active > settings.session_ttl_seconds
        ]
        for sid in expired:
            del self._sessions[sid]


# Process-wide singleton (fine for a single-replica deployment; see module docstring).
session_store = SessionStore()
