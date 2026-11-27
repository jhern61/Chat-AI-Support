"""Knowledge base loading, embedding, and retrieval.

Design choice: a tiny in-process numpy vector index instead of a dedicated
vector database. The sample KB is ~15 short articles, so brute-force cosine
similarity over a (15, 1536) matrix is effectively free and avoids standing
up (and paying for) Azure AI Search / a vector DB for a take-home-sized
corpus. See DESIGN_NOTES.md for how this would change at real scale.
"""
from __future__ import annotations

import json
import logging
from dataclasses import dataclass
from typing import List

import numpy as np

from .azure_openai_client import AzureOpenAIClient
from .config import settings

logger = logging.getLogger("support_assistant.kb")


@dataclass
class Article:
    id: str
    title: str
    category: str
    content: str


@dataclass
class RetrievedChunk:
    article: Article
    score: float


class KnowledgeBase:
    """Loads KB articles and serves embedding-similarity retrieval."""

    def __init__(self, client: AzureOpenAIClient, kb_path: str | None = None):
        self._client = client
        self._kb_path = kb_path or settings.kb_path
        self.articles: List[Article] = []
        self._embeddings: np.ndarray | None = None

    def load(self) -> None:
        with open(self._kb_path, "r", encoding="utf-8") as f:
            raw = json.load(f)
        self.articles = [Article(**item) for item in raw]
        logger.info("Loaded %d knowledge base articles from %s", len(self.articles), self._kb_path)

        texts = [f"{a.title}\n{a.content}" for a in self.articles]
        vectors = self._client.embed(texts)
        matrix = np.array(vectors, dtype=np.float32)
        norms = np.linalg.norm(matrix, axis=1, keepdims=True)
        norms[norms == 0] = 1e-8
        self._embeddings = matrix / norms
        logger.info("Computed embeddings for KB: shape=%s", self._embeddings.shape)

    def retrieve(self, query: str, top_k: int | None = None) -> List[RetrievedChunk]:
        if self._embeddings is None:
            raise RuntimeError("KnowledgeBase.load() must be called before retrieve()")
        top_k = top_k or settings.top_k

        query_vec = np.array(self._client.embed([query])[0], dtype=np.float32)
        norm = np.linalg.norm(query_vec)
        if norm > 0:
            query_vec = query_vec / norm

        scores = self._embeddings @ query_vec
        ranked_idx = np.argsort(-scores)[:top_k]
        logger.info(
            "retrieval top scores (threshold %.2f): %s",
            settings.min_relevance_score,
            ", ".join(f"{self.articles[i].id}={scores[i]:.3f}" for i in ranked_idx),
        )
        return [RetrievedChunk(article=self.articles[i], score=float(scores[i])) for i in ranked_idx]
