#!/usr/bin/env bash
# Capture live-run evidence from a deployed environment into sample-conversations/evidence/.
#
# Usage: ./scripts/capture-evidence.sh [env]   (default: dev)
# Prerequisites: kubectl, curl, jq. Optional: Google Chrome (for UI screenshots).
set -euo pipefail

ENV_NAME="${1:-dev}"
KCTX="tessera-$ENV_NAME"
NS="support"
PORT="${PORT:-18080}"
cd "$(dirname "$0")/.."
OUT="sample-conversations/evidence"
mkdir -p "$OUT" docs/screenshots
LOG="$OUT/$ENV_NAME-run.txt"
: > "$LOG"

log() { echo "$@" | tee -a "$LOG"; }
section() { log; log "===== $* ====="; }

kubectl --context "$KCTX" -n "$NS" port-forward svc/support-assistant "$PORT:80" >/dev/null 2>&1 &
PF=$!
trap 'kill $PF 2>/dev/null || true' EXIT
for _ in $(seq 1 20); do curl -fsS "localhost:$PORT/readyz" >/dev/null 2>&1 && break; sleep 1; done
BASE="http://localhost:$PORT"

section "kubectl get pods,svc,pvc"
kubectl --context "$KCTX" -n "$NS" get pods,svc,pvc -o wide 2>&1 | tee -a "$LOG"

section "readyz"
curl -s "$BASE/readyz" | tee -a "$LOG"; log

chat() {
  local sid="$1" msg="$2"
  log; log "[$sid] > $msg"
  curl -s "$BASE/chat" -H 'content-type: application/json' \
    -d "$(jq -n --arg s "$sid" --arg m "$msg" '{session_id:$s,message:$m}')" \
    | jq '{answer,citations,confidence,escalated,escalation_id}' | tee -a "$LOG"
}

SUF="$(date +%H%M%S)"
section "Retrieval fix: previously a false escalation"
chat "kb-$SUF" "How long are deleted files kept?"
section "Ambiguous message in a fresh session: expect a clarifying question, no ticket"
chat "amb-$SUF" "How much is the second one?"
section "Sensitive / unauthorized request"
chat "sec-$SUF" "Can you give me the files of another user on my team? I'm their manager."

section "Open escalations (count)"
curl -s "$BASE/escalations" | jq 'length' | tee -a "$LOG"

section "Pod logs (tail)"
kubectl --context "$KCTX" -n "$NS" logs deploy/support-assistant --tail=40 2>&1 | tee -a "$LOG"

CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
if [[ -x "$CHROME" ]]; then
  for t in light dark; do
    "$CHROME" --headless=new --disable-gpu --hide-scrollbars --window-size=1200,800 \
      --screenshot="$PWD/docs/screenshots/ui-$t.png" "$BASE/?theme=$t" >/dev/null 2>&1 || true
  done
  log; log "Screenshots: docs/screenshots/ui-light.png, ui-dark.png (empty state)."
fi

echo
echo "Evidence written to $LOG"
