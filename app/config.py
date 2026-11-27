"""Centralized configuration, read from environment variables.

All Azure OpenAI configuration is expected to come from env vars so the same
container image works unmodified across local dev, docker-compose, and AKS
(where the values are injected via ConfigMap/Secret). Nothing here should be
hardcoded to a specific Azure resource.
"""
import os
from dataclasses import dataclass


@dataclass(frozen=True)
class Settings:
    azure_openai_endpoint: str = os.environ.get("AZURE_OPENAI_ENDPOINT", "")
    azure_openai_api_key: str = os.environ.get("AZURE_OPENAI_API_KEY", "")
    azure_openai_api_version: str = os.environ.get("AZURE_OPENAI_API_VERSION", "2025-04-01-preview")
    chat_deployment: str = os.environ.get("AZURE_OPENAI_CHAT_DEPLOYMENT", "gpt-5-mini")
    # Unset = model default. Set (e.g. 0.1) only for non-reasoning chat models.
    chat_temperature: "float | None" = float(os.environ["AZURE_OPENAI_CHAT_TEMPERATURE"]) if os.environ.get("AZURE_OPENAI_CHAT_TEMPERATURE") else None
    embedding_deployment: str = os.environ.get("AZURE_OPENAI_EMBEDDING_DEPLOYMENT", "text-embedding-3-small")

    # Retrieval / behavior tuning
    top_k: int = int(os.environ.get("RETRIEVAL_TOP_K", "4"))
    # 0.40 is a starting point (tune from the retrieval score logs) for real semantic embeddings (text-embedding-3-small cosine
    # similarity on short passages). The deterministic hash-based mock embedding
    # used in MOCK_MODE produces much lower absolute scores for genuinely
    # relevant matches, so it gets a separate, lower default; override either
    # with MIN_RELEVANCE_SCORE regardless of mode.
    min_relevance_score: float = float(
        os.environ.get(
            "MIN_RELEVANCE_SCORE",
            "0.18" if os.environ.get("MOCK_MODE", "false").lower() == "true" else "0.40",
        )
    )
    escalation_confidence_threshold: str = os.environ.get("ESCALATION_CONFIDENCE_THRESHOLD", "low")

    # Storage
    db_path: str = os.environ.get("DB_PATH", "/data/support_assistant.db")
    kb_path: str = os.environ.get("KB_PATH", os.path.join(os.path.dirname(__file__), "kb_data", "articles.json"))

    # Session handling
    session_ttl_seconds: int = int(os.environ.get("SESSION_TTL_SECONDS", str(60 * 60 * 2)))  # 2 hours
    max_history_turns: int = int(os.environ.get("MAX_HISTORY_TURNS", "8"))

    # Mock mode lets the app run (and the UI/tests be exercised) without live
    # Azure OpenAI credentials, using deterministic canned responses. This is
    # NOT used for the real deployment evidence, but keeps local dev/CI fast
    # and unblocks reviewers who don't want to provision Azure OpenAI just to
    # click around the UI.
    mock_mode: bool = os.environ.get("MOCK_MODE", "false").lower() == "true"


settings = Settings()
