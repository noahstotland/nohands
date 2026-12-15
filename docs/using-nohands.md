# Using NoHands

Panels, permissions, signing and logs. Back to the [README](../README.md).

```bash
scripts/bundle.sh && open build/NoHands.app
```

Build from an up-to-date `main` (`scripts/bundle.sh` warns when behind `origin/main`). A menu-bar app (no Dock icon) showing the mode: `Listening` (for commands), `Dictating`, `Asleep`, or `Paused`.

- **Prompt board.** One row per spoken prompt at the top of the pointer's screen: blue while live (`listening…`, `heard`, `Reading · looking at the screen`, `step n · <intent>`, `✗ <why>`), yellow `held`, green `done`, red `failed`, `dropped` or `skipped (busy)`, grey `stopped` or ignored. Finished rows stay 1.5 s (3 s if failed or dropped); at most four; notices (`NoHands is listening`, `microphone error`) show above. Details: `docs/superpowers/specs/2026-11-08-nh-71-no-hands-rows-design.md`, `docs/superpowers/specs/2026-11-15-nh-118-thinking-progress-design.md`.
- **Status bar.** Bottom right of the pointer's screen, below the corner panel; shows only with something to say (`Dictating`, `Asleep · say wake up`, `Paused`, `Loading speech model…`, a task step, a problem with its fix); hides with the grid or number badges. Off or Bottom Right from the menu (macOS user defaults, not `config.json`). Details: `docs/superpowers/specs/2026-11-07-nh-66-status-bar-overlay-design.md`, `docs/superpowers/specs/2026-11-15-nh-92-status-bar-corner-design.md`.
- **Corner panel.** While a request runs: what you said, the steps (`✓`, `✗`, a dot), a phase line (`Reading`, `Thinking` or `Acting`), `step 3` with no total; the outcome stays 1.5 s (3 s for a failure). Details: `docs/superpowers/specs/2026-11-08-nh-70-corner-overlay-design.md`.
- **Packs.** Voice commands for more apps from pack files. Each installed pack has an On toggle and Remove… (asks first); install one with `nohands-cli pack add <file>`, or browse a registry with Packs > Browse… (also Check for pack updates, or `nohands-cli pack search|install|update`). Share Packs I Make (asks first) sends the packs NoHands makes to the registry as public pull requests. Details: `docs/app-packs.md`.
- **Recent commands and View Logs.** The last 50 commands, newest first, as `<what you said> · done|failed|stopped|ignored`; each opens in the NoHands Logs window (handler, steps, Claude calls and tokens: `4 calls · 12,340 in · 48,100 cache read · 3,200 cache write`). The submenu also has Clear Log and Keep Command Log (stops recording). Details: `docs/superpowers/specs/2026-11-15-nh-111-view-logs-design.md`.

**First run:**

1. **Microphone:** macOS asks at start; on Don't Allow the menu shows "Microphone denied" with an open-Settings item.
2. **Accessibility:** enable NoHands under System Settings > Privacy & Security > Accessibility; a red "Grant Accessibility…" item shows until granted.
3. **Screen Recording** (optional): with Claude as backend and `taskScreenshots` (on by default) or `visionFallback`, a red "Grant Screen Recording…" item opens System Settings > Privacy & Security > Screen & System Audio Recording; it often applies after a relaunch. Without it steps run without a picture (`screen recording not granted`).
4. **Automation** (optional): asked only the first time you say a dark-mode phrase (`dark mode`, `light mode` or `toggle dark mode`), for System Events. The row says to allow it and say the phrase again; if you decline, `open automation settings` opens the list.
5. NoHands listens only once Microphone and Accessibility are granted, re-checking Accessibility every few seconds.

**Ad-hoc signature:** every rebuild is a new app to macOS, so re-grant Microphone, Accessibility, Screen Recording and Automation each time (to clear a stale Automation grant: `tccutil reset AppleEvents dev.nohands.app`). A stable identity avoids this:

```bash
CODESIGN_IDENTITY="Apple Development: Your Name (TEAMID)" scripts/bundle.sh
```

The app is not sandboxed. `scripts/bundle.sh` signs it without the hardened runtime, so it needs no entitlement to send Apple Events. `scripts/make-installer.sh` signs with the hardened runtime and passes `Resources/NoHands.entitlements` (microphone and Apple Events) to `codesign`. Any other hardened build must pass the same file, or the microphone and the dark-mode phrases fail as denied without a prompt. Under `swift run` there is no app bundle: the Automation prompt names the terminal.

**Speak Feedback:** a submenu with Off, Outcomes and All (the current one ticked). Off, the default, says nothing. Outcomes says how a task, macro or rewrite ended (`Done: open the menu.`, `Stuck: no Raptors game listed.`); All adds the model's questions and `Say yes to …`, and reads out what a task read. It applies at once and is saved to `config.json`. `spoken feedback on`, `spoken feedback all` and `spoken feedback off` do the same by voice. Say `stop` to cut it off, or just give the next command. See [Configuration](configuration.md) and [Privacy](privacy.md).

**Only your voice:** **Enroll My Voice…** in the menu pauses listening and shows five short phrases in the HUD, one every 4 seconds: read each aloud. NoHands saves a voice print (192 numbers, no audio) and from then on acts only on speech that sounds like you, in command mode and dictation; anything else shows `another voice ignored` on its row and does nothing. `stop` works from any voice. It also ignores its own spoken feedback by sound (`own voice ignored`). The first enrollment downloads a small speaker model (28 MB). **Enroll My Voice Again…** replaces the print; **Delete Voice Print** removes it at once and every voice is heard again. `nohands-cli enroll` does the same from a terminal. Thresholds: `speakerThreshold` and friends in [Configuration](configuration.md); what is stored: [Privacy](privacy.md).

**Keyboard layouts:** shortcuts and key presses follow the active input source (AZERTY, Dvorak, "… - QWERTY ⌘" layouts and others): command-A selects all on AZERTY instead of quitting. The layout is read again when you switch input source. A layout NoHands cannot read uses US key positions.

**When it acts:** the `listening…` row shows the words as you say them. A command that is easy to undo ("show numbers", "hide numbers", "scroll down five", "dictation mode") acts after a 200 ms pause; other complete commands ("click five", "go back", "new tab", "backspace", "delete word", and an app's own commands such as "reply all" in Mail or "command palette" in VS Code) after about half a second; a command that a number or a word could still follow ("volume up", "play", "skip back", "zoom in", "right click", "hide") also stops listening after about half a second, then waits about 0.6 s more before it acts, so "volume up … five" runs once, as "volume up five"; destructive ones ("close tab", "quit", "lock screen", "empty trash", an app command that closes, sends or deletes such as "close window" in Finder), commands that take your words (`type …`, `search for …`) and requests for the model wait for a full second of silence. A command that names something NoHands already knows acts after about half a second too: "click save" right after "show numbers" when Save is the only name that starts that way, "open notes" when no other app's name starts with "Notes", "open youtube" (a site name no other starts with; "open google" waits for "google maps"), a menu item or a browser tab once you have used a menu or tab command in that app. Otherwise ("open safari" with Safari Technology Preview installed, a name with "send" or "close" in it) it waits the full second. Saying `stop` while a task runs stops it as you finish the word, and cuts NoHands off if it is talking. In dictation, "stop dictating", "command mode", "go to the end of the line" and case changes act after about half a second; "scratch that", other deletes, selections and "go before/after …" wait the full second. NoHands also listens for how you end a sentence (a model of speech that marks where a turn ends): when it hears you finish, a request or a command that takes your words acts sooner, typically a few hundred ms, though never a destructive one, nothing that names sending, deleting, closing or quitting, never a spoken yes or anything said while a task runs, and never in dictation. Keys: `shortPauseMs`, `partialTranscripts` and `endOfTurnModel` in [Configuration](configuration.md) (Pausing mid-command).

**When you use the Mac yourself:** touching the keyboard, mouse or trackpad while a task runs pauses it with Claude (`paused · say continue` on its row): say "continue" and it reads the screen again and goes on; say anything else, or nothing for a minute, and it ends (`you took over`). With the classic loop or the local model it stops at once. See [Tasks](tasks.md#multi-step-tasks) for what counts, `takeoverPauseSeconds` and `stopOnUserInput` in [Configuration](configuration.md).

**Talking to a running task:** with Claude, words that add to the task ("also make it bold", "then save it", "the other one") go to it with its next step (`added to the task`); words that correct it ("no, the second one", "wait, use the blue one") cut off the step it is thinking about and ask again with your words. Other speech waits until the task ends. See [Tasks](tasks.md#multi-step-tasks) (Steering a running task).

**Early start:** while you are still saying a longer request that can only be a task, NoHands already reads the screen and warms up Claude, so the first step comes sooner. Nothing acts before you finish, and nothing of yours is sent early ([Privacy](privacy.md)). `earlyStart` in [Configuration](configuration.md) turns it off.

**Start at Login:** a menu item registers a login item and shows a tick; if turned off in Login Items it says `allow in Login Items`. Disabled under `swift run`.

**Logs:** each utterance logs `[asr=…ms total=…ms sinceVoice=…ms] <transcript> -> <what it did>`, plus `claude: step N <ms>ms cache=<read>/<written> in=<n> out=<n>`, `claude: session calls=<n> in=<n> cache=<read>/<written> out=<n>` (when each Claude task ends, the running total for this app session), `ollama: step N <ms>ms` and `intent backend: claude|local|off` lines:

```bash
log stream --predicate 'subsystem == "dev.nohands.app"'
```

Transcripts log as `<private>` unless private data logging is on (`sudo log config --mode "private_data:on"`); running `build/NoHands.app/Contents/MacOS/NoHands` from a terminal prints full lines.

**Claude API key:** shell exports do not reach an app started with `open`. Choose **Set Claude API key…**, paste, restart; saved to `~/.config/nohands/config.json`. Without a key and with `intentBackend` left at `auto`, natural-language commands use the local model (`local model not running: start Ollama` until it is set up). "LLM off" shows when `intentBackend` is `off`, or `claude` with no key.
