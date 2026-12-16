# Launch and Freefall plan: ship what the site promises, then pass Freefall

**Date:** 2026-12-16
**Status:** Plan. Nothing here is built.
**Ticket:** #380
**Owner of decisions:** Noah Stotland
**Audience:** the developers and agents who will build it. Read `AGENTS.md` and `docs/agents/project.md` first; every rule there applies to every item here.

## 1. Goal

Two things, in this order:

1. **Launch.** The download does what <https://noahstotland.github.io/nohands/> and the README say, so the release can be announced.
2. **Pass Freefall** (<https://github.com/walidboulanouar/freefall>) where it is ahead today, without giving up what NoHands already does better.

The rule for every item: the smallest change that closes the gap. One item is one ticket, one branch and one PR. No item adds a GitHub Actions workflow.

## 2. Where the two apps stand

Read from Freefall's code at `9f629e4` (2026-12-16) and this repo at `b80e11b`.

| | Freefall | NoHands |
|---|---|---|
| Hands-free | Push to talk; always-on only in a cloud preview mode | Always listening, a spoken "stop", voice enrollment |
| Audio | To OpenAI by default | Never leaves the Mac |
| Local model | A 7B vision model that plans pixel clicks; no measured results | Router 172 of 175 and short tasks 91 of 91 on fixtures (NH-368 as-built) |
| Skills, dictation, numbers, grid | None | Built. Most skills are unit tested and have never run live |
| First ten minutes | A demo with no key, a dry run in onboarding, a one-line install | The Setup Assistant; listening is off until it closes |
| Acts without moving the pointer | The default mode | Only skills and covered elements |
| Model servers | About 12 providers | Claude, and Ollama's own API |
| Other agents can drive it (MCP) | Yes | No |
| Demo media | A GIF and screenshots | An illustration |
| Signing | Not notarized | Not notarized |

Freefall has no measured task success on a real model (its benchmarks run offline, and its tested-models list is empty). NoHands' weak point is different: the features the site leads with have not run on a real Mac with real grants. That is item F2, and it comes before everything else.

## 3. The items

Who: **N** is Noah (needs his voice, his accounts or his money). **A** is an agent.

### Phase 1: launch (before the announcement)

| ID | Item | Who | Size | Needs | Done when |
|---|---|---|---|---|---|
| F1 | Release 0.2.0 from `main` | A, after Noah's yes | small | nothing | `releases/latest/download/NoHands.dmg` is the new build |
| F2 | Run the site's promises live | N, 20 minutes | none | F1 | every line of the list in section 4 passes, or is fixed, or comes off the site |
| F3 | One-line installer | A | about 40 lines | F1 | `curl -fsSL https://noahstotland.github.io/nohands/install.sh \| sh` installs and opens the app with no Gatekeeper warning |
| F4 | A 20-second demo recording | N records, A places it | small | F2 | the site's hero and the README show the real app |

**F1. Release 0.2.0.** Set `CFBundleShortVersionString` to `0.2.0` and `CFBundleVersion` to `2` in `Resources/Info.plist`. Run `scripts/test.sh`, then `scripts/make-installer.sh`, then `gh.sh release create v0.2.0 build/NoHands-0.2.0.dmg build/NoHands.dmg` with notes written from the merged PRs' release notes. The image is ad-hoc signed until F6.

**F2. Run the site's promises live.** Section 4 is the list. It is the part of the NH-368 as-built checklist (sections 1, 3 and 6) that the site and README advertise, cut to 20 minutes. A line that fails becomes a bug ticket; if it cannot be fixed in a day, its tile comes off `docs/index.html` and its row off the README until it is.

**F3. One-line installer.** A new POSIX script, `docs/install.sh`, served by GitHub Pages: download `NoHands.dmg` and `NoHands.dmg.sha256` from the latest release, compare the SHA-256, mount the image, quit a running NoHands, `ditto` the app into `/Applications`, unmount, open it. `scripts/make-installer.sh` writes `build/NoHands.dmg.sha256` next to the image, and `docs/releasing.md` adds it to the upload line. A file fetched with `curl` carries no quarantine flag, so macOS does not block the first open: this removes the Open Anyway steps today, before any notarization. `docs/installing.md` and the site's Install section say plainly that this path skips Apple's check and relies on the SHA-256. Installing straight into Applications already skips the Setup Assistant's move page (`SetupFlow.steps(location:)`).

**F4. Demo recording.** Noah records the screen with the microphone on (QuickTime, File > New Screen Recording) while saying the reference request with a test contact: "reply to emily that friday works", the draft card, "shorter", "send it". An agent cuts it to about 20 seconds with `ffmpeg`, writes `docs/site/demo.mp4` and a poster frame, swaps the `<figure class="demo">` mock in `docs/index.html` for a muted, looping `<video>`, and adds a GIF to the top of the README. Only made-up names and Noah's own address may be on screen.

### Phase 2: the first ten minutes

| ID | Item | Who | Size | Needs | Done when |
|---|---|---|---|---|---|
| F5 | Try it inside the Setup Assistant | A | about 80 lines | nothing | on the Ready page, saying "show numbers", "hide" and "scroll down" ticks each one off |
| F6 | Sign and notarize | N enrolls, A releases | none (the script does it) | an Apple Developer ID, 99 USD a year | the downloaded image opens with no warning |
| F7 | Claude key in the Keychain | A | about 120 lines | F6 | no key in `config.json` after the first launch |
| #376 | A key added in the Setup Assistant saves `auto`, not `claude` | A | already filed | nothing | local first is the default with a key |

**F5. Try it in the Setup Assistant.** Today listening is held off while the assistant is open (`holdListeningForSetup`, and the `!setupOpen` guard in `startPipelineIfReady`, `Sources/NoHands/AppDelegate.swift`), so a new user hears nothing back until they finish. On the Ready page only, start the pipeline in a try-it state: the three listed phrases and `stop` act, and every other utterance is ignored. That keeps the reason for the hold (a spoken "press return" must not press the window's buttons, dictation must not type into it). Add one callback to `VoicePipeline`, `onCommandRun`, fired where a grammar command is recorded, and have `SetupModel` tick the matching row. The speech model already downloads when the assistant opens; the local model download does not block any of this. Files: `SetupAssistant.swift`, `AppDelegate.swift`, `VoicePipeline.swift`.

**F6. Sign and notarize.** `scripts/make-installer.sh` already signs, notarizes and staples when `DEVELOPER_ID` and `NOTARY_PROFILE` are set (`docs/releasing.md`). Noah joins the Apple Developer Program, installs the Developer ID Application certificate and runs `xcrun notarytool store-credentials nohands-notary` once. The next release is then built with both variables set. A stable signature also keeps a user's permission grants across updates, which the ad-hoc build loses every time.

**F7. Claude key in the Keychain.** Wait for F6: Keychain access is tied to the code signature, so an ad-hoc build would prompt on every update. A new `Sources/NoHandsMac/KeychainKey.swift` reads and writes one generic-password item. The key is looked up in this order: `ANTHROPIC_API_KEY`, the Keychain, `config.json`. Both save paths (the menu's Set Claude API key… and the Setup Assistant) write to the Keychain. At launch, a key found in the file is moved to the Keychain and removed from the file. `AppConfig` stays free of the Security framework. Update `docs/configuration.md`, `docs/privacy.md` and the invariant in `docs/agents/project.md`.

### Phase 3: capability

| ID | Item | Who | Size | Needs | Done when |
|---|---|---|---|---|---|
| F8 | Press without moving the pointer | A | about 15 lines and tests | nothing | `click save` and a short task press the control and the pointer stays where it was |
| F9 | Any OpenAI-compatible local server | A | 150 to 250 lines | nothing | the router fixtures pass against Ollama's `/v1` endpoint with `"localAPI": "openai"` |
| F10 | An MCP server in `nohands-cli` | A | about 300 lines | decision D2 | Claude Code lists the tools and runs `open safari` through them |
| F11 | "dry run …" | A | 50 to 80 lines | nothing | `dry run close tab` outlines nothing, closes nothing and shows `would: close tab` |

**F8. Press without moving the pointer.** `ClickCheck.choose` (`Sources/NoHandsCore/InputChecks.swift`) returns an accessibility press only when the element is covered. Check that same press condition first (a plain left click, its app in front, its title unchanged), behind a new config key `pressFirst`, on by default. In `ActionExecutor.run` (`Sources/NoHandsMac/ActionExecutor.swift`), when the press fails on an element that is not covered, fall back to the pointer click. Every guard already runs before a press (`pressRefusal`, and the task loop's `PointClickGuard`, `IrreversibleGuard` and `pressGuard`). It covers `click 12`, `click <name>`, local short tasks and the Claude classic loop. Right clicks, double clicks, grid cells and agent-desktop refs keep the pointer. The risk is an app that accepts the press and does nothing; Noah tries it in Safari, Chrome, Slack, Finder and System Settings, and if one of them ignores presses the default becomes off.

**F9. Any OpenAI-compatible local server.** One config key, `localAPI`, `ollama` (the default) or `openai`. With `openai`, `ModelPrompt` builds a `/v1/chat/completions` body with `response_format` `json_schema` and reads `choices[0].message.content`; the streaming writer reads server-sent events instead of NDJSON; the status check is `GET /v1/models`. This covers the router, chains, answers, short tasks, the writer and rewrites. The loopback and `http` check on the URL (`AppConfig.ollamaBaseURL`) applies in both modes, and answers still go through the decoders and guards. Not carried over, and said so in `docs/configuration.md`: the Setup Assistant's download (the model must already be loaded in the other server), `keep_alive`, the context-size options, the warm-up, the experimental classic loop and pack making. Ollama serves `/v1` itself, so this is testable on this Mac with no other server.

**F10. An MCP server.** A new subcommand, `nohands-cli mcp`, speaking MCP over stdio in the CLI's own process. Tools: `parse` (what a phrase would do), `run_phrase` (a grammar command; phrases that ask first stay refused, as in `nohands-cli run`), `observe` (the front app's elements), and `run_skill`, with one tool schema per skill generated from `SkillCatalog.all` through `SkillSchema`. Skills run through `SkillRunner` with no consent object, so anything that needs a yes or a draft card is refused: another agent's model can never confirm a send. Only skills of consequence class `none` are offered unless D2 says otherwise. The grants are the calling terminal's, which the docs must say. There is no channel into the running app today, and this item does not add one.

**F11. "dry run …".** A spoken or typed prefix. For a grammar command, show `would: <description>` on the row (`PipelineText.describe`), outline the target, and do not call the executor. For a request that goes to a model, resolve the first step only, show it the same way and stop: later steps depend on what the screen looks like after acting, so more would be a guess. A dry run never calls `execute`, a skill or the writer. The word is "dry run", not "preview", because `preview this` is Finder's Quick Look phrase. Add the row to `docs/voice-commands.md`. This is the item to drop first if time is short: the draft card and the ask-first phrases already cover the cases where a mistake costs something.

### Phase 4: Claude, second

These are already filed and wait on a Claude key (decision D3).

| Ticket | Item | Done when |
|---|---|---|
| #369 | Claude baseline on the task bench, both harnesses | the numbers are in an as-built |
| none yet | Make the agent harness the default | only if the flip rule in the NH-368 as-built, section 7, holds |
| #370 | Fast mode and latency on the agent harness | measured on the same bench |
| none yet | Teach mode on by default | follows the agent harness flip |

## 4. F2: the live list

Build 0.2.0, install it from the image, finish the Setup Assistant on the local model, and add a contact named Emily Benchley whose only address is your own. Each line is what to say, then what passes. Nothing here reaches anyone but you.

1. "open safari", "new tab", "volume 40": each acts.
2. "show numbers", then "click" and a number: the element is clicked. "grid" shows the grid.
3. "start dictating", a sentence, "stop dictating", "select the last sentence": typed, then selected.
4. "tell emily I'm running late": the draft card names Emily Benchley, shows the text and counts down. "stop" sends nothing.
5. The same again, then "shorter": the card rewrites and counts down again. Let it send: it arrives in your own thread.
6. "what did emily say about friday" with that thread open: the answer panel answers from the thread.
7. "add test lunch to my calendar friday at 1", then "what's on my calendar friday": the event is there and is listed.
8. "remind me to buy stamps tonight": the reminder exists.
9. "email the pdf I downloaded to sam" with a PDF in Downloads and a contact Sam Benchley at `sam.benchley@example.com`: a draft with the attachment, nothing in Sent.
10. ⌃⌥⌘Space, type "close tab", Return: the tab closes.
11. Enroll your voice, then play a video that says "open safari": `another voice ignored`.
12. "stop" during any of the above halts it. "go to sleep", then "open safari": nothing happens until "wake up".

## 5. Order

1. F1, then F2. Nothing is announced before F2 passes.
2. F3 and F4, then the announcement.
3. F5 and #376 at once; F8 and F9 in parallel with them, since they touch different files.
4. F6 whenever the Developer ID arrives, then F7 and a re-release.
5. F10, then F11.
6. Phase 4 when a Claude key exists.

## 6. Decisions for Noah

| ID | Decision | Default if he says nothing |
|---|---|---|
| D1 | Publish 0.2.0 now, unsigned? | wait for his yes; nothing is released without it |
| D2 | May an MCP client read private things (threads, mail, calendar) through NoHands? It would put them in another agent's model, which the privacy rule in `docs/agents/project.md` forbids today | no: F10 offers only skills of class `none` |
| D3 | A Claude key and a budget for #369 | Phase 4 waits |
| D4 | Join the Apple Developer Program (99 USD a year) | F6 and F7 wait; F3 covers the Gatekeeper warning for people who use the one-line install |
| D5 | Is a `curl … \| sh` install that skips Apple's check acceptable on the site? | yes, with the SHA-256 check and a plain sentence saying what it skips |

## 7. Left out on purpose

- Windows and Linux.
- A long list of cloud providers. Claude stays the one cloud backend; F9 covers local servers.
- A local model that clicks through apps from screenshots. The L5 probe was a no-go (NH-348 as-built).
- A channel from other processes into the running app. F10 runs in the CLI.
- An on-screen mascot.
