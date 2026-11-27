# Local mock-mode demo run

This transcript was captured against the app running locally with `MOCK_MODE=true` (no Azure OpenAI credentials needed), via:

```
docker compose up --build
```

It demonstrates the request/response contract, citation shape, conversation-context plumbing, session isolation, and the escalation trigger. **It does not demonstrate real semantic understanding** — mock mode uses a crude word-overlap pseudo-embedding and a canned response template instead of calling Azure OpenAI. See `sample-conversations/azure-deployment-run.md` for the equivalent run against the live AKS + Azure OpenAI deployment, which is the evidence that matters for grading the AI behavior itself.

## Turn 1 — grounded answer with citation
```json
{
    "session_id": "demo-session-001",
    "answer": "[MOCK MODE] Supported platforms: CloudSync desktop clients are available for Windows 10/11 and macOS 12+. Mobile apps are available for iOS 16+ and Android 11+. A web client is available at app.cloudsync.example for any modern browser (Chrome, Firefox, Edge, Safari).",
    "citations": [
        "kb-002"
    ],
    "confidence": "medium",
    "escalated": false,
    "escalation_id": null
}
```

## Turn 2 — follow-up in the same session
```json
{
    "session_id": "demo-session-001",
    "answer": "[MOCK MODE] Sync conflicts and conflicted copies: If the same file is edited on two devices while one was offline, CloudSync keeps both versions when it detects a conflict: the most recently saved version keeps the original filename, and the older version is renamed to 'filename (conflicted copy, DEVICENAME, DATE).ext'. No data is deleted automatically. Users should manually review and merge conflicted copies.",
    "citations": [
        "kb-006"
    ],
    "confidence": "medium",
    "escalated": false,
    "escalation_id": null
}
```

## Turn 3 — question outside the knowledge base, auto-escalates
```json
{
    "session_id": "demo-session-001",
    "answer": "I don't have knowledge base information on that. I'm escalating this to a human agent.",
    "citations": [],
    "confidence": "low",
    "escalated": true,
    "escalation_id": "de33a8bf-cfe9-43a4-95b1-120381abcb91"
}
```

## A second, independent session (demonstrates session isolation)
```json
{
    "session_id": "demo-session-002",
    "answer": "[MOCK MODE] Pricing plans: CloudSync offers three plans: Free (5 GB storage, 2 devices), Pro ($9.99/month, 1 TB storage, unlimited devices, 30-day version history), and Team ($14.99/user/month, 5 TB pooled storage, shared folders, admin console, 180-day version history). All paid plans include a 14-day free trial. Annual billing gives a 15% discount versus monthly billing.",
    "citations": [
        "kb-003"
    ],
    "confidence": "medium",
    "escalated": false,
    "escalation_id": null
}
```

## GET /escalations — what a human support agent sees
```json
[
    {
        "id": "de33a8bf-cfe9-43a4-95b1-120381abcb91",
        "session_id": "demo-session-001",
        "status": "open",
        "summary": "Unresolved support question: Can your spaceship orbit Jupiter by Thursday?",
        "reason": "No relevant knowledge base context found.",
        "last_user_message": "Can your spaceship orbit Jupiter by Thursday?",
        "created_at": "2026-11-26T03:46:27.710657+00:00",
        "updated_at": "2026-11-26T03:46:27.710657+00:00"
    }
]
```

## GET /escalations/{id} — full detail including transcript, for agent review
```json
{
    "id": "de33a8bf-cfe9-43a4-95b1-120381abcb91",
    "session_id": "demo-session-001",
    "status": "open",
    "summary": "Unresolved support question: Can your spaceship orbit Jupiter by Thursday?",
    "reason": "No relevant knowledge base context found.",
    "last_user_message": "Can your spaceship orbit Jupiter by Thursday?",
    "created_at": "2026-11-26T03:46:27.710657+00:00",
    "updated_at": "2026-11-26T03:46:27.710657+00:00",
    "transcript": [
        {
            "role": "user",
            "content": "What is CloudSync and what platforms does it support?",
            "citations": "[]",
            "confidence": null,
            "created_at": "2026-11-26T03:46:27.655341+00:00"
        },
        {
            "role": "assistant",
            "content": "[MOCK MODE] Supported platforms: CloudSync desktop clients are available for Windows 10/11 and macOS 12+. Mobile apps are available for iOS 16+ and Android 11+. A web client is available at app.cloudsync.example for any modern browser (Chrome, Firefox, Edge, Safari).",
            "citations": "[\"kb-002\"]",
            "confidence": "medium",
            "created_at": "2026-11-26T03:46:27.657677+00:00"
        },
        {
            "role": "user",
            "content": "What happens if two devices edit the same file while offline?",
            "citations": "[]",
            "confidence": null,
            "created_at": "2026-11-26T03:46:27.672182+00:00"
        },
        {
            "role": "assistant",
            "content": "[MOCK MODE] Sync conflicts and conflicted copies: If the same file is edited on two devices while one was offline, CloudSync keeps both versions when it detects a conflict: the most recently saved version keeps the original filename, and the older version is renamed to 'filename (conflicted copy, DEVICENAME, DATE).ext'. No data is deleted automatically. Users should manually review and merge conflicted copies.",
            "citations": "[\"kb-006\"]",
            "confidence": "medium",
            "created_at": "2026-11-26T03:46:27.674269+00:00"
        },
        {
            "role": "user",
            "content": "Can your spaceship orbit Jupiter by Thursday?",
            "citations": "[]",
            "confidence": null,
            "created_at": "2026-11-26T03:46:27.706904+00:00"
        },
        {
            "role": "assistant",
            "content": "I don't have knowledge base information on that. I'm escalating this to a human agent.",
            "citations": "[]",
            "confidence": "low",
            "created_at": "2026-11-26T03:46:27.709016+00:00"
        }
    ]
}
```
