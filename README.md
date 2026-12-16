<img src="assets/icon.svg" width="64" height="64" alt="NoHands logo">

# NoHands

Control your Mac with your voice and nothing else. Dictate into any app, press shortcuts, move and click the mouse, and ask for things in your own words: send a message NoHands writes for you, answer a question about a thread or a page, add a reminder. Speech recognition runs on-device, so ordinary commands never touch the network.

Status: early software, run and measured on an Apple Silicon Mac against real apps. Open-ended tasks need Claude; the local model handles requests one of NoHands' skills covers.

## How it works

```
mic → Silero VAD → Parakeet speech recognition (on-device)
    → mode machine ─┬─ dictation  → formatter → type text
                    ├─ command    → fast grammar (no network) → actions
                    │                └ unmatched → Claude: task over the screen → actions
                    │                            local model: one skill, a command, text to write, or "can't" 
                    └─ sleep      → only "wake up" is honored
    → executor: keyboard/mouse events, accessibility lookups, grid and label overlays
```

It also takes typed requests: ⌃⌥⌘Space opens a one-line command bar, and what you type runs exactly as the same words spoken. A deterministic grammar matches common commands in under a millisecond. With Claude, anything it does not understand runs as a task: the model looks at the frontmost app, picks a step, and repeats until done. With the local model it is one request: the model picks a skill (send a message, read a thread, add an event, open a site…) and code runs it, or it says it can't ([Tasks](docs/tasks.md)). Saying "stop" always halts the task. "show numbers" labels clickable elements and "grid" overlays a numbered grid, so you can click anything by number.

## Download

Not a developer? Download the disk image from the [latest release](https://github.com/noahstotland/nohands/releases/latest), drag NoHands into Applications and open it. A Setup Assistant walks you through permissions and the optional AI model, with no Terminal needed. Step by step: [Install NoHands](docs/installing.md).

The rest of this page is for building from source.

## Requirements

- Apple Silicon Mac, macOS 14 or later
- Xcode 16 / Swift 6 toolchain
- Microphone and Accessibility permissions (plus Screen Recording for task screenshots with Claude; the other permissions are asked for when a request first needs them, see [Privacy](docs/privacy.md#permissions))
- Optional, for natural-language commands: an Anthropic API key, or a local model through [Ollama](https://ollama.com) (no key; a 2 to 8 GB download chosen by RAM, about 2 to 11 GB of memory while loaded)

## Build and first run

```bash
scripts/bundle.sh && open build/NoHands.app
```

The first time, it asks whether to set up Ollama and the local model for natural-language commands. Press Enter to accept, and it runs `scripts/setup-local-model.sh` after the build (2 to 8 GB). It asks once per Mac and doesn't ask if the model is already there. `--local-model` or `--no-local-model` answers without asking.

Build from an up-to-date `main`. The first build downloads and compiles [FluidAudio](https://github.com/FluidInference/FluidAudio), and the speech models download on first use. NoHands is a menu-bar app with no Dock icon. The menu bar shows the mode: `Listening` (for commands), `Dictating`, `Asleep`, or `Paused`.

A fresh install opens the **Setup Assistant** (also under **Setup Assistant…** in the menu). It asks for the first three permissions below with an explanation, sets up Claude or the local model, and starts listening when you click **Start Using NoHands**. Without it:

1. **Microphone:** macOS asks at start. If you say no, the menu shows "Microphone denied" with an item that opens Settings.
2. **Accessibility:** enable NoHands under System Settings > Privacy & Security > Accessibility. A red "Grant Accessibility…" item shows until you do.
3. **Screen Recording** (optional): for task screenshots with Claude (`taskScreenshots`, on by default) or `visionFallback`. A red "Grant Screen Recording…" item opens the setting.
4. **Automation** (optional): macOS asks once per app, the first time a request needs it: System Events for a dark-mode phrase, Messages to send a text, Mail to search or draft, Notes to add a note. Allow it and say the request again.
5. **Contacts, Calendars, Reminders** (optional): macOS asks the first time a request names a person, or reads or changes your calendar or reminders.
6. **Full Disk Access** (optional): only with `messagesDatabase` on, to read Messages threads from the Messages database. Turn it on yourself in System Settings > Privacy & Security.

Each permission, what needs it and what happens without it: [Privacy](docs/privacy.md#permissions).

NoHands starts listening once Microphone and Accessibility are granted. Every ad-hoc rebuild is a new app to macOS, so you grant them again each time (`tccutil reset AppleEvents dev.nohands.app` clears the Automation one); [Using NoHands](docs/using-nohands.md) shows how to sign with a stable identity to avoid that. It also covers the on-screen panels, Start at Login and logs.

## Try these

Say these, one at a time:

- `open safari`
- `go to youtube.com`
- `show numbers`, then `click 12`
- `scroll down 10`
- `new tab`
- `start dictating`, then some words, then `stop dictating`
- `select the last sentence`
- `play`, `pause`, `volume 40`
- `go to sleep`, then `wake up`
- `stop`

Say something the grammar does not know, such as "text sam that I'm running late" or "what's on my calendar tomorrow", and the model takes over. All phrases are in [Voice commands](docs/voice-commands.md).

## Claude or a local model

The grammar works with no setup. Natural-language commands need a model: with no Claude key they use the local model, and show `local model not running: start Ollama` until it is set up. Pick one:

- **Claude:** choose **Set Claude API key…** in the menu, paste your key and restart. The default model is `claude-haiku-5-5`.
- **A local model:** say yes when `scripts/bundle.sh` asks on first install, or run `scripts/setup-local-model.sh` at any time. It installs Ollama with Homebrew if needed, pulls a model sized to your RAM and smoke tests it. Nothing leaves the Mac.

The menu's **Model** item picks **Local first, then Claude** (the default with a key), **Claude** or **Local model only**, with no restart. The local model picks one skill per request (messages, mail drafts, calendar, reminders, notes, files, sites, the clipboard, apps, shortcuts), writes and answers from what it read, repairs a misheard command, and does short tasks by choosing one of the front app's menu items or controls ("export this as a PDF", up to three checked steps); it runs no open-ended task in an app, and a request nothing covers goes to Claude when a key is set, or says what would let it. Use Claude for tasks. Details are in [Tasks](docs/tasks.md#on-the-local-model-the-router) and [Configuration](docs/configuration.md#local-model-no-api-key).

## Configuration

Optional file `~/.config/nohands/config.json`. Every key may be omitted, and changes apply after a restart. Invalid JSON falls back to defaults and is flagged in the menu. The API key can also come from `ANTHROPIC_API_KEY` (this reaches the app only from a terminal). Every key, default and range is in [Configuration](docs/configuration.md).

## Privacy

- Audio never leaves your machine.
- Only commands the grammar can't match go to a model, as text: the local model through Ollama on `127.0.0.1`, or Claude. With `intentBackend` `auto` (the default) requests go to the local model first, and to Claude only what it cannot do, and only with a key. `local` never uses Claude.
- What goes to Claude depends on the request: your words, the screen on each task step (the element list and, with `taskScreenshots` on, a picture), and what a skill read (a thread, mail, calendar lines, contact names but never their numbers or addresses). `privateCompose` keeps what skills read on the Mac.
- Without an API key nothing is sent off the Mac except pack downloads and the first model downloads.
- Finished tasks are remembered as routes (your goal, the site and the names of what was clicked; typed text and answers are cut from the saved steps; a route that can replay without the model also keeps the window titles, element titles and web addresses it checked, see [Privacy](docs/privacy.md)) in `~/.config/nohands/routes.json`, mode 600 on this Mac; say "forget all routes" to clear it.
- Packs use the network when an app with no pack comes to the front (NoHands looks for its pack in the registry and installs it; `"autoPacks": false` turns this off), and when you open Packs > Browse…, check for pack updates or run `nohands-cli pack search`, `install` or `update`. The request carries only the registry's or pack's address and fixed headers, the registry host sees your IP address and which pack you downloaded, and installed packs work with the network off.
- There is no wake-word model. Until you enroll your voice (**Enroll My Voice…** in the menu, or `nohands-cli enroll`), other people or loud playback can be acted on. Once you enroll, other voices are ignored except `stop`. It is a filter, not a lock: a similar voice or a recording can pass, and speech is let through while the speaker model loads or if it fails. The voice print (numbers only) never leaves the Mac. Say "go to sleep" before leaving the desk or during calls.

The full list of what is sent is in [Privacy](docs/privacy.md).

## More docs

- [Voice commands](docs/voice-commands.md): every phrase
- [Install NoHands](docs/installing.md): the download and Setup Assistant, for non-developers
- [Using NoHands](docs/using-nohands.md): panels, permissions, signing, logs
- [Releasing](docs/releasing.md): build, sign and notarize the disk image
- [Configuration](docs/configuration.md): config keys and the local model
- [App packs](docs/app-packs.md): add voice commands for more apps from a pack file or a signed pack registry, and publish your own registry
- [Tasks](docs/tasks.md): how multi-step requests run, guards, the agent-desktop harness
- [CLI tools](docs/cli.md): `nohands-cli` subcommands for trying each piece by hand
- [Privacy](docs/privacy.md)
- [Design spec](docs/superpowers/specs/2026-11-04-nohands-design.md) and [implementation plan](docs/superpowers/plans/2026-11-04-nohands-voice-control.md)

## Contributing

```bash
swift build
swift test
```

`swift test` needs no permissions and no Ollama; without Xcode, run `scripts/test.sh`. Code goes in `Sources/NoHandsCore` (pure logic), `Sources/NoHandsMac` (macOS integration), `Sources/NoHands` (the app) and `Sources/nohands-cli` (dev tool). One ticket is one branch and one PR, commits are conventional (`feat:`, `fix:`, `docs:`), and a new voice phrase goes in [Voice commands](docs/voice-commands.md) in the same PR. Read [CONTRIBUTING.md](CONTRIBUTING.md) for the rest. To report a security problem, see [SECURITY.md](SECURITY.md).

## License

NoHands is under the [Apache License 2.0](LICENSE). Third-party notices are in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).

Speech and local models are downloaded at run time and keep their own licences: Parakeet speech models (and the Parakeet CTC scoring model, downloaded only with `acousticScoring`) CC-BY-4.0, the Parakeet end-of-utterance model (`endOfTurnModel`, on by default) the NVIDIA Open Model License, Silero VAD MIT, the CAM++ speaker model Apache-2.0, Qwen3.5 9B (the local default with 12 GB of RAM or more) and Qwen 2.5 7B Apache-2.0. The 3B Qwen model, the low-memory default for the local backend, is research-only and not for commercial use (see THIRD_PARTY_LICENSES.md); set `localModel` to change it.
