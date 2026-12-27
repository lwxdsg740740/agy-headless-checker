# agy-headless-checker

A hardened wrapper and field guide for running the **Antigravity CLI (`agy`) in headless mode as an independent checker** — a second model, from a separate session, that reviews work it did not write.

Built from real use: dozens of delegated review runs, including a debugging arc where roughly **1 in 4 runs silently returned nothing** — and the cause was not what it looked like.

## The headline finding

Headless `agy` runs kept ending with `status=SUCCESS` and an **empty response**, while still consuming quota. It looked like an intermittent upstream fault. It was not.

The model itself was calling a **command/shell tool that was not in the headless allowlist**. Headless mode auto-denies it, the run ends immediately, and the envelope still says `SUCCESS`. The evidence is in every failed run's JSON:

```json
"denied_actions": [{"action": "command", "display_name": "Bash"}]
```

In an audit of **144 historical run envelopes, 36 (25%) carried `denied_actions`** — and the stronger, more "proactive" models were hit most, because they are the ones that reach for a shell to `cat` files, view images, or run scripts. The failure was then reproduced on demand: prompt a run in a way that induces a shell call, and it reliably comes back empty.

Full write-up: [docs/EMPTY-RESPONSES.md](docs/EMPTY-RESPONSES.md)

## What the wrapper does

`agy-check.sh` wraps `agy -p` and adds the pieces that made headless checking reliable:

- **JSON envelope capture** — raw `.json`, extracted `.md` body, and `.conversation_id` per run, plus a log line with status, turns, duration, and token usage
- **Empty-response detection** — a run with an empty body or any `denied_actions` is flagged `EMPTY_OR_DENIED` on stderr and in the log; it never silently counts as a completed check
- **File-pointer handoff** — attachments are staged into `inbox/<run>/` with a sha256 MANIFEST instead of being inlined into the prompt; the checker reads them itself, so runs stay auditable and prompts stay small
- **Conversation resume** — `--conversation <id>` / `--continue` for follow-up rounds on the same review
- **Structured output** — `--schema <file>` passes a JSON Schema through to `agy`
- **Read-only by default** — plan mode, no `--dangerously-skip-permissions`, ever

## The other half: the allowlist and the prompts

The wrapper alone does not fix empty responses. Two disciplines do:

1. **A minimal read-only allowlist** (see `settings.example.json`): `read_file(*)`, plus `pwd` and `ls` only. No write, no general `command(*)`.
2. **Prompts that close the shell door**: every checker prompt states that only the file-reading tool may be used and command/shell tools are forbidden — or the material is inlined into the prompt so no file access is needed at all. Templates: [docs/CHECKER-PROMPTS.md](docs/CHECKER-PROMPTS.md), `examples/`.

And before any batch: run a **canary** — one cheap low-tier run that must return a non-empty response and demonstrably read a file. A process that started is not a result; a non-empty, on-topic response is.

## Quick start

```bash
# 1. Sign in and see which models your account offers
agy login --status
agy models

# 2. Map tiers to model ids (tiers are your own names)
export AGY_BIN="$(command -v agy)"
export AGY_MODEL_LOW='<model-id>'
export AGY_MODEL_HIGH='<model-id>'

# 3. Canary first (must come back non-empty)
./agy-check.sh low examples/canary.txt canary-001

# 4. A real check, with files handed off by pointer
./agy-check.sh high examples/checker-prompt.txt review-001 --file path/to/draft.md
```

## Repository layout

- `agy-check.sh` — the wrapper
- `settings.example.json` — minimal headless allowlist example
- `docs/EMPTY-RESPONSES.md` — the empty-response postmortem: evidence, reproduction, fixes
- `docs/CHECKER-PROMPTS.md` — prompt discipline for headless checkers
- `examples/canary.txt` — canary prompt (pure-answer and file-reading variants)
- `examples/checker-prompt.txt` — a fill-in checker prompt skeleton

## Honest limits

- Developed and measured against one account's `agy` setup over about a week in December 2026 (144 run envelopes). Model behaviour, tool names, and quota mechanics are the vendor's and will drift; the detection pattern (inspect the envelope, never trust `SUCCESS` alone) is the durable part.
- Tier names and model ids are deliberately **not** baked into the script — they differ per account and over time. You map them from `agy models`.
- This is a single-operator workflow. It does not solve multi-writer coordination; for that pattern see the companion workflow, *single-writer-multi-agent*.

## License

MIT — see `LICENSE`.
