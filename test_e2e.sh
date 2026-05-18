#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────
# Privacy Filter — End-to-End Test Script
# ─────────────────────────────────────────────────────────────
# Starts the server, waits for the model to load, then hits
# /api/sanitize with several test payloads and validates the
# response shape, entity detection, and HTML output.
#
# Usage:
#   ./test_e2e.sh              # with virtualenv (./venv)
#   ./test_e2e.sh -p python3   # custom Python command
#
# Options:
#   -p CMD     Python command to use (default: ./venv/bin/python3)
#   -h         Show help
# ─────────────────────────────────────────────────────────────

set -euo pipefail

# ── Config ──────────────────────────────────────────────────
PORT=8765
BASE_URL="http://0.0.0.0:${PORT}"
PYTHON="./venv/bin/python3"
SERVER_PID=""
TIMEOUT=120          # seconds to wait for model load
PASSED=0
FAILED=0
GREEN="\033[0;32m"
RED="\033[0;31m"
BOLD="\033[1m"
RESET="\033[0m"

# ── Helpers ─────────────────────────────────────────────────
die() { echo -e "${RED}FATAL:${RESET} $*" >&2; exit 1; }

pass() { echo -e "  ${GREEN}✓ PASS${RESET}  $1"; PASSED=$((PASSED + 1)); }
fail() { echo -e "  ${RED}✗ FAIL${RESET}  $1 — $2"; FAILED=$((FAILED + 1)); }

cleanup() {
    if [ -n "$SERVER_PID" ] && kill -0 "$SERVER_PID" 2>/dev/null; then
        echo -e "\n[cleanup] Stopping server (pid $SERVER_PID)..."
        kill -9 "$SERVER_PID" 2>/dev/null || true
    fi
    # Make sure nothing is left on the port
    lsof -ti ":${PORT}" | xargs kill -9 2>/dev/null || true
}

trap cleanup EXIT INT TERM

# ── Parse args ──────────────────────────────────────────────
while getopts "p:h" opt; do
    case "$opt" in
        p) PYTHON="$OPTARG" ;;
        h) echo "Usage: $0 [-p PYTHON_CMD]"; exit 0 ;;
        *) exit 1 ;;
    esac
done

# ── Pre-flight ──────────────────────────────────────────────
echo "=== Privacy Filter E2E Tests ==="
echo ""

if [ ! -f server.py ]; then
    die "server.py not found — run from project root"
fi

if ! command -v curl &>/dev/null; then
    die "curl is required"
fi

if ! command -v jq &>/dev/null; then
    die "jq is required (brew install jq / apt install jq)"
fi

echo "[preflight] Python: $PYTHON"
$PYTHON --version || die "Python not found"

# ── Start server ────────────────────────────────────────────
echo "[server] Starting on port $PORT..."
lsof -ti ":${PORT}" | xargs kill -9 2>/dev/null || true
sleep 1

$PYTHON server.py > /tmp/privacy-filter-server.log 2>&1 &
SERVER_PID=$!
echo "[server] PID $SERVER_PID"

# ── Wait for model ──────────────────────────────────────────
echo "[model] Waiting up to ${TIMEOUT}s for model to load..."
START_TS=$(date +%s)
while true; do
    STATUS=$(curl -s --max-time 3 "${BASE_URL}/api/status" 2>/dev/null || echo '{"ready":false}')
    READY=$(echo "$STATUS" | jq -r '.ready // false')
    if [ "$READY" = "true" ]; then
        echo "[model] Ready."
        break
    fi
    ELAPSED=$(( $(date +%s) - START_TS ))
    if [ "$ELAPSED" -ge "$TIMEOUT" ]; then
        echo "--- server log ---"
        cat /tmp/privacy-filter-server.log
        echo "--- end log ---"
        die "Model did not load within ${TIMEOUT}s"
    fi
    sleep 2
done

echo ""
echo "────────────────────────────────────────────"
echo "  Running API tests"
echo "────────────────────────────────────────────"
echo ""

# ── Test helpers ────────────────────────────────────────────
assert_status() {
    local code="$1" desc="$2"
    if [ "$code" -eq 200 ]; then pass "$desc"; else fail "$desc" "HTTP $code"; fi
}

assert_json_key() {
    local json="$1" key="$2" desc="$3"
    local val
    val=$(echo "$json" | jq -r ".${key} // empty" 2>/dev/null)
    if [ -n "$val" ]; then pass "$desc"; else fail "$desc" "missing key '$key'"; fi
}

assert_gt() {
    local json="$1" key="$2" min="$3" desc="$4"
    local val
    val=$(echo "$json" | jq -r ".${key} // 0" 2>/dev/null)
    if [ "${val}" -gt "$min" ]; then pass "$desc"; else fail "$desc" "$key=$val (expected > $min)"; fi
}

assert_entity_type() {
    local json="$1" expected="$2" desc="$3"
    local found
    found=$(echo "$json" | jq -r --arg t "$expected" '[.entities[].type] | index($t) // "NOTFOUND"')
    if [ "$found" != "NOTFOUND" ]; then pass "$desc";
    else fail "$desc" "entity type '$expected' not found"; fi
}

assert_entity_structure() {
    local json="$1" desc="$2"
    local keys
    keys=$(echo "$json" | jq -r '.entities[0] | keys | sort | join(",")')
    if [ "$keys" = "end,start,type,word" ]; then
        pass "$desc"
    else
        fail "$desc" "entity keys: $keys (expected: end,start,type,word)"
    fi
}

assert_html_contains() {
    local json="$1" needle="$2" desc="$3"
    local html
    html=$(echo "$json" | jq -r '.html // ""')
    if echo "$html" | grep -qF "$needle"; then pass "$desc";
    else fail "$desc" "HTML missing '$needle'"; fi
}

# ── Test 1: /api/status ─────────────────────────────────────
echo "── Test 1: /api/status ──"
STATUS_RESP=$(curl -s -w "\n%{http_code}" "${BASE_URL}/api/status")
STATUS_CODE=$(echo "$STATUS_RESP" | tail -1)
STATUS_JSON=$(echo "$STATUS_RESP" | sed '$d')

assert_status "$STATUS_CODE" "GET /api/status returns 200"
assert_json_key "$STATUS_JSON" "ready" "Has 'ready' field"
assert_json_key "$STATUS_JSON" "loading" "Has 'loading' field"
echo ""

# ── Test 2: PII detection — email + phone + name ────────────
echo "── Test 2: PII detection (email, phone, name) ──"
TEXT="My name is John Smith, reach me at john@example.com or call 555-123-4567"
RESP=$(curl -s -w "\n%{http_code}" -X POST "${BASE_URL}/api/sanitize" \
    -H "Content-Type: application/json" \
    -d "$(jq -nc --arg t "$TEXT" '{text: $t}')")
CODE=$(echo "$RESP" | tail -1)
JSON=$(echo "$RESP" | sed '$d')

assert_status "$CODE" "POST /api/sanitize returns 200"
assert_json_key "$JSON" "html"       "Has 'html' field"
assert_json_key "$JSON" "entities"   "Has 'entities' field"
assert_json_key "$JSON" "latency_ms" "Has 'latency_ms' field"
assert_json_key "$JSON" "types"      "Has 'types' field"
assert_json_key "$JSON" "hits"       "Has 'hits' field"
assert_gt "$JSON" "hits" 0 "Detected at least 1 PII entity"
assert_gt "$JSON" "latency_ms" 0 "Latency > 0 ms"
assert_entity_type "$JSON" "private_email"  "Detected: email"
assert_entity_type "$JSON" "private_person" "Detected: person name"
assert_entity_type "$JSON" "private_phone"  "Detected: phone number"

# Entity structure
HIT_COUNT=$(echo "$JSON" | jq '.entities | length')
assert_entity_structure "$JSON" "Entity has keys: type, word, start, end"

# Validate entity offsets — the word at that start/end should match
while read -r ent; do
    WORD=$(echo "$ent" | jq -r '.word')
    S=$(echo "$ent" | jq -r '.start')
    E=$(echo "$ent" | jq -r '.end')
    SLICE="${TEXT:$S:$((E - S))}"
    if [ "$SLICE" = "$WORD" ]; then
        pass "Offset check: '$WORD' at [$S:$E]"
    else
        fail "Offset check: '$WORD' at [$S:$E]" "text slice='$SLICE'"
    fi
done < <(echo "$JSON" | jq -c '.entities[]')

# HTML contains expected span
assert_html_contains "$JSON" 'pii-email'  "HTML has pii-email span"
assert_html_contains "$JSON" 'pii-name'   "HTML has pii-name span"
assert_html_contains "$JSON" 'pii-phone'  "HTML has pii-phone span"
assert_html_contains "$JSON" 'border-bottom' "HTML has border-bottom style"
echo ""

# ── Test 3: URLs and addresses ──────────────────────────────
echo "── Test 3: URLs and addresses ──"
TEXT3="Visit https://example.com or 123 Main St, Springfield, IL 62701"
RESP3=$(curl -s -w "\n%{http_code}" -X POST "${BASE_URL}/api/sanitize" \
    -H "Content-Type: application/json" \
    -d "$(jq -nc --arg t "$TEXT3" '{text: $t}')")
CODE3=$(echo "$RESP3" | tail -1)
JSON3=$(echo "$RESP3" | sed '$d')

assert_status "$CODE3" "POST /api/sanitize returns 200"
assert_json_key "$JSON3" "entities" "Has entities"
assert_entity_type "$JSON3" "private_url"     "Detected: URL"
assert_entity_type "$JSON3" "private_address"  "Detected: address"
echo ""

# ── Test 4: Empty text ──────────────────────────────────────
echo "── Test 4: Empty text ──"
RESP4=$(curl -s -w "\n%{http_code}" -X POST "${BASE_URL}/api/sanitize" \
    -H "Content-Type: application/json" \
    -d '{"text":""}')
CODE4=$(echo "$RESP4" | tail -1)
JSON4=$(echo "$RESP4" | sed '$d')

assert_status "$CODE4" "POST /api/sanitize (empty) returns 200"
HITS4=$(echo "$JSON4" | jq -r '.hits // -1')
if [ "$HITS4" = "0" ]; then pass "Empty text → 0 hits";
else fail "Empty text → $HITS4 hits (expected 0)" ""; fi

HTML4=$(echo "$JSON4" | jq -r '.html // ""')
if [ "$HTML4" = "" ]; then pass "Empty text → empty html";
else fail "Empty text → non-empty html" ""; fi
echo ""

# ── Test 5: 404 on bad endpoint ─────────────────────────────
echo "── Test 5: Error handling ──"
RESP5=$(curl -s -o /dev/null -w "%{http_code}" "${BASE_URL}/api/nonexistent")
if [ "$RESP5" = "404" ]; then pass "GET /api/nonexistent → 404";
else fail "GET /api/nonexistent → $RESP5 (expected 404)" ""; fi

RESP6=$(curl -s -o /dev/null -w "%{http_code}" -X POST "${BASE_URL}/nonexistent")
if [ "$RESP6" = "404" ]; then pass "POST /nonexistent → 404";
else fail "POST /nonexistent → $RESP6 (expected 404)" ""; fi
echo ""

# ── Test 6: /api/sanitize with no text key ──────────────────
echo "── Test 6: Missing text field ──"
RESP7=$(curl -s -w "\n%{http_code}" -X POST "${BASE_URL}/api/sanitize" \
    -H "Content-Type: application/json" \
    -d '{}')
CODE7=$(echo "$RESP7" | tail -1)
if [ "$CODE7" = "200" ]; then pass "Missing text field → 200 (graceful fallback)";
else fail "Missing text field → $CODE7" ""; fi
echo ""

# ── Report ──────────────────────────────────────────────────
echo "────────────────────────────────────────────"
TOTAL=$((PASSED + FAILED))
echo -e "Results: ${GREEN}${PASSED} passed${RESET}, ${RED}${FAILED} failed${RESET} ($TOTAL total)"
echo "────────────────────────────────────────────"

if [ "$FAILED" -gt 0 ]; then
    echo -e "\n${RED}Some tests FAILED.${RESET}"
    echo "Server log: /tmp/privacy-filter-server.log"
    exit 1
else
    echo -e "\n${GREEN}All tests passed!${RESET}"
fi
