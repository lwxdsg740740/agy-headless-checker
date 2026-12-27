#!/bin/bash
# agy-check.sh — a hardened wrapper for running the Antigravity CLI (`agy`)
# in headless / non-interactive mode as an independent checker.
#
# What it adds over a bare `agy -p "..."` call:
#   - JSON envelope capture: .json (raw) + .md (response body) + .conversation_id
#   - File-pointer handoff: attachments are staged into inbox/<run>/ with a
#     sha256 MANIFEST, instead of inlining full text into the prompt
#   - Empty-response detection: a run that ends status=SUCCESS with an empty
#     response, or with denied_actions in the envelope, is flagged
#     EMPTY_OR_DENIED and must NOT be counted as a successful check
#     (see docs/EMPTY-RESPONSES.md for why this happens)
#   - Optional JSON Schema enforcement for structured checker output
#   - Conversation resume (--conversation <id> / --continue)
#
# Usage:
#   agy-check.sh <tier> <prompt-file> [run-name] [options]
# Options:
#   --conversation <id>   resume a specific conversation (send only the delta)
#   --continue            resume the most recent conversation
#   --file <path>         attach a file by pointer (repeatable); the file is
#                         staged under inbox/<run>/ and listed in a MANIFEST
#                         with its sha256; agy reads it itself
#   --schema <file>       JSON Schema file, forces structured output
#   --format <json|text>  default json
#
# Environment:
#   AGY_BIN   path to the agy binary (default: `agy` from PATH)
#   AGY_WORK  working directory for out/ logs/ inbox/ (default: ~/agy-work)
#   AGY_MODE  plan | accept-edits (default: plan, read-only)
#   AGY_MODEL_<TIER>  model id for a tier, e.g. AGY_MODEL_HIGH=my-model-high
#                     (list valid ids with `agy models`; tiers are just
#                     names you map yourself — no model ids are baked in)
#   AGY_CONVERSATION / AGY_CONTINUE=1 / AGY_FORMAT=json|text
#
# Rules baked in:
#   - Runs only inside $AGY_WORK; never passes --dangerously-skip-permissions.
#   - Editing modes are opt-in via AGY_MODE and should point at a sandbox copy.
set -euo pipefail
AGY="${AGY_BIN:-agy}"
WORK="${AGY_WORK:-$HOME/agy-work}"
TIER="${1:-high}"
PROMPT_FILE="${2:?usage: agy-check.sh <tier> <prompt-file> [run-name] [options]}"
OUT_NAME="${3:-run-$(date +%Y%m%d-%H%M%S)}"
shift $(( $# >= 3 ? 3 : $# ))

CONVERSATION="${AGY_CONVERSATION:-}"
CONTINUE=0; [ "${AGY_CONTINUE:-0}" = "1" ] && CONTINUE=1
FORMAT="${AGY_FORMAT:-json}"
SCHEMA=""
FILES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --conversation) CONVERSATION="${2:?--conversation needs an id}"; shift 2 ;;
    --continue) CONTINUE=1; shift ;;
    --file) FILES+=("${2:?--file needs a path}"); shift 2 ;;
    --schema) SCHEMA="${2:?--schema needs a file}"; shift 2 ;;
    --format) FORMAT="${2:?--format needs json|text}"; shift 2 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

# Tier -> model id comes from the environment: AGY_MODEL_<TIER_UPPERCASE>
TIER_ENV="AGY_MODEL_$(echo "$TIER" | tr 'a-z-' 'A-Z_')"
MODEL="${!TIER_ENV:-}"
[ -n "$MODEL" ] || { echo "no model mapped for tier '$TIER': set $TIER_ENV (see 'agy models')" >&2; exit 2; }
case "$FORMAT" in json|text) ;; *) echo "unknown format: $FORMAT" >&2; exit 2 ;; esac
MODE="${AGY_MODE:-plan}"
"$AGY" login --status >/dev/null 2>&1 || { echo "agy is not signed in" >&2; exit 1; }
mkdir -p "$WORK/out" "$WORK/logs" "$WORK/inbox"
OUT_MD="$WORK/out/$OUT_NAME.md"
OUT_JSON="$WORK/out/$OUT_NAME.json"
OUT_CID="$WORK/out/$OUT_NAME.conversation_id"
LOG="$WORK/logs/$OUT_NAME.log"

# --- File-pointer handoff: stage + manifest (path/sha256/size), no inlining ---
PROMPT_TEXT="$(cat "$PROMPT_FILE")"
if [ "${#FILES[@]}" -gt 0 ]; then
  STAGE="$WORK/inbox/$OUT_NAME"
  mkdir -p "$STAGE"
  MANIFEST="$STAGE/MANIFEST.md"
  {
    echo "# Files handed off for this run"
    echo "generated: $(date -Is)"
    echo ""
  } > "$MANIFEST"
  for f in "${FILES[@]}"; do
    [ -f "$f" ] || { echo "refusing: attachment does not exist: $f" >&2; exit 3; }
    base="$(basename "$f")"
    cp "$f" "$STAGE/$base"
    sha="$(sha256sum "$f" | awk '{print $1}')"
    size="$(stat -c%s "$f")"
    echo "- inbox/$OUT_NAME/$base | sha256=$sha | bytes=$size" >> "$MANIFEST"
  done
  PROMPT_TEXT="$PROMPT_TEXT

[File handoff] The files below are staged in the working directory. Read them yourself with the read_file tool only — do not use any command/shell tool, and do not ask for the full text to be pasted. Cite file names and line numbers when you refer to them:
$(cat "$MANIFEST")"
fi

# --- Assemble agy arguments ---
ARGS=(--model "$MODEL" --mode "$MODE" --add-dir "$WORK")
[ -n "$CONVERSATION" ] && ARGS+=(--conversation "$CONVERSATION")
[ "$CONTINUE" = "1" ] && [ -z "$CONVERSATION" ] && ARGS+=(--continue)
[ -n "$SCHEMA" ] && ARGS+=(--json-schema "$SCHEMA")
[ "$FORMAT" = "json" ] && ARGS+=(--output-format json)

{
  echo "time=$(date -Is) model=$MODEL mode=$MODE format=$FORMAT prompt=$PROMPT_FILE conversation=${CONVERSATION:-new} files=${#FILES[@]} schema=${SCHEMA:-none}"
} >> "$LOG"

cd "$WORK"
if [ "$FORMAT" = "json" ]; then
  timeout 900 "$AGY" "${ARGS[@]}" -p "$PROMPT_TEXT" > "$OUT_JSON" 2>"$LOG.err" || { echo "agy run failed, see $LOG.err" >&2; exit 1; }
  # Extract body + conversation_id from the JSON envelope.
  # An empty response or any denied_actions entry means the run is NOT a
  # successful check, even when the envelope says status=SUCCESS.
  if python3 - "$OUT_JSON" "$OUT_MD" "$OUT_CID" "$LOG" <<'PY'
import json, sys
raw = open(sys.argv[1], encoding="utf-8").read()
try:
    d = json.loads(raw)
except Exception:
    open(sys.argv[2], "w", encoding="utf-8").write(raw)
    open(sys.argv[4], "a", encoding="utf-8").write("parse=FAILED raw saved to .md\n")
    sys.exit(0)
resp = d.get("response", "")
open(sys.argv[2], "w", encoding="utf-8").write(resp)
denied = d.get("denied_actions") or []
if denied or not resp.strip():
    print(f"WARNING: empty response / denied tool actions denied_actions={denied} — "
          "the model most likely called a command tool that headless mode "
          "auto-denied; this run does NOT count as a successful check, see .json/.log.err",
          file=sys.stderr)
    with open(sys.argv[4], "a", encoding="utf-8") as log:
        log.write(f"EMPTY_OR_DENIED denied_actions={denied} response_len={len(resp)}\n")
cid = d.get("conversation_id", "")
if cid:
    open(sys.argv[3], "w", encoding="utf-8").write(cid + "\n")
u = d.get("usage", {})
with open(sys.argv[4], "a", encoding="utf-8") as log:
    log.write(f"status={d.get('status')} conversation_id={cid} turns={d.get('num_turns')} "
              f"duration_s={d.get('duration_seconds')} input_tokens={u.get('input_tokens')} "
              f"output_tokens={u.get('output_tokens')} thinking_tokens={u.get('thinking_tokens')} "
              f"cache_read_tokens={u.get('cache_read_tokens')}\n")
PY
  then :; else echo "WARNING: result parsing failed, raw output is in $OUT_JSON" >&2; fi
  echo "usage_after:" >> "$LOG"; "$AGY" usage >> "$LOG" 2>/dev/null || true
  echo "$OUT_MD"
  [ -f "$OUT_CID" ] && echo "conversation_id=$(cat "$OUT_CID")"
  echo "json=$OUT_JSON"
else
  timeout 900 "$AGY" "${ARGS[@]}" -p "$PROMPT_TEXT" > "$OUT_MD" 2>"$LOG.err" || { echo "agy run failed, see $LOG.err" >&2; exit 1; }
  { echo "usage_after:"; "$AGY" usage 2>/dev/null || true; } >> "$LOG" 2>&1
  echo "$OUT_MD"
fi
