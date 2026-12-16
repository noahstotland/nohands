# As-built: Local model bake-off and a default per RAM tier (plan L1)

**Ticket:** NH-270
**Plan:** [2026-12-15-agent-parity-plan.md](../plans/2026-12-15-agent-parity-plan.md), item L1, decision D8

## The bar, fixed before any result was read

Committed in this file before the sweep ran. A candidate replaces `qwen2.5:7b-instruct` as the default for a RAM tier
only if it clears every line:

- **Router accuracy** (`scripts/router-eval.json`): at least 8 points above `qwen2.5:7b-instruct` in the same sweep.
- **Writer accuracy** (`scripts/compose-eval.json`): at least 8 points above `qwen2.5:7b-instruct` with the one fixed
  judge, and not below it with `--no-rubric` (the code checks only).
- **Latency, warm, on this Mac**: router p50 at most 1500 ms and p95 at most 3000 ms; writer p50 at most 4000 ms and
  p95 at most 8000 ms. The router call sits between the end of speech and the action, so it is held to what a voice
  user waits for a command; the writer streams into a draft card the user reads anyway.
- **Memory**: resident while loaded at most 12 GB for the 24 GB tier and at most 7 GB for the 16 GB tier (macOS, the
  user's apps and NoHands' own speech models need the rest; see Memory).
- **Licence**: lets anyone, including a business, download and use it from Ollama (Apache-2.0, MIT or similar).
- A thinking model is judged in the mode the app would send. When thinking can be turned off, that is off; when it
  cannot (gpt-oss), at its lowest level, with that latency.
