"""Durable storage for conversation turns and escalations, backed by SQLite.

SQLite is used instead of a managed database for the same reason as the
in-memory vector index: this is a single-replica take-home deployment, and
SQLite on a PersistentVolumeClaim is enough to survive pod restarts/evictions
without provisioning (and paying for) Azure SQL or Postgres Flexible Server.
See DESIGN_NOTES.md for the production path (Postgres + connection pooling)
once this needs to scale beyond one replica.
"""
from __future__ import annotations

import datetime
import json
import os
import sqlite3
import threading
import uuid
from contextlib import contextmanager
from typing import Any, Dict, List, Optional

from .config import settings

_SCHEMA = """
CREATE TABLE IF NOT EXISTS conversation_turns (
    id TEXT PRIMARY KEY,
    session_id TEXT NOT NULL,
    role TEXT NOT NULL,
    content TEXT NOT NULL,
    citations TEXT,
    confidence TEXT,
    created_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS escalations (
    id TEXT PRIMARY KEY,
    session_id TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'open',
    summary TEXT NOT NULL,
    reason TEXT NOT NULL,
    last_user_message TEXT NOT NULL,
    transcript TEXT NOT NULL,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_turns_session ON conversation_turns(session_id);
CREATE INDEX IF NOT EXISTS idx_escalations_session ON escalations(session_id);
"""

_lock = threading.Lock()


class Storage:
    def __init__(self, db_path: str | None = None):
        self._db_path = db_path or settings.db_path
        os.makedirs(os.path.dirname(self._db_path) or ".", exist_ok=True)
        with self._connect() as conn:
            conn.executescript(_SCHEMA)

    @contextmanager
    def _connect(self):
        conn = sqlite3.connect(self._db_path, timeout=10)
        conn.row_factory = sqlite3.Row
        try:
            yield conn
            conn.commit()
        finally:
            conn.close()

    def record_turn(
        self,
        session_id: str,
        role: str,
        content: str,
        citations: Optional[List[str]] = None,
        confidence: Optional[str] = None,
    ) -> None:
        with _lock, self._connect() as conn:
            conn.execute(
                "INSERT INTO conversation_turns (id, session_id, role, content, citations, confidence, created_at) "
                "VALUES (?, ?, ?, ?, ?, ?, ?)",
                (
                    str(uuid.uuid4()),
                    session_id,
                    role,
                    content,
                    json.dumps(citations or []),
                    confidence,
                    datetime.datetime.now(datetime.timezone.utc).isoformat(),
                ),
            )

    def get_transcript(self, session_id: str) -> List[Dict[str, Any]]:
        with _lock, self._connect() as conn:
            rows = conn.execute(
                "SELECT role, content, citations, confidence, created_at FROM conversation_turns "
                "WHERE session_id = ? ORDER BY created_at ASC",
                (session_id,),
            ).fetchall()
            return [dict(r) for r in rows]

    def create_escalation(
        self,
        session_id: str,
        summary: str,
        reason: str,
        last_user_message: str,
    ) -> str:
        escalation_id = str(uuid.uuid4())
        transcript = json.dumps(self.get_transcript(session_id))
        now = datetime.datetime.now(datetime.timezone.utc).isoformat()
        with _lock, self._connect() as conn:
            conn.execute(
                "INSERT INTO escalations (id, session_id, status, summary, reason, last_user_message, "
                "transcript, created_at, updated_at) VALUES (?, ?, 'open', ?, ?, ?, ?, ?, ?)",
                (escalation_id, session_id, summary, reason, last_user_message, transcript, now, now),
            )
        return escalation_id

    def list_escalations(self, status: Optional[str] = None) -> List[Dict[str, Any]]:
        with _lock, self._connect() as conn:
            if status:
                rows = conn.execute(
                    "SELECT * FROM escalations WHERE status = ? ORDER BY created_at DESC", (status,)
                ).fetchall()
            else:
                rows = conn.execute("SELECT * FROM escalations ORDER BY created_at DESC").fetchall()
            return [dict(r) for r in rows]

    def get_escalation(self, escalation_id: str) -> Optional[Dict[str, Any]]:
        with _lock, self._connect() as conn:
            row = conn.execute("SELECT * FROM escalations WHERE id = ?", (escalation_id,)).fetchone()
            return dict(row) if row else None

    def update_escalation_status(self, escalation_id: str, status: str) -> bool:
        with _lock, self._connect() as conn:
            cur = conn.execute(
                "UPDATE escalations SET status = ?, updated_at = ? WHERE id = ?",
                (status, datetime.datetime.now(datetime.timezone.utc).isoformat(), escalation_id),
            )
            return cur.rowcount > 0


storage = Storage()
