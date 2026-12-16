<p align="center">
  <img src="assets/icon.svg" width="96" height="96" alt="NoHands logo">
</p>

<h1 align="center">NoHands</h1>

<p align="center">
  <b>A voice assistant for your Mac that doesn't need the internet.</b><br>
  Set it up once. Then pull the plug on the Wi-Fi and keep talking.
</p>

<p align="center">
  <a href="https://github.com/noahstotland/nohands/releases/latest/download/NoHands.dmg"><img src="https://img.shields.io/badge/Download_for_Mac-NoHands.dmg-047857?style=for-the-badge&logo=apple&logoColor=white" alt="Download NoHands for Mac"></a>
</p>

<p align="center">
  <a href="https://noahstotland.github.io/nohands/">Website</a> ·
  <a href="docs/installing.md">Install guide</a> ·
  <a href="docs/voice-commands.md">Every phrase</a> ·
  <a href="docs/privacy.md">Privacy</a> ·
  <a href="https://github.com/noahstotland/nohands/releases/latest">What's new</a>
</p>

---

Most voice assistants are a microphone taped to somebody else's computer. NoHands brings the whole brain home.

The ears (speech recognition) and the brain (a local language model) both live on your Mac. The first time you open NoHands, the Setup Assistant downloads them once. After that you can switch the Wi-Fi off and it still opens your apps, types what you say, clicks things, writes your messages, reads your threads and answers questions about them. **No account. No API key. No subscription. No audio leaving the building.**

(Your messages still need the internet to actually arrive. NoHands is good, not magic.)

## 🔌 What runs on your Mac

| The job | What does it | Where it lives |
|---|---|---|
| Hearing that you're talking | Silero VAD | your Mac |
| Turning speech into text | Parakeet | your Mac |
| Knowing you've finished your sentence | Parakeet end-of-utterance model | your Mac |
| Knowing it's *you* talking (optional) | CAM++ voice print | your Mac |
| Understanding "tell sam I'm running late" | a Qwen model in [Ollama](https://ollama.com), picked to fit your Mac's memory (a 2 to 8 GB download) | your Mac |
| Writing the message, answering the question | the same local model | your Mac |
| Actually clicking and typing | macOS Accessibility | your Mac |

That's the whole stack. Notice a pattern?

**What still goes online, and when:**

- **The one-time download** of the models above, during setup. The local model comes from Ollama's registry; the speech models from Hugging Face.
- **App packs**, small files that add voice commands for an app, fetched from the [nohands-packs](https://github.com/noahstotland/nohands-packs) registry when a new app comes to the front. Already-installed packs work offline. Turn it off with `autoPacks` `false`.
- **Claude, only if you add a key.** It's an optional turbo button for long tasks inside apps. Never on by default.

Every network call NoHands makes is listed in [Privacy](docs/privacy.md#other-network-use).

## ⬇️ Get it

You need a Mac with Apple silicon (M1 or later) on macOS 14 Sonoma or later, and some free disk space for the brain.

**One line in Terminal:**

```bash
curl -fsSL https://noahstotland.github.io/nohands/install.sh | sh
```

It downloads the latest release, checks its SHA-256 before touching anything, puts NoHands in Applications and opens it. No sudo. A file fetched with `curl` carries no quarantine flag, so this skips Apple's Gatekeeper check and relies on the SHA-256 instead ([read the script](docs/install.sh)).

**Or the disk image:** [download NoHands.dmg](https://github.com/noahstotland/nohands/releases/latest/download/NoHands.dmg), drag **NoHands** onto **Applications**, open it. NoHands isn't notarized by Apple yet, so the first open is blocked: click **Done**, go to **System Settings > Privacy & Security**, click **Open Anyway** next to the NoHands message, enter your password, and click **Open Anyway** again. Once is enough ([details](docs/installing.md)).

**Then let the Setup Assistant cook.** It asks for the Microphone and Accessibility, and **Download and Set Up** installs Ollama and the right model for your Mac. While the brain downloads you can already try `show numbers`, `scroll down` and `stop`. When it's done, you're offline-ready.

**From source** (Xcode 16 or the Swift 6 toolchain):

```bash
git clone https://github.com/noahstotland/nohands && cd nohands
scripts/bundle.sh --local-model && open build/NoHands.app
```

## 🗣️ Talk to it

**Around the Mac.** `open safari` · `go to youtube.com` · `new tab` · `left half` · `full screen` · `press command shift s` · `volume 40` · `next track` · `scroll down 10`

**Click anything without touching anything.** `show numbers` puts a number on every clickable thing, then `click 12`. Or `click save`. Or `grid` for a numbered grid over the whole screen. Buttons get pressed directly, so your pointer stays where it is.

**Type with your mouth.** `start dictating`, say your piece, `stop dictating`. Then `select the last sentence`, `replace coffee with tea`, `scratch that`.

**The assistant bits, all on the local model.**

- `tell sam I'm running late`: it writes the message and finds the right Sam by spelling and by sound.
- `reply to emily that friday works`
- `what did emily say about friday`: it answers from the open thread.
- `what's on my calendar tomorrow`
- `add dentist friday at 3` · `remind me to buy stamps tonight`
- `email the pdf I downloaded to sam`: saved as a draft.
- `make that shorter` · `fix the grammar` · `translate that to French`

**No model needed at all.** `what's 15 percent of 80` · `read that` (reads the selection aloud) · `can you hear me` · `dry run close tab` (shows what would happen and does nothing)

**The two most important words.** `stop` halts anything, from any voice, every time. `go to sleep` and `wake up` pause and resume listening.

Rather type? ⌃⌥⌘Space opens a one-line command bar. The full phrasebook is in [Voice commands](docs/voice-commands.md).

## 📮 The countdown card

NoHands never sends a message you haven't seen. When it writes one, the text appears on a card with a short countdown:

- say `stop` and nothing is sent
- say `shorter`, `more formal` or `add that I can talk tomorrow` and it rewrites, then counts down again
- say `send it` to send now
- say nothing and it sends when the countdown ends

Want it to always sound like you? Set `writingInstructions` once ("short, lowercase, no exclamation marks") and every draft follows it.

## 🧠 Choose your brain

| | Local model | Claude (optional) |
|---|---|---|
| Internet | Only for the one-time download | Every request it handles |
| Cost | Free | Anthropic bills your API key; the menu shows the cost per task and per day, with an optional daily cap |
| Privacy | Your requests stay on your Mac | Your words, and what the task needs, go to Anthropic, including a picture of the window you're working in if you allowed Screen Recording |
| Good at | One request at a time that a skill covers: send a message, answer from a thread, add a reminder, open a site, and short tasks from the front app's menus | The same kinds of request, plus longer tasks that work through an app step by step |

Add a Claude key in the Setup Assistant and NoHands goes **Local first, then Claude**: the local model tries every request and Claude only gets what it can't do. Change it under **Model** in the menu, or pick a different local model under **Model › Local model**.

Already running LM Studio, llama.cpp's server or another OpenAI-compatible server? Set `localAPI` to `openai` and point `ollamaURL` at it ([how](docs/configuration.md#other-local-servers-localapi-openai)). NoHands only talks to a local model over plain `http` on this Mac, and refuses any other address.

## 🔒 House rules

- **Your audio never leaves your Mac.** Ever.
- **With no Claude key, nothing you say and nothing NoHands reads goes to a model off the Mac.**
- **With a Claude key,** requests the local model can't handle go to Anthropic as text, with what the task needs: the screen for a task, or what a skill read (a thread, an email, calendar lines). NoHands never puts a phone number or address from Contacts into a model request, though one showing on screen can be in a screenshot.
- **`stop` wins.** It's checked before anything else, never merged into another sentence, and halts whatever's running.
- **No surprise sends.** Messages wait on the countdown card, and phrases that are hard to take back, like `empty trash`, ask for a yes first.
- **It minds its own business.** NoHands never watches what you type in other apps.
- **Other voices.** Until you choose **Enroll My Voice…** in the menu, NoHands acts on anyone it hears, including a video. After you enroll, other voices are ignored, except for `stop`. It's a filter, not a lock, so say `go to sleep` before you step away. Add your call apps to `sleepInApps` and it naps on its own while they're in front.

The full list of what's read, stored and sent: [Privacy](docs/privacy.md). Security problem? [SECURITY.md](SECURITY.md).

## 🤖 Let other agents drive

`nohands-cli mcp` is an MCP server, so Claude Code, Cursor and friends can use NoHands too:

```bash
claude mcp add nohands -- /Applications/NoHands.app/Contents/MacOS/nohands-cli mcp
```

They get `parse`, `run_phrase`, `observe` and one tool per skill that sends nothing and reads nothing private. They can never say yes to a send. Details: [MCP server](docs/cli.md#mcp-server).

## 🚧 Honest status

NoHands is early software, run and measured on Apple silicon Macs against real apps.

- Built-in commands and dictation are the most solid part.
- The local model handles requests that one of NoHands' skills covers. It does not run open-ended tasks inside an app; those need Claude.
- Commands are in English.
- Intel Macs, Windows and Linux aren't supported.
- The app isn't signed with an Apple Developer ID yet, so macOS may ask for permissions again after an update. That's next on the list.

Something broke? [Open an issue](https://github.com/noahstotland/nohands/issues).

## 📚 Read more

[Install](docs/installing.md) · [Voice commands](docs/voice-commands.md) · [Using NoHands](docs/using-nohands.md) · [Tasks](docs/tasks.md) · [Configuration](docs/configuration.md) · [App packs](docs/app-packs.md) · [Privacy](docs/privacy.md) · [CLI and MCP](docs/cli.md) · [Releasing](docs/releasing.md)

## 🛠️ Build it with us

Pull requests welcome. The tests need no permissions, no network and no Ollama, which feels on-brand.

```bash
swift build
swift test          # or scripts/test.sh with only the Command Line Tools
```

Code lives in `Sources/NoHandsCore` (pure logic), `Sources/NoHandsMac` (macOS integration), `Sources/NoHands` (the app) and `Sources/nohands-cli` (dev tool). A new voice phrase goes in [Voice commands](docs/voice-commands.md) in the same PR. [CONTRIBUTING.md](CONTRIBUTING.md) has the rest, and the [design spec](docs/superpowers/specs/2026-11-04-nohands-design.md) explains the architecture.

`scripts/bundle.sh` asks once whether to set up Ollama and the local model (`--local-model` or `--no-local-model` answer without asking; `scripts/setup-local-model.sh` does it any time). macOS treats each ad-hoc rebuild as a new app and asks for permissions again; [Using NoHands](docs/using-nohands.md) shows how to sign with a stable identity. Settings live in an optional `~/.config/nohands/config.json`; every key is in [Configuration](docs/configuration.md).

## ⚖️ License

NoHands is under the [Apache License 2.0](LICENSE). Third-party notices are in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).

Speech and local models are downloaded at run time and keep their own licences: Parakeet speech models (and the Parakeet CTC scoring model, downloaded only with `acousticScoring`) CC-BY-4.0, the Parakeet end-of-utterance model (`endOfTurnModel`, on by default) the NVIDIA Open Model License, Silero VAD MIT, the CAM++ speaker model Apache-2.0, Qwen3.5 9B (the local default with 12 GB of RAM or more) and Qwen 2.5 7B Apache-2.0. The 3B Qwen model, the low-memory default for the local backend, is research-only and not for commercial use (see THIRD_PARTY_LICENSES.md); set `localModel` to change it.
