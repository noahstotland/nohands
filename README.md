<p align="center">
  <img src="assets/icon.svg" width="96" height="96" alt="NoHands logo">
</p>

<h1 align="center">NoHands</h1>

<p align="center"><b>Say it. Your Mac does it.</b><br>
A free, open-source app that runs your Mac by voice.</p>

<p align="center">
  <a href="https://github.com/noahstotland/nohands/releases/latest/download/NoHands.dmg"><img src="https://img.shields.io/badge/Download_for_Mac-NoHands.dmg-047857?style=for-the-badge&logo=apple&logoColor=white" alt="Download NoHands for Mac"></a>
</p>

<p align="center">
  <a href="https://noahstotland.github.io/nohands/">Website</a> ·
  <a href="docs/installing.md">Install guide</a> ·
  <a href="docs/voice-commands.md">Voice commands</a> ·
  <a href="docs/privacy.md">Privacy</a>
</p>

NoHands listens for your voice and does what you say: it opens apps, types what you dictate, clicks anything on screen, and takes requests in your own words, such as "tell Sam I'm running late" or "what's on my calendar tomorrow". Speech is recognised on your Mac, so your audio never leaves it.

It needs a Mac with Apple silicon (M1 or later) and macOS 14 or later. It is early software; see [What to expect](#what-to-expect).

## Install

1. **[Download NoHands.dmg](https://github.com/noahstotland/nohands/releases/latest/download/NoHands.dmg)** and open it.
2. Drag **NoHands** onto the **Applications** folder.
3. Open NoHands from Applications. The Setup Assistant asks for the Microphone and Accessibility, offers to set up a model, and starts listening. It takes about two minutes, plus the model download if you choose one.

Then say "open Safari".

**Or install with one line** in Terminal: `curl -fsSL https://noahstotland.github.io/nohands/install.sh | sh`. It downloads the latest release, checks its SHA-256 against the release, copies NoHands into Applications and opens it. This path skips Apple's Gatekeeper check (a file fetched with `curl` carries no quarantine flag), so you don't see the warning below; it relies on the SHA-256 check instead. The script is [docs/install.sh](docs/install.sh).

**macOS blocks the first open.** NoHands is not notarized by Apple yet, so macOS says it can't check the app. Click **Done**, open **System Settings > Privacy & Security**, scroll to the message about NoHands, click **Open Anyway**, enter your password, then click **Open Anyway** again. You only do this once. The longer version, and how to uninstall, is in the [install guide](docs/installing.md).

## What you can say

| To do this | Say | Needs a model |
|---|---|---|
| Open apps and sites | `open safari`, `go to youtube.com`, `search for flights to lisbon` | No |
| Use windows and tabs | `new tab`, `close tab`, `left half`, `next window`, `full screen` | No |
| Press keys and shortcuts | `press command shift s`, `copy`, `paste`, `undo`, `enter` | No |
| Click anything | `show numbers`, then `click 12`; `click save`; `grid` | No |
| Scroll and move the pointer | `scroll down 10`, `scroll to the top`, `move to 12` | No |
| Dictate | `start dictating`, your words, `stop dictating`; `scratch that` | No |
| Edit text | `select the last sentence`, `replace coffee with tea`, `capitalize that` | No |
| Control sound and video | `play`, `pause`, `volume 40`, `mute`, `next track` | No |
| Rewrite text | `make that shorter`, `fix the grammar`, `translate that to French` | Yes |
| Send a message NoHands writes | `tell sam I'm running late`, `reply to emily that friday works` | Yes |
| Ask about what it can read | `what did emily say about friday`, `what's on my calendar tomorrow` | Yes |
| Calendar and reminders | `add dentist friday at 3`, `remind me to buy stamps tonight` | Yes |
| Mail and notes | `email the pdf I downloaded to sam` (saved as a draft) | Yes |
| Stop | `stop` halts anything; `go to sleep` and `wake up` pause and resume listening | No |

Every phrase is in [Voice commands](docs/voice-commands.md). You can also type a request: press ⌃⌥⌘Space for a one-line command bar, and what you type runs as if you had said it.

Before NoHands sends a message it wrote, it shows the text on a card with a short countdown. Say `stop` and nothing is sent, say `shorter` or `add that I can talk tomorrow` to change it, or say `send it`. If you say nothing, it sends when the countdown ends.

## Pick a model, or use none

Commands, dictation and clicking by number need no model. Requests in your own words do. The Setup Assistant sets up either of these, and the menu's **Model** item switches between them.

| | On this Mac | Claude |
|---|---|---|
| Cost | Free | Anthropic bills your API key for what you use |
| Privacy | Your requests stay on your Mac | Your words, and what the task needs, go to Anthropic, including a picture of the window you're working in if you allowed Screen Recording |
| Does | One request at a time that a skill covers: send a message, answer from a thread, add a reminder, open a site, and short tasks from the front app's menus | The same kinds of request, plus longer tasks that work through an app step by step |
| Setup | Click **Download and Set Up**. It installs [Ollama](https://ollama.com) and a model sized to your Mac's memory (a download of about 2 to 8 GB, and about 2 to 11 GB of memory while loaded) | Paste a key from the [Anthropic Console](https://console.anthropic.com/settings/keys) |

A Claude key added in the Setup Assistant tries the local model first and sends Claude only what it can't do, when the local model is set up too; with no local model, Claude gets every request the built-in commands don't cover. Switch with **Model** in the menu (**Local first, then Claude**, **Claude** or **Local model only**), and pick which local model under **Model › Local model**. More in [Tasks](docs/tasks.md) and [Configuration](docs/configuration.md#local-model-no-api-key).

## Privacy and safety

- **Your audio never leaves your Mac.** Speech recognition runs on-device.
- **Without a Claude key, nothing you say or NoHands reads is sent to a model off the Mac.** The network is used to download the speech models, Ollama and the local model, and app packs. Packs NoHands makes are shared only if you turn on **Share Packs I Make**.
- **With a Claude key,** requests the built-in commands don't cover go to Anthropic as text (with **Local first, then Claude**, only those the local model can't do), with what the task needs: the screen for a task, or what a skill read (a thread, an email, calendar lines). NoHands never puts a phone number or address from Contacts into a model request, though one showing on screen can be in a screenshot.
- **`stop` always works.** It is checked before anything else and halts whatever NoHands is doing.
- **Other voices.** Until you choose **Enroll My Voice…** in the menu, NoHands acts on anyone it hears, including a video. After you enroll, other voices are ignored, except for `stop`. It is a filter, not a lock, so say `go to sleep` before you step away or join a call.

What NoHands reads, stores and sends is listed in full in [Privacy](docs/privacy.md). To report a security problem, see [SECURITY.md](SECURITY.md).

## What to expect

NoHands is early software, run and measured on Apple silicon Macs against real apps.

- Built-in commands and dictation are the most solid part.
- The local model handles requests that one of NoHands' skills covers. It does not run open-ended tasks inside an app; those need Claude.
- Commands are in English.
- Windows, Linux and Intel Macs are not supported.

Found a bug? [Open an issue](https://github.com/noahstotland/nohands/issues).

## Docs

- [Install NoHands](docs/installing.md): the download, the Setup Assistant, uninstalling
- [Voice commands](docs/voice-commands.md): every phrase
- [Using NoHands](docs/using-nohands.md): the on-screen panels, permissions, skills, memory, logs
- [Tasks](docs/tasks.md): how requests in your own words run, and the guards on them
- [Configuration](docs/configuration.md): every setting, and the local model
- [App packs](docs/app-packs.md): add voice commands for more apps
- [Privacy](docs/privacy.md): what is read, stored and sent
- [CLI tools](docs/cli.md): `nohands-cli`, for trying each piece by hand
- [Releasing](docs/releasing.md): build, sign and notarize the disk image

## Build from source

You need Xcode 16 or the Swift 6 toolchain.

```bash
git clone https://github.com/noahstotland/nohands
cd nohands
scripts/bundle.sh && open build/NoHands.app
```

The first build downloads and compiles [FluidAudio](https://github.com/FluidInference/FluidAudio), and the speech models download on first use. On its first run from a terminal, `scripts/bundle.sh` offers to set up Ollama and the local model; `--local-model` or `--no-local-model` answers without asking, and `scripts/setup-local-model.sh` does it at any time.

macOS treats each ad-hoc rebuild as a new app, so it asks for the permissions again. [Using NoHands](docs/using-nohands.md) shows how to sign with a stable identity to avoid that.

Settings live in an optional file, `~/.config/nohands/config.json`; every key is in [Configuration](docs/configuration.md).

## Contributing

```bash
swift build
swift test
```

`swift test` needs no permissions and no Ollama; without Xcode, run `scripts/test.sh`. Code goes in `Sources/NoHandsCore` (pure logic), `Sources/NoHandsMac` (macOS integration), `Sources/NoHands` (the app) and `Sources/nohands-cli` (dev tool). A new voice phrase goes in [Voice commands](docs/voice-commands.md) in the same PR. Read [CONTRIBUTING.md](CONTRIBUTING.md) for the rest. The original [design spec](docs/superpowers/specs/2026-11-04-nohands-design.md) explains the architecture.

## License

NoHands is under the [Apache License 2.0](LICENSE). Third-party notices are in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).

Speech and local models are downloaded at run time and keep their own licences: Parakeet speech models (and the Parakeet CTC scoring model, downloaded only with `acousticScoring`) CC-BY-4.0, the Parakeet end-of-utterance model (`endOfTurnModel`, on by default) the NVIDIA Open Model License, Silero VAD MIT, the CAM++ speaker model Apache-2.0, Qwen3.5 9B (the local default with 12 GB of RAM or more) and Qwen 2.5 7B Apache-2.0. The 3B Qwen model, the low-memory default for the local backend, is research-only and not for commercial use (see THIRD_PARTY_LICENSES.md); set `localModel` to change it.
