<p align="center">
  <img src="assets/icon.svg" width="112" height="112" alt="NoHands logo">
</p>

<h1 align="center">NoHands</h1>

<p align="center">
  <a href="https://github.com/noahstotland/nohands/releases/latest"><img src="https://img.shields.io/github/v/release/noahstotland/nohands?label=release&color=047857" alt="Latest release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache_2.0-blue" alt="License: Apache 2.0"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B_·_Apple_silicon-black?logo=apple" alt="macOS 14 or later on Apple silicon">
  <img src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white" alt="Swift 6">
</p>

<p align="center"><b>Say it. Your Mac does it.</b><br>
The open-source voice assistant for macOS. Speech stays on your Mac, and the model can too.</p>

<p align="center">
  <a href="https://github.com/noahstotland/nohands/releases/latest/download/NoHands.dmg"><img src="https://img.shields.io/badge/Download_for_Mac-NoHands.dmg-047857?style=for-the-badge&logo=apple&logoColor=white" alt="Download NoHands for Mac"></a>
</p>

<p align="center">
  <a href="https://noahstotland.github.io/nohands/">Website</a> ·
  <a href="docs/installing.md">Install guide</a> ·
  <a href="docs/voice-commands.md">Voice commands</a> ·
  <a href="docs/configuration.md">Configuration</a> ·
  <a href="docs/privacy.md">Privacy</a>
</p>

NoHands is a menu-bar app that runs your Mac by voice alone. It opens apps, types what you dictate and clicks anything on screen. It also takes requests in your own words: "tell Sam I'm running late", "what did Emily say about Friday", "remind me to buy stamps tonight". It writes the message, shows it to you, and sends it only if you let it.

Speech recognition runs on your Mac, so your audio never leaves it. Requests in your own words run on a local model through [Ollama](https://ollama.com), or on Claude if you add a key, or local first with Claude for what the local model can't do.

## Install

Needs a Mac with Apple silicon (M1 or later) and macOS 14 Sonoma or later. Intel Macs, Windows and Linux are not supported.

**One line in Terminal.** It downloads the latest release, checks its SHA-256 before installing anything, copies NoHands into Applications and opens it. No sudo.

```bash
curl -fsSL https://noahstotland.github.io/nohands/install.sh | sh
```

This path skips Apple's Gatekeeper check (a file fetched with `curl` carries no quarantine flag), so you don't see the warning below; it relies on the SHA-256 check instead. The script is [docs/install.sh](docs/install.sh).

**Or the disk image.** [Download NoHands.dmg](https://github.com/noahstotland/nohands/releases/latest/download/NoHands.dmg), open it, drag **NoHands** onto **Applications**, and open it from there.

**First open of the disk image.** NoHands is not notarized by Apple yet, so macOS says it can't check the app:

1. Click **Done**, then open **System Settings > Privacy & Security**.
2. Scroll to the message about NoHands, click **Open Anyway**, enter your password and click **Open Anyway** again.

Once is enough. The longer version, and how to uninstall, is in the [install guide](docs/installing.md).

**Then the Setup Assistant** asks for the Microphone and Accessibility, offers to set up a model, and lets you try "show numbers", "scroll down" and "stop" before you finish. It takes about two minutes, plus the model download if you choose one. Then say "open Safari".

**From source** (Xcode 16 or the Swift 6 toolchain):

```bash
git clone https://github.com/noahstotland/nohands && cd nohands
scripts/bundle.sh && open build/NoHands.app
```

## How it works

```mermaid
flowchart LR
    M[Microphone] --> V[Silero VAD<br/>speech or not]
    V --> A[Parakeet<br/>speech to text, on your Mac]
    A --> X{stop?}
    X -->|yes, any voice| H[Halt everything]
    X -->|no| S{Your voice?<br/>after you enroll}
    S -->|yes| G{Built-in<br/>command?}
    G -->|yes| E[Act through<br/>Accessibility]
    G -->|no| R[Router<br/>local model or Claude]
    R --> K[Typed skill<br/>Messages, Mail, Calendar,<br/>Reminders, Notes, files, web]
    K --> C[Draft card or a yes<br/>before anything is sent]
    C --> E
```

1. **Listen.** Silero VAD finds speech and Parakeet turns it into text, both on your Mac.
2. **Stop first.** `stop` is checked before anything else, from any voice, is never merged into another sentence, and halts whatever NoHands is doing. If you have enrolled your voice, everything else from other voices is ignored.
3. **Commands without a model.** Built-in commands, dictation and clicking by number run straight away with no model and no network.
4. **Skills for the rest.** Anything else goes to the router, which picks one typed skill (send a message, read a thread, add an event, find a file) and fills in its fields. A writer drafts messages in your voice, and answers come from what a skill read.
5. **Nothing goes out unseen.** A message NoHands wrote appears on a draft card with a countdown: say `stop`, `shorter` or `send it`. Phrases that are hard to take back, such as `empty trash`, ask first.

## Features

- **On-device speech.** Silero VAD, Parakeet speech recognition and an end-of-utterance model run on your Mac. Ordinary commands never touch the network.
- **Commands and dictation.** Open apps and sites, press shortcuts, manage windows and tabs, control sound and video, and dictate into any app with spoken punctuation, formatting and editing (`select the last sentence`, `scratch that`).
- **Click anything.** `show numbers` labels every clickable element, `click 12` or `click save` presses it, and `grid` lays a numbered grid over the screen. Controls are pressed through Accessibility, so the pointer stays put, with a pointer click as the fallback (`pressFirst`).
- **An assistant, not only commands.** Requests in your own words become typed skills across Messages, Mail, Calendar, Reminders, Notes, files, the web and apps. A spoken name resolves to one contact and one address, ranked by spelling and by sound.
- **Writes like you.** The writer drafts the message; `shorter`, `more formal` or `add that I can talk tomorrow` rewrite it on the card. `writingInstructions` sets a standing tone for everything it writes.
- **Answers from what it reads.** `what did emily say about friday` answers from the open thread, and `what's on my calendar tomorrow` from your calendar.
- **Local model first.** The Setup Assistant installs Ollama and a model sized to your Mac's memory. Any OpenAI-compatible server (LM Studio, llama.cpp's server) works too with `localAPI`. Claude is optional.
- **Instant replies with no model.** `what's 15 percent of 80` and `can you hear me` are answered at once, even while a task runs. `read that` reads the selected text aloud in the Mac's voice.
- **Dry run.** Say `dry run` before any command to see what it would do without doing it.
- **Only your voice.** **Enroll My Voice…** makes NoHands ignore other voices, including a video playing. `stop` works from any voice.
- **Stays out of the way.** `go to sleep` and `wake up` pause and resume listening, and `sleepInApps` puts it to sleep while a call app such as Zoom is in front.
- **Type instead.** ⌃⌥⌘Space opens a one-line command bar; what you type runs as if you had said it.
- **App packs.** Voice commands for more apps, installed from the [nohands-packs](https://github.com/noahstotland/nohands-packs) registry when an app comes to the front, or made from the app's menus by the local model.
- **MCP server.** `nohands-cli mcp` lets Claude Code, Cursor and other agents parse and run commands. See [Use it from other agents](#use-it-from-other-agents-mcp).
- **Microphones that just work.** On a multichannel audio interface it listens on the loudest channel.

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
| Read aloud, quick sums | `read that`, `what's 15 percent of 80` | No |
| See before doing | `dry run close tab` | No |
| Rewrite text | `make that shorter`, `fix the grammar`, `translate that to French` | Yes |
| Send a message NoHands writes | `tell sam I'm running late`, `reply to emily that friday works` | Yes |
| Ask about what it can read | `what did emily say about friday`, `what's on my calendar tomorrow` | Yes |
| Calendar and reminders | `add dentist friday at 3`, `remind me to buy stamps tonight` | Yes |
| Mail and notes | `email the pdf I downloaded to sam` (saved as a draft) | Yes |
| Stop | `stop` halts anything; `go to sleep` and `wake up` pause and resume listening | No |

Every phrase is in [Voice commands](docs/voice-commands.md).

Before NoHands sends a message it wrote, it shows the text on a card with a short countdown. Say `stop` and nothing is sent, say `shorter` or `add that I can talk tomorrow` to change it, or say `send it`. If you say nothing, it sends when the countdown ends.

## Pick a model, or use none

Commands, dictation and clicking by number need no model. Requests in your own words do. The Setup Assistant sets up either of these, and the menu's **Model** item switches between them.

| | On this Mac | Claude |
|---|---|---|
| Cost | Free | Anthropic bills your API key for what you use; the menu shows the cost per task and per day, with an optional daily cap |
| Privacy | Your requests stay on your Mac | Your words, and what the task needs, go to Anthropic, including a picture of the window you're working in if you allowed Screen Recording |
| Does | One request at a time that a skill covers: send a message, answer from a thread, add a reminder, open a site, and short tasks from the front app's menus | The same kinds of request, plus longer tasks that work through an app step by step |
| Setup | Click **Download and Set Up**. It installs [Ollama](https://ollama.com) and a model sized to your Mac's memory (a download of about 2 to 8 GB, and about 2 to 11 GB of memory while loaded) | Paste a key from the [Anthropic Console](https://console.anthropic.com/settings/keys) |

A Claude key added in the Setup Assistant tries the local model first and sends Claude only what it can't do, when the local model is set up too; with no local model, Claude gets every request the built-in commands don't cover. Switch with **Model** in the menu (**Local first, then Claude**, **Claude** or **Local model only**), and pick which local model under **Model › Local model**.

Already run LM Studio, llama.cpp's server or another OpenAI-compatible server? Set `localAPI` to `openai` and point `ollamaURL` at it ([Other local servers](docs/configuration.md#other-local-servers-localapi-openai)). More in [Tasks](docs/tasks.md) and [Configuration](docs/configuration.md#local-model-no-api-key).

## Use it from other agents (MCP)

`nohands-cli mcp` speaks the Model Context Protocol over stdin and stdout, so another agent can drive NoHands. To add it to Claude Code:

```bash
claude mcp add nohands -- /Applications/NoHands.app/Contents/MacOS/nohands-cli mcp
```

| Tool | What it does |
|---|---|
| `parse` | What the grammar would do with a phrase, without doing it |
| `run_phrase` | Runs one built-in command; a phrase that asks first (`empty trash`) is refused |
| `observe` | The front app's title, URL and numbered elements |
| `area__verb` (`app__open`, `calendar__create`, …) | One tool per skill that sends nothing and reads nothing private |

Another agent can never confirm a send: anything that needs a yes or a draft card is refused, and a recipient must be a phone number or email address, never a name looked up in Contacts. The grants are those of the app that started the server. Details: [MCP server](docs/cli.md#mcp-server).

## Privacy and safety

- **Your audio never leaves your Mac.** Speech recognition runs on-device.
- **Without a Claude key, nothing you say or NoHands reads is sent to a model off the Mac.** The network is used to download the speech models, Ollama and the local model, and app packs. Packs NoHands makes are shared only if you turn on **Share Packs I Make**.
- **With a Claude key,** requests the built-in commands don't cover go to Anthropic as text (with **Local first, then Claude**, only those the local model can't do), with what the task needs: the screen for a task, or what a skill read (a thread, an email, calendar lines). NoHands never puts a phone number or address from Contacts into a model request, though one showing on screen can be in a screenshot.
- **The local model is reached only on this Mac.** NoHands refuses an `ollamaURL` that isn't plain `http` on loopback.
- **`stop` always works.** It is checked before anything else and halts whatever NoHands is doing.
- **Nothing is sent unseen.** Messages wait on the draft card, phrases that are hard to take back ask first, and NoHands never watches what you type in other apps.
- **Other voices.** Until you choose **Enroll My Voice…** in the menu, NoHands acts on anyone it hears, including a video. After you enroll, other voices are ignored, except for `stop`. It is a filter, not a lock, so say `go to sleep` before you step away or join a call.

What NoHands reads, stores and sends is listed in full in [Privacy](docs/privacy.md). To report a security problem, see [SECURITY.md](SECURITY.md).

## FAQ

**Do I need an API key?** No. Commands, dictation and clicking need no model at all, and the local model handles requests in your own words for free. A Claude key adds longer tasks that work through an app step by step.

**What leaves my Mac?** With no Claude key, no requests and nothing NoHands reads; only downloads. With a key, see [Privacy](docs/privacy.md).

**Will it send a message without me seeing it?** No. Every message it writes appears on a draft card first, and `stop` cancels it.

**Does it work while I'm on a call or watching a video?** Enroll your voice so other voices are ignored, add your call apps to `sleepInApps`, or say `go to sleep`.

**Which languages?** Commands are in English.

**Intel Mac, Windows or Linux?** Not supported.

**Why does macOS ask for permissions again after an update?** The app is not signed with an Apple Developer ID yet, so macOS treats each build as a new app. A signed build is on the roadmap.

**Do I need Xcode?** Not to use it. To build from source you need Xcode 16 or the Swift 6 toolchain; with only the Command Line Tools, run the tests with `scripts/test.sh`.

## What to expect

NoHands is early software, run and measured on Apple silicon Macs against real apps.

- Built-in commands and dictation are the most solid part.
- The local model handles requests that one of NoHands' skills covers. It does not run open-ended tasks inside an app; those need Claude.

Found a bug? [Open an issue](https://github.com/noahstotland/nohands/issues).

## Roadmap

- A signed and notarized app, so the first open needs no **Open Anyway** and permissions survive updates.
- The Claude key kept in the Keychain instead of the config file.
- A demo video on the site and here.
- Longer, more reliable tasks inside apps.

## Docs

- [Install NoHands](docs/installing.md): the download, the Setup Assistant, uninstalling
- [Voice commands](docs/voice-commands.md): every phrase
- [Using NoHands](docs/using-nohands.md): the on-screen panels, permissions, skills, memory, logs
- [Tasks](docs/tasks.md): how requests in your own words run, and the guards on them
- [Configuration](docs/configuration.md): every setting, and the local model
- [App packs](docs/app-packs.md): add voice commands for more apps
- [Privacy](docs/privacy.md): what is read, stored and sent
- [CLI tools](docs/cli.md): `nohands-cli`, the MCP server, and trying each piece by hand
- [Releasing](docs/releasing.md): build, sign and notarize the disk image

## Contributing

Pull requests are welcome. Tests need no permissions, no network and no Ollama.

```bash
swift build
swift test          # or scripts/test.sh with only the Command Line Tools
```

Code goes in `Sources/NoHandsCore` (pure logic), `Sources/NoHandsMac` (macOS integration), `Sources/NoHands` (the app) and `Sources/nohands-cli` (dev tool). A new voice phrase goes in [Voice commands](docs/voice-commands.md) in the same PR. Read [CONTRIBUTING.md](CONTRIBUTING.md) for the rest. The original [design spec](docs/superpowers/specs/2026-11-04-nohands-design.md) explains the architecture.

On its first run from a terminal, `scripts/bundle.sh` offers to set up Ollama and the local model; `--local-model` or `--no-local-model` answers without asking, and `scripts/setup-local-model.sh` does it at any time. macOS treats each ad-hoc rebuild as a new app, so it asks for the permissions again; [Using NoHands](docs/using-nohands.md) shows how to sign with a stable identity to avoid that. Settings live in an optional file, `~/.config/nohands/config.json`.

## License

NoHands is under the [Apache License 2.0](LICENSE). Third-party notices are in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).

Speech and local models are downloaded at run time and keep their own licences: Parakeet speech models (and the Parakeet CTC scoring model, downloaded only with `acousticScoring`) CC-BY-4.0, the Parakeet end-of-utterance model (`endOfTurnModel`, on by default) the NVIDIA Open Model License, Silero VAD MIT, the CAM++ speaker model Apache-2.0, Qwen3.5 9B (the local default with 12 GB of RAM or more) and Qwen 2.5 7B Apache-2.0. The 3B Qwen model, the low-memory default for the local backend, is research-only and not for commercial use (see THIRD_PARTY_LICENSES.md); set `localModel` to change it.
