# Empty responses in headless `agy`: a postmortem

## Symptom

Non-interactive runs (`agy -p "..."`) intermittently finished with:

- `status: SUCCESS` in the JSON envelope
- an **empty** `response` field
- quota consumed anyway (thinking tokens were spent)
- no error anywhere obvious

The pattern looked random: the same kind of task would succeed, then return nothing twice in a row, then succeed again. Stronger models seemed *less* reliable than weaker ones, which made an "upstream is flaky" theory tempting.

That theory was wrong.

## Root cause

In headless mode, tool calls outside the configured allowlist are **auto-denied** — there is no human present to approve them, and the run does not recover. The models were calling the **command/shell tool** (to `cat` a file, inspect an image, run a script), the call was denied, and the run simply ended: `SUCCESS`, empty body.

The evidence was sitting in the output all along. Every affected run's JSON envelope contains:

```json
"denied_actions": [{"action": "command", "display_name": "Bash"}]
```

and the run's stderr log carries the CLI's own explanation of the denial.

## The numbers

Audit of all historical run envelopes on the machine at the time of the investigation:

| | runs |
|---|---|
| Total envelopes inspected | 144 |
| With `denied_actions` present | 36 |
| Share | **25%** |

Distribution was not uniform: the high-tier models that a careful operator picks for important reviews were hit *most*, because they are the most likely to reach for a shell to explore files before answering. The low-tier model that "just answers" or uses the file-reading tool looked more reliable — it was simply less likely to trigger the trap.

## Reproduction

The mechanism was confirmed by inducing it: a prompt steered so the model would use the shell tool produced the same signature — `SUCCESS`, empty response, `denied_actions` naming the command tool. Removing the inducement (same model, same tier) produced normal answers:

- pure-answer canary: non-empty response in ~9 s
- file-reading canary (via the allowed read tool): non-empty response in ~10 s

The channel was never broken. The failure mode was in how the runs were being asked to work.

## Fixes that held

1. **Detect, don't trust.** Parse every envelope. If `response` is empty **or** `denied_actions` is non-empty, mark the run failed (`EMPTY_OR_DENIED`) regardless of `status`. Never let a wrapper, a dashboard, or a human summary report "started" or "SUCCESS" as "checked".
2. **Close the door in the prompt.** Every checker prompt now states explicitly: use only the file-reading tool; command/shell tools are forbidden. The wrapper's file-handoff block repeats the instruction next to the file manifest.
3. **Or remove the need.** For smaller materials, inline the full text into the prompt (zero file access). This is the most robust variant — there is nothing to reach for a shell *for*.
4. **Keep the allowlist minimal and read-only.** `read_file(*)` plus `pwd`/`ls`. Widening the allowlist to "just allow commands" would trade a loud failure for a silent risk: an unattended shell in a checking session.
5. **Canary before batches.** One cheap run, verified non-empty and actually reading, before spending high-tier quota on a batch. A run of empty responses at high tier burns roughly a tenth of a weekly entry-tier quota per long review — detection is much cheaper than the waste.

## The general lesson

For any headless agent CLI: **the exit status is not the result.** Envelope-level evidence (denied actions, empty bodies, turn counts, token usage) is part of the result, and a pipeline that does not inspect it will eventually report a review that never happened.
