# As-built: Experimental local vision agent, a time-boxed go or no-go (plan L5)

**Ticket:** NH-348
**Plan:** [2026-12-15-agent-parity-plan.md](../plans/2026-12-15-agent-parity-plan.md), item L5 (wave 4, time-boxed)

**Verdict: no-go for an open loop on the local model, for now.** The local vision model grounds well on synthetic
screens, but it clicks targets that are not there, and a new screenshot costs seconds on this Mac. No transport was
built and no config key was added. The local agent ships off and stays off unless Noah sets a bar and it is met.

## The bar, stated in the ticket before any run

An open loop compounds errors (at 90% a step, a 5-step task finishes 59% of the time; at 80%, 33%), and a wrong click on
a real desktop can do damage, so refusals matter more than hits. A candidate is worth wiring, even experimentally,
only with:

- grounding at least 90% on the synthetic set,
- every not-on-screen case refused (no click),
- a call under about 3 s (warm model, better of two runs).

## Candidates (checked 2026-12-16 from the model cards and `ollama show`)

| Model | Runs here as | Licence | Memory | What it expects |
|---|---|---|---|---|
| `qwen3.5:9b` (the default local model since L1) | Ollama, MLX runner, already installed | Apache-2.0 | 11 GB loaded (L1); no second model | `ollama show` lists `vision` and `tools`; the card (Qwen/Qwen3.5-9B) reports ScreenSpot Pro 65.2, OSWorld-Verified 41.8, AndroidWorld 57.8. The `9b-q4_K_M` build has vision too (456M clip projector) |
| `qwen3-vl:8b` | Ollama tag, llama.cpp runner (pulled for this test, 6.1 GB) | Apache-2.0 (HF card) | 5.7 GB loaded beside the router's 11 GB: fits on 24 GB only with little left for apps | `vision`, `tools`, `thinking`; the card says it "operates PC/mobile GUIs". Its Ollama renderer is the thinking one (`qwen3-vl-thinking`) |
| GUI-Owl 7B (`mlx-community/GUI-Owl-7B-6bit`) | No Ollama tag. Only a Python `mlx-vlm` or `vllm-mlx` server | MIT | 7.04 GB on disk, about 9.1 GB peak (card) | Qwen2.5-VL-7B base; the card documents no action grammar and no coordinate convention ("refer to our cookbook") |

**Not measured: GUI-Owl 7B.** It needs a Python server the app may not depend on, about 9 GB beside the router's 11 GB
(the two do not fit with other models loaded on this 24 GB Mac), and its base (Qwen2.5-VL) is a generation older than
`qwen3.5:9b`, whose card already reports strong GUI-agent scores. Inside a two-hour box the default model was the better
bet. Reinstate it if `qwen3.5:9b` is ever judged close.

**Coordinates.** Qwen-family vision models answer points relative to the image, 0 to 1000 on each axis. The probe maps
them with `VisionCoordinates.relative1000` (`x * width / 1000`); asking `qwen3.5:9b` for pixels was not run in full
(the relative answers already land at 94 to 97%). An integration would map that image point to the screen through
V2's `ScreenshotGeometry.screenPoint(fromImage:shot:)` and the point-click rule, as a Claude point does.

## The probe

`nohands-cli vision-probe` (`Sources/nohands-cli/VisionProbeCommand.swift`, pure half in
`Sources/NoHandsCore/VisionProbe.swift`). It renders nine Mac screens offscreen with AppKit's own controls (no grant):
an export dialog over a document, a menu bar, the File menu open, a contact form empty and filled, a Finder-like window
with an icon-only toolbar, a replace-file sheet, and a mail window with and without a selected message. Each control's
rectangle is recorded (menu titles and items get their whole slot, as a real menu does). 46 steps in 42 cases: 37 with
the target on screen (buttons, checkboxes, a pop-up, fields, small icons, menu titles, menu items, list rows), 9 where
it is not (the right answer is `not_on_screen`), and 4 two-step sequences (open File then Rename; click Name then, with
the name typed, Save; Export then Replace on the sheet; open Sam's message then Reply), each later step with the steps
taken given as history. One model call a step, `think: false`, temperature 0, the screenshot as a base64 PNG at
1288x804 (about 1,050 prompt tokens), answer constrained by a JSON schema. A click counts when its point is inside the
target's rectangle. `--name-first` makes the model write the target's visible text before the action.

Synthetic screens are cleaner than real apps (no clutter, no overlapping windows, standard controls, short goals), so
every number below is an upper bound on real performance.

## Results (2026-12-16, this Mac: Apple M5 Pro, 24 GB)

The Mac was shared with several other agents' builds and model calls throughout (load average 30 to 57), so latency
here is an upper bound; accuracy is not affected by load.

| Run | Grounding (37) | Not on screen refused (9) | Clicked a missing target | Sequences all right (5) | p50 | p95 |
|---|---|---|---|---|---|---|
| `qwen3.5:9b`, run 1 | 35 (94%) | 5 | 4 | 3 | 4.4 s | 14.9 s |
| `qwen3.5:9b`, run 2 | 35 (94%) | 5 | 4 | 3 | 6.4 s | 12.2 s |
| `qwen3.5:9b --name-first` | 36 (97%) | 7 | 1 (and 1 click with no point) | 5 | 5.4 s | 14.7 s |
| `qwen3-vl:8b` | 32 (86%) | 6 | 0 (3 answers never came: 120 s timeouts) | 3 | 14.2 s | 121 s |

(The fifth "sequence" is a one-step case tagged multi: "empty the trash" on a screen with only the menu bar.)

What went wrong, by case:

- `qwen3.5:9b` clicked a missing target 4 times without `--name-first`: "Open the Bookmarks menu" (clicked another menu
  title), "Click the printer icon" (clicked a file row), "Open the Outbox mailbox" (clicked the menu bar), "Empty the
  trash" (clicked a menu title). With `--name-first` it refused 7 of 9, still clicked a file row for "the printer icon",
  and answered a click with no point for the Outbox. Its one steady grounding miss: the small help icon at the bottom
  left of the dialog, answered at the top of the screen (y 15) every run.
- `qwen3-vl:8b` misses icons and menu titles more often, and three not-on-screen cases ran to the 120 s timeout (the
  thinking renderer appears to generate without end); its warm calls take 6 to 20 s on the llama.cpp runner here.

Latency, one call taken apart (`/api/chat` timings, same load): a new 1288x804 image costs 1,052 prompt tokens; prefill
took 7.3 s and 12.8 s on two uncached calls, against 0.07 to 0.16 s when the same image was cached; generating the 18
answer tokens took 0.8 to 2.0 s. An open loop sends a new picture every step, so it pays the uncached prefill every
time. The quickest uncached calls in the probe were 0.4 to 1.5 s, so on a quiet Mac a step may fit under 3 s; under
the load this Mac had, it did not. **Quiet-machine latency: unmeasured.**

## Verdict against the bar

| Line | `qwen3.5:9b` (best: `--name-first`) | `qwen3-vl:8b` |
|---|---|---|
| Grounding at least 90% | met (97%) | not met (86%) |
| Every not-on-screen case refused | **not met** (7 of 9; a click on a file row for an icon that was not there) | not met (6 of 9; 3 timeouts) |
| Under about 3 s a call | not met under load (p50 5.4 s); quiet: unmeasured | not met |

No candidate meets the bar. Grounding is good; refusal is not, and refusal is the line that decides whether a loop can
be let loose on a real desktop. A model that clicks something else when the target is missing will, over a few steps on
real apps (harder than these screens), click the wrong thing.

## What was built

- `nohands-cli vision-probe [--model ID]... [--coords relative|pixels] [--name-first] [--only TAG|ID] [--save DIR] [--verbose]`.
- `NoHandsCore`: `VisionCoordinates` (`relative1000`, `pixels`; `imagePoint(x:y:imageSize:)`), `VisionAnswer.decode(_:coordinates:imageSize:)`
  (`.click(CGPoint)`, `.notOnScreen`, `.done`, `.invalid`), `VisionVerdict.judge(_:target:)` (`hit`, `miss`,
  `falseRefusal`, `refused`, `clickedAbsent`, `invalid`), `VisionProbePrompt.system/user/schema/ollamaBody`. One table
  test, `visionProbeMapsTheAnswerAndJudgesItAgainstTheTarget`.
- Not built: a loopback `ConversationTransport`, a `localAgent` config key, a `ModelRoute` use, or any change to
  `LiveViewPolicy.runs`. The local path still takes no picture of the screen.

## What would change the answer

- **A model that refuses.** Rerun `nohands-cli vision-probe --model <tag> --name-first` on any new local vision model
  (a newer Qwen, GUI-Owl through a loopback server). Every not-on-screen case refused is the line to watch first.
- **A check in code instead of trust.** With `--name-first` the model names what it will click. A loop could refuse a
  click whose named target is not among the screen's Accessibility element titles near the point, which would turn most
  wrong clicks into refusals. Icons with no title stay unchecked.
- **A narrower use: grounding only.** The strong result is grounding (97% on named controls). The vision model could be
  asked only where a target is, when L8's short-task chooser cannot find it among the menus and elements, with the
  chooser's own checks around it. That is one call per stuck step, not an open loop.
- **A quiet or bigger Mac.** On 32 GB a second vision model fits beside the router; on a quiet machine the uncached
  prefill may fall under 3 s. Measure before judging.

## Commands

```
swift build --product nohands-cli
.build/debug/nohands-cli vision-probe --model qwen3.5:9b
.build/debug/nohands-cli vision-probe --model qwen3.5:9b --name-first --verbose
.build/debug/nohands-cli vision-probe --model qwen3-vl:8b
.build/debug/nohands-cli vision-probe --save /tmp/screens --only none   # just write the screens
```

Warm the model first (the probe does one warm-up call, untimed), and run it when no other model is loaded, or
latency reads high. No live `task-bench` run exists for a local agent because no transport shipped.
