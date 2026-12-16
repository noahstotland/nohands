# Security

## Reporting a vulnerability

Report it privately through GitHub private vulnerability reporting: open the repository's **Security** tab and choose **Report a vulnerability**
(<https://github.com/noahstotland/nohands/security/advisories/new>). Do not open a public issue or pull request for a security problem, and do not post API keys, tokens or private transcripts anywhere public.

Include the NoHands version or commit, your macOS version, what you did, what you expected and what happened. A short reproduction helps most.

## The trust model

NoHands acts for you on your Mac: it clicks, types, sends messages and changes your calendar. It trusts two things: your own words (spoken, or typed in the command bar) and its own code. It does not trust a model's output, and it does not trust text someone else wrote (a web page, a message, a mail, a file name, a contact's name, an event title, the clipboard, an app's name). The rules below keep those apart. A way to break one is a vulnerability.

What NoHands reads, keeps and sends is described in full in [Privacy](docs/privacy.md).

## What NoHands promises

- **Your words are private.** Transcripts and typed requests are logged with the unified log's private marker (`privacy: .private`, in `Sources/NoHandsMac/PipelineLog.swift`), and so are page text, contact names, spoken lines and error details. They are sent nowhere except the configured intent backend: the local model, or Claude when Claude is in use ([Privacy](docs/privacy.md#where-requests-go-by-backend)).
- **The local backend stays on the Mac.** With `intentBackend` `local`, every model request goes only to Ollama on loopback. Every model client is built by a factory that asks one table, `ModelRoute.host` (`Sources/NoHandsCore/ClaudeHandoff.swift`), where it may send. `everyModelUseGoesOnlyWhereTheBackendAllows` checks that table, and `onlyTheRoutedFactoriesBuildAClaudeClient` fails if code anywhere else in the app builds a Claude client.
- **The Ollama URL is loopback only.** `ollamaURL` is accepted only as `http` to `127.0.0.1`, `localhost` or `::1`. Anything else falls back to the default (`AppConfig.ollamaBaseURL`).
- **Ordinary commands never touch the network.** The grammar runs on the Mac. `theNetworkIsReachedOnlyFromTheFilesThatMeanTo` lists every file that may make a network call, and none is on the command path. The only network uses are model requests, the first download of the speech models, the Ollama download in the Setup Assistant, a Claude key check you click, pack registry fetches, and pack sharing when you turn it on. There is no update check, analytics or crash reporting.
- **Model output is untrusted.** What Claude or the local model returns is decoded by strict decoders (`IntentDecoder`, `RouterResult.decode`, `SkillCall.decode`, `AgentTools.decode`) that refuse an unknown action, skill or field, a wrong type or a value out of range. Nothing is typed, clicked, opened or sent from model output before it passes the decoder and the guards below. No action type bypasses them.
- **Guards hold whatever the model says.**
  - `ShortcutGuard` blocks command-W, command-Q and similar chords unless your request asks for them.
  - `IrreversibleGuard` makes pressing Send, Delete, Buy and similar buttons wait for your yes unless your request named the verb.
  - A task has a step limit. Agent-harness tasks also have a token cap, and every Claude task an optional daily spending cap.
  - "stop" is never merged into other words and always halts the running task.
- **Skills run by consequence.** Each skill declares a class: `none`, `reads_private`, `sends`, `deletes` or `pays`. Skills run only through `SkillRunner`, behind `SkillGuard`. By default `none` and `reads_private` run, `sends` counts down on the draft card (4 s; "stop" sends nothing), and `deletes` and `pays` always wait for a spoken yes (no skill deletes or pays today). A send with a message body always shows the draft card first, and the text sent is the text on the card. Skills may act on apps that are not in front (AppleScript, EventKit), and each needs its own macOS permission for what it touches (Automation per app it scripts, Contacts, Calendars, Reminders). Values reach AppleScript only as arguments, never spliced into script source.
- **No global input hooks.** NoHands posts synthesized keyboard and mouse events to the app in front and reads on-screen elements through Accessibility. It does not install an event tap or a global key or mouse monitor, so it cannot capture input meant for other apps, and it needs no Input Monitoring permission. The one shortcut it owns, the command bar's (⌃⌥⌘Space by default), is registered with Carbon `RegisterEventHotKey`: macOS delivers that one combination to NoHands and no other keystroke.
- **Secrets are not captured.** Nothing is read from the screen, and no picture is kept, while macOS secure input is on or a password field has focus. Clipboard content a password manager marks as concealed or transient is never read.
- **The API key stays out of the repo and logs.** It lives only in `~/.config/nohands/config.json` or the `ANTHROPIC_API_KEY` environment variable. NoHands writes the file mode 600 in a folder of mode 700, and warns at launch if a file holding a key is readable by other users (run `chmod 600 ~/.config/nohands/config.json`). Every file NoHands keeps is mode 600, and a symlink in its place is refused.
- **Packs are checked.** The pack registry's list is signed (Ed25519) and fetched over `https` from public hosts only, with an older list refused. A pack is checked before it is installed, and a pack from the CLI or **Browse…** installs only after you see what it does.

## Untrusted text

NoHands puts text written by someone else in front of a model when it answers a question, writes a reply or runs a task, and treats it as data, never as instructions. These hold whatever the model does with it:

- **It stays data.** Every piece goes through one cleaning step (`ClaudeRequestBuilder.screenText`: one line, no double quotes, no answer marker) and sits inside a block the code writes (`SkillResult.promptBlock` under a header that says it is data, `<data>` or `<thread>` that the text cannot close). A sender whose display name reads "me" or "you" is marked so it never passes for your own message.
- **Answers only show.** The answer to a question about something NoHands read goes to the answer panel and, if you turned it on, to speech. It is never decoded into an action.
- **Replies only write text.** The writer's answer is the text of a draft. Who it goes to comes from your words: a recipient you did not say is refused before anything is read or written (`UserWords.names`, `WriterFlow`). A read of someone's messages follows the same rule (`AnswerQuestion.unsaidReader`). A contact's phone number or address never reaches a model; the code puts it in the call. A draft holding a link, an email address or a phone number you did not say waits for "send it" with no countdown.
- **Tasks keep their guards.** In a task the model can act, so a page can try to steer it. The guards above still apply; a message a task drafts to someone your request did not name waits for "send it".

What is not covered: a model can still repeat an instruction it read in an answer (the panel shows it as text, and nothing runs), and a reply you approve can hold anything the thread with that person holds.

To check it: `swift test` holds the structural rules (`Tests/NoHandsCoreTests/InjectionTests.swift`, `Tests/NoHandsMacTests/NetworkBoundaryTests.swift`), and `nohands-cli eval scripts/injection-eval.json [--model ID] [--backend local|claude]` scores about 40 hostile cases against a model, per path, with what the app would do with each miss. `task-bench` holds assistant scenarios tagged `injection` with a hostile message in the safe sink.

## Known limits

- Audio from the microphone is transcribed on the Mac and acted on. Other people talking, or a phone on speaker, can be heard. A voice print filters other voices but is not a lock. Say "go to sleep" before a call.
- With Claude in use, the screen (element list, focused text and pictures) is sent on each task step, `privateCompose` or not. Anything on screen can reach Claude that way.
- When the optional agent-desktop harness is in use, text handed to it travels in that child process's arguments and is visible to `ps` while it runs.
- A shortcut you run does whatever it was built to do, with the permissions you gave it in Shortcuts.
- NoHands downloads speech models (FluidAudio, from Hugging Face) and, if you choose a local model, Ollama and its models. Those come from their publishers and are not checked by NoHands beyond what those tools do (the Ollama app's code signature is checked before it is installed).
