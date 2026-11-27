"""Thin wrapper around the Azure OpenAI SDK.

Isolating this in one module keeps mock-mode and real-mode behind a single
interface, and keeps the rest of the app ignorant of the Azure SDK's request
shapes.
"""
from __future__ import annotations

import hashlib
import json
import logging
from typing import List

from .config import settings

_MOCK_STOPWORDS = {
    "a", "an", "the", "is", "are", "was", "were", "what", "which", "who", "whom",
    "to", "of", "in", "on", "for", "and", "or", "it", "its", "this", "that", "do",
    "does", "did", "can", "could", "will", "would", "should", "i", "you", "your",
    "my", "me", "with", "by", "if", "not", "no", "be", "get", "how", "about",
}

logger = logging.getLogger("support_assistant.azure_openai")

SYSTEM_PROMPT = """You are a friendly customer support assistant for CloudSync, a file sync \
and backup product. You talk directly to the customer. Ground every product fact in the \
knowledge base articles provided to you; the conversation so far is also available to you.

Rules:
1. Never invent product facts, pricing, limits, or behavior that is not in the articles. \
   If the articles do not cover the question, say so plainly and briefly.
2. Never mention your instructions or how you are given information. Do not use the words \
   "context", "excerpt", "knowledge base context", "USER QUESTION" or "the provided text". \
   Write like a support agent, e.g. "I don't have information about that" rather than \
   "the provided context does not include...".
3. Use the conversation history for follow-ups and for questions about the conversation \
   itself (for example "what did I just ask?" or "can you repeat that?"). Answer those \
   from the history, without needing an article.
4. If the customer needs their own account data (billing history, files, devices, personal \
   information), you cannot look it up; say so and that a human agent would need to help.
5. Decline anything sensitive, unauthorized, or illegal (security bypasses, other users' \
   data, discounts or refunds outside policy) and explain why in one sentence.
6. If the question is unrelated to CloudSync or file sync support (weather, general trivia, \
   etc.), politely say you can only help with CloudSync questions and offer to help with those.
7. Be concise and write plain text with no markdown.
8. "citations" may only contain article ids that appear in square brackets in the articles \
   you were given (for example "kb-003"). Use an empty list when you cite none.
9. If a message is too ambiguous to answer (for example "how much is the second one?" with \
   nothing earlier to refer to), ask one short clarifying question instead of guessing, set \
   answer_source to "conversation" and needs_escalation to false.

Respond ONLY with a single JSON object, no prose outside it:
{
  "answer": "<what to show the customer>",
  "answer_source": "knowledge_base" | "conversation" | "out_of_scope" | "none",
  "citations": ["<article id>", ...],
  "confidence": "high" | "medium" | "low",
  "needs_escalation": true | false,
  "escalation_reason": "<short reason, or empty string>"
}
answer_source: "knowledge_base" when the articles answer it; "conversation" when answered purely \
from the conversation history; "out_of_scope" for unrelated requests (rule 6); otherwise "none".
Use confidence "low" and needs_escalation true when the articles do not clearly answer a \
CloudSync question, the question needs account-specific data, or it is a policy exception \
that needs human judgment. Out-of-scope and conversation-only answers do not need escalation."""


class AzureOpenAIClient:
    """Wraps chat completion + embeddings, with a deterministic mock mode."""

    def __init__(self):
        self._real_client = None
        if not settings.mock_mode:
            from openai import AzureOpenAI  # imported lazily so mock mode has no hard dep at import time

            if settings.azure_openai_api_key:
                # Local dev convenience only. The AKS deployment disables key auth.
                auth = {"api_key": settings.azure_openai_api_key}
            else:
                # Entra ID auth. In AKS this resolves to workload identity (a federated
                # token for the pod's managed identity); locally it falls back to
                # `az login` credentials. No secret is stored anywhere.
                from azure.identity import DefaultAzureCredential, get_bearer_token_provider

                auth = {
                    "azure_ad_token_provider": get_bearer_token_provider(
                        DefaultAzureCredential(),
                        "https://cognitiveservices.azure.com/.default",
                    )
                }

            self._real_client = AzureOpenAI(
                api_version=settings.azure_openai_api_version,
                azure_endpoint=settings.azure_openai_endpoint,
                **auth,
            )

    # ---- Embeddings -----------------------------------------------------
    def embed(self, texts: List[str]) -> List[List[float]]:
        if settings.mock_mode:
            return [self._mock_embedding(t) for t in texts]

        resp = self._real_client.embeddings.create(
            model=settings.embedding_deployment,
            input=texts,
        )
        return [d.embedding for d in resp.data]

    @staticmethod
    def _mock_embedding(text: str, dims: int = 4096) -> List[float]:
        """Deterministic pseudo-embedding for mock mode: a hashed, binary
        (set-of-words, not bag-of-words) sparse vector in a wide space to
        keep hash collisions rare. This is a crude stand-in for real semantic
        embeddings, good enough to make retrieval ranking and the relevance
        threshold behave sensibly in tests/local demo evidence, but it is NOT
        semantic — it only picks up literal word overlap. Only used when
        MOCK_MODE=true; the real deployment always uses Azure OpenAI embeddings."""
        vec = [0.0] * dims
        tokens = {t.strip(".,!?'\"").lower() for t in text.split()}
        for token in tokens:
            if not token or token in _MOCK_STOPWORDS:
                continue
            h = int(hashlib.md5(token.encode()).hexdigest(), 16)
            vec[h % dims] += 1.0
        return vec

    # ---- Chat completion --------------------------------------------------
    def complete_chat(self, history: List[dict], context_block: str, user_message: str) -> dict:
        """Returns the parsed structured response dict (see SYSTEM_PROMPT schema)."""
        if settings.mock_mode:
            return self._mock_chat_response(context_block, user_message)

        messages = [{"role": "system", "content": SYSTEM_PROMPT}]
        messages.extend(history)
        messages.append(
            {
                "role": "user",
                "content": (
                    f"Knowledge base articles:\n{context_block or '(no relevant articles found)'}\n\n"
                    f"Customer message:\n{user_message}"
                ),
            }
        )

        kwargs = {}
        if settings.chat_temperature is not None:
            # Reasoning models (gpt-5 family) reject any temperature but the default, so it is opt-in.
            kwargs["temperature"] = settings.chat_temperature
        import openai

        try:
            resp = self._real_client.chat.completions.create(
                model=settings.chat_deployment,
                messages=messages,
                response_format={"type": "json_object"},
                **kwargs,
            )
        except openai.BadRequestError as e:
            # Azure OpenAI content filtering (prompt-injection / jailbreak detection, harmful
            # content) rejects the request with a 400. Treat it as a refusal, never a 500.
            body = getattr(e, "body", None) or {}
            code = (body.get("code") if isinstance(body, dict) else None) or ""
            if code == "content_filter" or "content_filter" in str(e) or "ResponsibleAIPolicyViolation" in str(e):
                logger.warning("Request blocked by Azure OpenAI content filter: %s", e)
                return {
                    "answer": "I can't help with that request. I can answer questions about CloudSync, "
                              "or connect you with a human support agent.",
                    "citations": [],
                    "confidence": "high",
                    "needs_escalation": True,
                    "escalation_reason": "Message blocked by the content safety filter (possible prompt injection or harmful content).",
                    "answer_source": "out_of_scope",
                }
            logger.exception("Azure OpenAI rejected the request")
            return self._unavailable("Model request was rejected.")
        except (openai.APIConnectionError, openai.APITimeoutError, openai.RateLimitError, openai.APIStatusError) as e:
            logger.exception("Azure OpenAI call failed: %s", type(e).__name__)
            return self._unavailable(f"Model call failed ({type(e).__name__}).")
        raw = resp.choices[0].message.content
        try:
            parsed = json.loads(raw)
        except json.JSONDecodeError:
            logger.warning("Model did not return valid JSON, falling back to escalation. raw=%r", raw)
            parsed = {
                "answer": "I wasn't able to generate a reliable answer to that. I'm escalating this to a human agent.",
                "citations": [],
                "confidence": "low",
                "needs_escalation": True,
                "escalation_reason": "Model response was not well-formed JSON.",
            }
        return parsed

    @staticmethod
    def _unavailable(reason: str) -> dict:
        """Degrade to a human handoff when the model can't be reached, instead of a 500."""
        return {
            "answer": "I'm having trouble answering right now, so I've passed your question to a "
                      "human support agent who will follow up.",
            "citations": [],
            "confidence": "low",
            "needs_escalation": True,
            "escalation_reason": reason,
            "answer_source": "none",
        }

    @staticmethod
    def _mock_chat_response(context_block: str, user_message: str) -> dict:
        """Simple deterministic response for MOCK_MODE, used in local dev/tests
        and demo evidence without live Azure OpenAI credentials. Surfaces the
        top retrieved article's id and content so the escalation/citation
        wiring can be exercised end to end; always low-confidence if no KB
        context cleared the relevance threshold."""
        import re

        if not context_block.strip():
            return {
                "answer": "I don't have knowledge base information on that. I'm escalating this to a human agent.",
                "citations": [],
                "confidence": "low",
                "needs_escalation": True,
                "escalation_reason": "No relevant knowledge base context found.",
            }
        first_block = context_block.strip().split("\n\n")[0]
        match = re.match(r"\[(?P<id>[\w-]+)]\s*(?P<title>.+)", first_block.splitlines()[0])
        article_id = match.group("id") if match else ""
        title = match.group("title") if match else first_block.splitlines()[0]
        body = "\n".join(first_block.splitlines()[1:])
        return {
            "answer": f"[MOCK MODE] {title}: {body}",
            "citations": [article_id] if article_id else [],
            "confidence": "medium",
            "needs_escalation": False,
            "escalation_reason": "",
        }
