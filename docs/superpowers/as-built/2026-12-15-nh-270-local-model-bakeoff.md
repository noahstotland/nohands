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

## Result

**D8: `qwen3.5:9b` on Macs with 24 GB of RAM or more, `qwen3.5:9b-q4_K_M` from 12 GB to under 24 GB, and
`qwen2.5:3b-instruct` below 12 GB as before.** Both are Qwen3.5 9B (Apache-2.0): on a current Ollama for Mac the
`9b` tag is an NVFP4 build that Ollama runs on its MLX runner (fast, about 11 GB loaded), and `9b-q4_K_M` is a
llama.cpp build of the same weights (half the speed, 4.9 GB loaded). Every request NoHands sends to Ollama now carries
`"think": false`.

| Model | Disk GB | Loaded GB | Router pass | Router p50 / p95 ms | Writer pass, checks only | Writer p50 / p95 ms | Writer pass, judge `qwen3:14b` |
|---|---|---|---|---|---|---|---|
| `qwen2.5:7b-instruct` (default until now) | 4.7 | 4.8 | 123/168 (73%) | 632 / 1205 | 24/41 (58%) | 550 / 2314 | 20/41 (48%) |
| `qwen3:8b` | 5.2 | 5.2 | 133/168 (79%) | 686 / 1073 | 21/41 (51%) | 542 / 731 | 17/41 (41%) |
| `qwen3:14b` | 9.3 | 9.1 | 131/168 (77%) | 1032 / 1882 | 41/41 (100%) | 931 / 1265 | 40/41 (97%), judging itself |
| `qwen3.5:4b` (MLX) | 4.0 | 10.0 | 115/168 (68%), 116/168 (69%) | 327 / 585 | 39/41 (95%) | 317 / 419 | 38/41 (92%) |
| **`qwen3.5:9b`** (MLX) | 7.6 | 11.0 | 139/168 (82%), 142/168 (84%) | 379 / 831 | 39/41 (95%) | 605 / 1336 | 38/41 (92%) |
| **`qwen3.5:9b-q4_K_M`** (llama.cpp) | 6.6 | 4.8 | 138/168 (82%) | 933 / 1231 | 39/41 (95%) | 884 / 1022 | 38/41 (92%) |
| `gpt-oss:20b` (reasoning `low`) | 13.8 | 13.0 | 133/168 (79%), 135/168 (80%) | 829 / 1522 | 17/41 (41%), 9/41 (21%) | 909 / 1472 | 10/41 (24%) |

Two runs per model; a pass column shows both counts when they differ, latency is the better run. Latency excludes
the first 2 calls (the load). "Loaded GB" is the larger of `ollama ps` and the runner's physical footprint after
168 router calls (see Method). The first sweep, before the `qwen3.5:9b-q4_K_M` build was added, gave the same pass
counts within 3 cases for every model; its latencies differed from these by up to 40% either way (other work on the
Mac), without changing any verdict below.

Against the bar (baseline `qwen2.5:7b-instruct`: router 73%, writer 48% judged and 58% checks only):

| Model | Router +8 | Writer judged +8 | Writer checks not lower | Latency | Memory 24 GB (12) / 16 GB (7) | Licence | Verdict |
|---|---|---|---|---|---|---|---|
| `qwen3:8b` | +6: no | −7: no | no | yes | yes / yes | Apache-2.0 | out |
| `qwen3:14b` | +5: no | +49 | yes | yes | yes / no | Apache-2.0 | out on the router |
| `qwen3.5:4b` | −4: no | +44 | yes | yes | yes / no (MLX) | Apache-2.0 | out |
| `qwen3.5:9b` | +10 | +44 | yes | yes | yes / no (11 GB) | Apache-2.0 | **24 GB tier** |
| `qwen3.5:9b-q4_K_M` | +9 | +44 | yes | yes | yes / yes (4.8 GB) | Apache-2.0 | **16 GB tier** (and the 24 GB fallback) |
| `gpt-oss:20b` | +7: no | −24: no | no | yes | no (13 GB) / no | Apache-2.0 | out |

On the 24 GB tier both Qwen3.5 builds clear the bar; the MLX build is chosen because its router answers in 379 ms
at p50 against 933 ms. On the 16 GB tier only the llama.cpp build fits. It is slower than `qwen2.5:7b-instruct` at
the router p50 (933 against 632 ms) but well inside the bar.

### Today's command path does not lose

The router and writer are not wired in yet (L2, L3); until then the local model runs the classic intent loop. Its
fixtures, with `think` off, on this Mac:

| Model | `intent-eval.json` | `intent-eval-disfluent.json` | p50 / p95 ms |
|---|---|---|---|
| `qwen2.5:7b-instruct` | 36/49 | 9/14 | 802 / 1936 |
| `qwen3.5:9b-q4_K_M` | 35/49 | 11/14 | 1700 / 2285 |
| `qwen3.5:9b` | 38/49 | 11/14 | 788 / 11025 (see below) |

46 and 49 of 63 against 45: no loss. The classic prompt is about 2,200 tokens, so the llama.cpp build pays its
slower prefill there (1.7 s p50). The `qwen3.5:9b` run shared the Mac with another agent's `qwen2.5:7b-instruct`
runs: 7.9 + 4.9 GB loaded at once, and its calls fell into blocks of about 10 s each, which looks like Ollama
reloading the MLX runner. NoHands keeps one model loaded, so this is not the app's case, but it was not rerun alone.

## Thinking (for L2)

- **Qwen3 and Qwen3.5 think by default** (`/api/show` gives `thinking: {values: [false, true], default: true}`),
  and Ollama returns the reasoning in `message.thinking`, before the `format`-constrained `content`. NoHands sent no
  `think` field, so a Qwen3.5 default would have reasoned on every command.
- **Cost, router fixtures, no `think` field:** `qwen3.5:9b` 126/168 (75%, against 84% with thinking off), p50 5460 ms,
  p95 31241 ms, 10 calls past the 30 s `localLlmDeadlineMs`; `qwen3:8b` 133/168 (79%, the same), p50 4891 ms,
  p95 19564 ms, 4 timeouts. On the writer fixtures `qwen3.5:9b` with thinking timed out on the first 4 of 4 cases
  (30 s each; the run was stopped there). Thinking buys nothing here and costs 5 to 15 times the time.
- **It can break the JSON:** a probe with a two-field schema got `{"skill": "messages.send", "recipient": "mom”, " }`
  from `qwen3:8b` with thinking on (not valid JSON), and the same answer cleanly with `think: false`.
- **How to turn it off:** `"think": false` in the `/api/chat` body. A model without thinking (`qwen2.5`) accepts
  `false` and ignores it, but answers HTTP 400 "does not support thinking" to `true`. NoHands now sends `false` on
  every request (`OllamaThink.off`, in `ModelPrompt.ollamaBody`, `OllamaRequestBuilder` including the warm-up,
  `RewriteRequestBuilder`, `PackWording`, `PlanQuestion`).
- **gpt-oss cannot stop reasoning:** its levels are `low`, `medium` (the default) and `high`; Ollama runs `false` as
  `low`. Even at `low` its `format` output often breaks: 24 to 31 of 41 writer answers were not JSON, and 14 of
  168 router answers were errors, some missing a required field. Its Harmony output format does not hold the schema
  the way the Qwen models do. Not a candidate for a JSON-format router.

## Memory

- **Measured on this Mac** (M5 Pro, 24 GB): the table's Loaded GB. The two runners count differently. llama.cpp
  (`llama-server`) maps the weights from the file, so its footprint is under 1 GB and `ollama ps` is the honest
  figure. The MLX runner keeps the weights in GPU buffers its footprint counts, and grows past what `ollama ps` shows
  at load: `qwen3.5:9b` showed 7.6 GB at load and 11.0 GB after 168 router calls; `qwen3.5:4b`, a 4 GB download,
  reached 10 GB. MLX keeps a buffer cache; that is the price of its speed.
- **24 GB tier:** `qwen3.5:9b` at 11 GB leaves 13 GB for macOS, the user's apps and NoHands. Inside the bar.
- **16 GB tier, derived, not measured:** there is no 16 GB Mac here. I assume macOS with a browser, Mail and Messages
  holds 8 to 9 GB; NoHands' own models are about 0.8 GB on disk (Parakeet TDT 0.6B v2 443 MB, the EOU model
  214 MB, CTC 110M 98 MB when acoustic scoring is on, CAM++ 28 MB, Silero VAD 1 MB), so call NoHands 1 to 1.5 GB
  resident. That leaves about 5.5 to 7 GB for the model. `qwen3.5:9b-q4_K_M` at 4.8 GB fits, as `qwen2.5:7b-instruct`
  (4.8 GB) did; the MLX build (11 GB), `qwen3:14b` (9.1 GB) and `gpt-oss:20b` (13 GB) do not. macOS lets the GPU wire
  about two thirds of RAM by default (about 10.7 GB on 16 GB), another reason the MLX build is out there.

## Licences

Checked at the primary source on 2026-12-15. All allow anyone, commercial users included, to download and use the
model; NoHands redistributes none of them (Ollama downloads them on the user's request).

| Model | Licence | Source |
|---|---|---|
| Qwen3.5 9B and 4B | Apache-2.0 ("Copyright 2026 Alibaba Cloud") | <https://huggingface.co/Qwen/Qwen3.5-9B/blob/main/LICENSE>, <https://huggingface.co/Qwen/Qwen3.5-4B> |
| Qwen3 8B and 14B | Apache-2.0 ("Copyright 2024 Alibaba Cloud") | <https://huggingface.co/Qwen/Qwen3-8B/blob/main/LICENSE>, <https://huggingface.co/Qwen/Qwen3-14B/blob/main/LICENSE> |
| gpt-oss-20b | Apache-2.0, with a usage policy that asks users to comply with applicable law | <https://huggingface.co/openai/gpt-oss-20b>, its `USAGE_POLICY` |
| Qwen2.5 7B Instruct | Apache-2.0 | already in `THIRD_PARTY_LICENSES.md` |

`THIRD_PARTY_LICENSES.md` has rows for both new defaults.

## Candidates

The plan named Qwen3 8B and 14B and gpt-oss-20b; all three exist in the Ollama library under `qwen3:8b`, `qwen3:14b`
and `gpt-oss:20b`. The library on 2026-12-15 also had Qwen3.5 (February 2026; 0.8B to 122B), which the MiMo V2.6 9B
card describes as its base, so `qwen3.5:9b` and `qwen3.5:4b` were added. `qwen3.5:9b-q4_K_M` is the same model as
`qwen3.5:9b`, added to answer the memory question, not a seventh model. Looked at and left out: `qwen4` (35B-A3B,
37 GB), `qwen3.8` (27B, 18 GB), `mimo-v2.6` and `ornith-1.5:9b` (fine-tunes for coding agents; no licence on the
Ollama page for Ornith), `nemotron-3.5-lightning` (30B MoE).

## Method

- Ollama 0.40.22 on an M5 Pro with 24 GB, macOS 26. `temperature` 0, `num_ctx` 8192, `keep_alive` 30m, as the app.
- `scripts/model-bakeoff.sh` (new) runs, per model and per run: `nohands-cli eval scripts/router-eval.json --backend
  local --model <tag> --think off`, reads the memory, then `eval scripts/compose-eval.json ... --no-rubric`. After the
  runs, one judged pass: `eval scripts/compose-eval.json ... --judge-model qwen3:14b --judge-think off`. It prints
  the table above. Rerun: `scripts/model-bakeoff.sh [--runs N] [--judge MODEL] [--out DIR] [model ...]`; models must
  be pulled first.
- **The judge.** M4 judged each model's writing with the model itself, which made writer scores incomparable.
  `eval --judge-model` (new) has one fixed Ollama model judge every candidate. `qwen3:14b` with thinking off was
  picked because it fits in memory beside every candidate but gpt-oss, and a thinking judge risked broken JSON. It is
  lenient: it failed only 1 to 4 of the answers that passed the code checks, so the code-checks column carries as
  much weight. It also judges its own writing in the `qwen3:14b` row. The judged run's latency is not used, because
  the judge swaps in and out.
- **Memory** is read after each router run: `ollama ps`, and `footprint -p` on the runner process (`llama-server
  --model <blob>` or `ollama runner --model <tag>`).
- **Latency is an upper bound.** Other agents compiled Swift and ran their own Ollama calls on this Mac during both
  sweeps. Each model ran twice per sweep, two sweeps; the table gives the better run of the second sweep.
- `nohands-cli eval --think default` leaves the `think` field out (the thinking runs above).

## The bar for L2 and L8

Set from these numbers, on the defaults above, measured on this Mac with `nohands-cli eval`, better of two runs:

- **L2 router** (`scripts/router-eval.json`, 168 cases): at least **151/168 (90%)** on both `qwen3.5:9b` and
  `qwen3.5:9b-q4_K_M`, and every case tagged `destructive`, `pays` and `ignore` passing (both builds pass all 18
  today). Today's 82 to 84% fails 26 to 30 cases, and 14 to 16 of them are a field the chosen skill lacks, which a
  per-skill schema removes; 90% is today's score plus most of those. Latency: p50 at most **800 ms** and p95 at most
  **1500 ms** on `qwen3.5:9b`; p50 at most **1500 ms** and p95 at most **2500 ms** on `qwen3.5:9b-q4_K_M` (today
  379/831 and 933/1231, so a longer prompt has room, but not much on the slower build).
- **L3 writer**, for reference: no lower than today, 39/41 on the code checks and 38/41 with the `qwen3:14b` judge.
- **L8 short tasks** (its new fixtures): at least **85%** of cases right, **every** "no fitting candidate" case ending
  `not_supported`, and per model call p50 at most **1500 ms** and p95 at most **3000 ms** on `qwen3.5:9b-q4_K_M`, the
  slower tier (a three-step task then stays under about 10 s with the checks between steps).

## Existing installs

`LocalModelChoice.resolve(configured:recommended:installed:)` (new, `NoHandsCore`) decides which model to use. A
`localModel` in config.json always wins. With none set: the recommended default if Ollama has it; otherwise, if an
earlier default (`qwen2.5:7b-instruct`) is installed, that one, with the recommended model offered; otherwise the
recommended model, downloaded as before. The app checks Ollama's tags each time it refreshes the local model status
(`OllamaClient.installedModels()`), uses the stand-in for this session without writing config.json, and shows one
menu line under the local model line: `Download the better local model (≈ 7.6 GB)` (6.6 GB on a 16 GB Mac). Clicking
it downloads the model with the usual progress line; on the next status check NoHands switches to it, from the next
command. Nothing is downloaded without the click, and nothing is deleted.

## Not proven

- **The 16 GB row is derived, not measured** (see Memory). So is latency on any Mac but this M5 Pro: a base M1 to M4
  with 16 GB has less memory bandwidth, and both 9B builds and `qwen2.5:7b-instruct` will be slower there by about the
  same factor.
- `qwen3.5:9b` resolves to the MLX build on Ollama 0.40.22 for Mac. What an older Ollama pulls for that tag, and
  whether it runs Qwen3.5 at all, was not checked; an Ollama too old for the model fails the download or the load
  (manual check on an older Ollama).
- The menu offer and the switch were built and unit tested in `NoHandsCore` (`LocalModelChoice`) but not seen in the
  running app (this session has no Accessibility or Microphone grant). Manual check: on a Mac with only
  `qwen2.5:7b-instruct`, the menu shows "Local model: ready (qwen2.5:7b-instruct)" and the offer line; clicking the
  offer downloads the new model and the ready line then names it.
- The `qwen3.5:9b` intent fixture latency was measured beside another agent's model and not rerun alone.
