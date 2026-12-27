# Prompt discipline for headless checkers

A checker run is only worth its quota if the response actually comes back and actually engaged with the material. These rules come from the failure analysis in [EMPTY-RESPONSES.md](EMPTY-RESPONSES.md).

## Rule 1 — Say which tools are allowed, and which are not

Every prompt that involves files includes a line like:

> Use only the `read_file` tool to read the attached files. Do not use any command/shell tool. If you cannot read a file with `read_file`, say so in your answer instead of trying another tool.

This is not politeness; in headless mode a single denied tool call ends the run with an empty response.

## Rule 2 — Prefer inlining when the material fits

If the material fits comfortably in the prompt, inline it and attach nothing. Zero file access means zero denied-tool risk, and the run's evidence is self-contained. Use file-pointer handoff (the wrapper's `--file`) when the material is too large, is many files, or needs line-accurate citation.

## Rule 3 — Canary before batch

Before a batch or an expensive high-tier run:

1. Run the canary (`examples/canary.txt`) at the lowest tier.
2. Verify the response is **non-empty** and, for the file-reading variant, quotes the sentinel line from the test file — proof it read, not guessed.
3. Only then launch the real run.

A started process is not evidence. A non-empty, on-topic response is.

## Rule 4 — Ask for findings, not vibes

A useful checker prompt names:

- **Scope**: exactly which claims/sections to check (arithmetic, internal consistency, evidence-to-conclusion fit, missing cases)
- **Output shape**: findings as a numbered list, each with the location, the problem, and a suggested fix; a one-line overall verdict at the end
- **Ground rules**: do not rewrite the document; do not invent facts not in the material; flag uncertainty instead of smoothing it over

Optionally enforce the shape mechanically with `--schema`.

## Rule 5 — Verify before you relay

The checker's output is input, not verdict. Whoever orchestrates the work re-checks each finding against the source before acting on it, and reports disagreements rather than silently filtering them. A checker that is relayed uncritically is just a second way to be wrong with confidence.

## Rule 6 — Budget honestly

- Record model, tier, and quota before/after each run (the wrapper logs usage automatically).
- An empty run still costs quota. If a run comes back `EMPTY_OR_DENIED`, fix the prompt/allowlist cause before retrying — retrying the identical run buys the identical empty envelope.
