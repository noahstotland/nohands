# Privacy

What NoHands reads on your Mac, what it keeps, what it sends and to whom, and how to turn each part off. Back to the [README](../README.md).

In short:

- Your voice is turned into text on your Mac. Audio never leaves it.
- Commands the built-in grammar knows (`open Safari`, `scroll down`, `click 4`) run on the Mac and send nothing.
- Anything else goes to a model as text. With `intentBackend` `local` that is only the local model, through Ollama on `127.0.0.1`. With Claude in use, the words of the request and what the request needs (the screen, what a skill read) go to Anthropic.
- NoHands keeps a few files in `~/.config/nohands/`, each readable only by you (mode 600). None of them is sent anywhere by itself.

Contents: [Permissions](#permissions) · [What NoHands reads](#what-nohands-reads) · [What is stored on the Mac](#what-is-stored-on-the-mac) · [What is sent](#what-is-sent) · [What is said aloud](#what-is-said-aloud) · [Turning things off](#turning-things-off) · [Limits](#limits)

## Permissions

macOS asks for each of these. Only the Microphone and Accessibility are needed to use NoHands. The Setup Assistant asks for those two, and offers Screen Recording. Every other one is asked for the first time a request needs it, never at setup.

| Permission | What uses it | When macOS asks | If you say no |
|---|---|---|---|
| Microphone | Hearing you | Setup Assistant (or at launch) | Nothing spoken works; the menu shows `Microphone denied` with an item that opens Settings. Typed requests still work |
| Accessibility | Clicking, typing and scrolling for you; reading what is on screen, an open Messages thread or Mail message, browser tabs and pages | Setup Assistant (or at launch) | NoHands can't act; the menu shows `Grant Accessibility…`, and a request says `allow NoHands in Accessibility: say open accessibility settings` |
| Screen Recording (optional) | Pictures of the screen for Claude tasks (`taskScreenshots`, `visionFallback`) and the agent harness's live view | Setup Assistant, or **Grant Screen Recording…** in the menu | Claude tasks run without pictures |
| Automation: System Events | `dark mode`, `light mode`, `toggle dark mode` | The first time you say one | `allow NoHands to control System Events: say open automation settings` |
| Automation: Messages | Sending a text (`messages.send`) | The first send | `allow NoHands to control Messages: say open automation settings` |
| Automation: Mail | Searching mail, making drafts and replies, sending a draft NoHands made | The first of these | `allow NoHands to control Mail: say open automation settings` |
| Automation: Notes | Making a note (`notes.create`) | The first note | `allow NoHands to control Notes: say open automation settings` |
| Contacts | Finding the person you name ("text Emily") | The first request that names a person | `allow NoHands to use Contacts: say open privacy settings`. A phone number or email address you say still works |
| Calendars (full access) | Reading, adding and moving events | The first calendar request | `allow NoHands to use Calendars: say open privacy settings` |
| Reminders (full access) | Reading, adding, changing and checking off reminders | The first reminders request | `allow NoHands to use Reminders: say open privacy settings` |
| Full Disk Access (optional) | Reading a Messages thread from the Messages database, only with `messagesDatabase` on (off by default) | Never: you turn it on in System Settings > Privacy & Security | `allow NoHands Full Disk Access: say open privacy settings`. With it off, threads are read from the open Messages window |

Running a shortcut, opening files, apps and sites, and reading or setting the clipboard need no permission. A shortcut may ask for its own the first time it runs. The command bar's key combination needs no permission: macOS hands NoHands that one combination and no other keystroke.

## What NoHands reads

Everything here is read on your Mac. Whether any of it is then sent is in [What is sent](#what-is-sent).

- **Your voice.** The microphone is turned into text on the Mac by an on-device speech model. Audio is held in memory only for the utterance being heard and is never written to disk (except by `nohands-cli record-corpus` and `enroll`, below). With `endOfTurnModel` on (the default) the first 4 seconds of each utterance also go, on the Mac, to a model that marks where you finished speaking; its own text is not used, kept or logged. With `acousticScoring` on, a short command's audio is also scored on the Mac against the phrases NoHands knows and, after `click` or `open`, against names: element titles from the last screen read (only while that read may still be reused), running and installed app names and your `vocabulary`. These are used only for this and not saved.
- **The screen.** Through Accessibility: the front app's name, window title, page address in a browser, and its controls: each one's role, title, state (checked, selected, expanded, disabled, focused) and the value of text fields, combo boxes, sliders and pop-up buttons (cut at 60 characters). An untitled control can carry the words of the nearest label before it. A password field's value is never read. In the agent harness, the text of the focused text area or field (a document, a message being written) is read too, up to 12,000 characters around the caret. Nothing is read while macOS secure input is on or a password field has focus. With agent-desktop as the harness, clipboard text, a full element value and notifications are read only after the model asked for them.
- **Screen notices.** While NoHands listens in command mode, and during tasks, it follows the Accessibility notifications of the app in front, one app at a time. It keeps each notice's app and time, in memory. In an agent-harness task it also keeps the kind of the last 64 notices ("a sheet opened"), in memory, to check a click. Before `show numbers` or `click <name>` reuses the last read, it checks the system's time since your last key press, click or scroll (never which key; there is no keyboard or mouse hook). To decide how long to wait after you speak, it keeps in memory the names of installed apps, and after a menu or tab command the front app's menu item names and the front browser window's tab titles. None of this is logged or sent.
- **Pictures.** With Claude tasks and Screen Recording allowed: a picture of the focused window on each task step, or in the agent harness a live stream of the display the focused window is on (about 10 frames a second, the newest 20 kept in memory). NoHands' own windows are left out. A frame taken while secure input is on or a password field has focus is never kept, and when either begins, every frame already held is dropped. Nothing is captured for grammar commands, dictation, the local model or while idle, and no picture is ever written to disk. While the stream runs, macOS shows its screen-recording indicator, and macOS 15 and later ask now and then whether NoHands may keep recording.
- **Contacts.** Only when a request names a person. Each contact's given name, family name, nickname, organisation, phone numbers and email addresses; no notes, postal addresses, birthdays or photos. Names are matched on the Mac by spelling and by sound. To check a name you said (plan P2), NoHands also uses your contacts' given names and nicknames, only if you already allowed Contacts (the speech path never asks for it), and keeps them in memory for a few minutes.
- **Messages.** A thread is read from the Messages window through Accessibility: up to 20 messages by default (50 at most), about 1,500 tokens, each message's sender, time and text. It reads only the thread open on screen, and only when it is the person you named. With `messagesDatabase` on, a thread you name by phone number or email is read instead from `~/Library/Messages/chat.db`, opened read-only and never written. Sending passes the address and the text you approved to Messages. Opening a conversation passes only the address.
- **Mail.** `mail.read_message` reads the message open in Mail through Accessibility, by the same rules as a thread, and only when it is the one you named. `mail.search` asks Mail for the sender, subject and date of up to 50 inbox messages matching your words and keeps the newest 10; message text is not read. Drafting reads the selected message's sender and subject to check it is the one you named. NoHands keeps the id, subject and addresses of drafts it made in memory until it quits, so it can send only those.
- **Calendar and Reminders.** Through EventKit. A list reads the events in the window you asked for from every calendar, or your open reminders: title, day, time and place (no notes, attendees or links), at most 25. To find the event or reminder you name, the titles and times of upcoming events (60 days ahead) or open reminders are matched on the Mac. New events go to your default calendar and new reminders to your default list, or the list you name. Nothing is ever deleted. Moving an event others are invited to makes your calendar server tell them the new time; NoHands says so first.
- **The clipboard, tabs and the page.** `clipboard.read`, `browser.tab_list` and `browser.page_text` read the clipboard's text, the front browser window's tab titles, or the visible text of the window in front (up to 12,000 characters). Clipboard content a password manager marks as concealed or transient (`org.nspasteboard.ConcealedType`, `org.nspasteboard.TransientType`) is never read. A password manager that does not mark its copies is not covered.
- **Files and shortcuts.** Opening a file by name asks Spotlight on your Mac. File names show only on screen while a list is open. To run a shortcut you name, NoHands lists your shortcuts with `/usr/bin/shortcuts list` and matches the name on the Mac, then runs that one; it does not read the shortcut's output.
- **App menus.** When an app has no pack and the registry has none for it, NoHands reads the app's menu titles to make one ([App packs](app-packs.md)).

## What is stored on the Mac

Everything NoHands writes is in `~/.config/nohands/`. The folder is mode 700 and each file mode 600 (only you can read it), written through a temporary file and renamed so it is never half written. A symlink in place of a file or folder is refused. No file holds audio, a picture, or a contact's phone number or address.

| File | What is in it | How to delete it |
|---|---|---|
| `config.json` | Your settings, and your Anthropic API key if you saved one. The menu writes it mode 600; when you change the model from the menu an existing file keeps its mode, and NoHands warns at launch if a file holding a key is readable by others | Delete the file: every setting goes back to its default |
| `command-log.json` | The last 50 commands: what you said (a typed request is marked as typed), each step's action, including text NoHands typed, and how it ended. A file's name or path is never kept (`open file` instead) | **Recent commands > Clear Log**. **Keep Command Log** off (or `commandLog` `false`) stops new entries |
| `corrections.json` | Only with `correctionLog` on (off by default). Up to 500 pairs: the words NoHands heard, the words you meant, how you corrected it and when. Typed requests and words added to a running task are never kept | `nohands-cli corrections clear`, or delete the file |
| `memory.json` | What you told NoHands to remember ("my boss is Dana Whitfield", "I prefer texts for Emily", "always sign my emails Noah"): names, relations, a handle label such as `work`, a service and a sign-off. Only your own words or answers are written, never a model's reply. Plain JSON you can read and edit | Say `forget that`, `forget my boss`, `forget everything about Emily` or `forget everything`, or delete the file |
| `routes.json` | Up to 50 finished tasks: your goal as you said it (cut to 300 characters), the site it ended on, and each step's intent and targets by name (a button's title, an app, a menu item, a web address without its query). Text the task typed or searched for, and your answers to its questions, are cut out. A route that can replay without the model also keeps window titles, element titles, menu paths and web addresses it checked. See [Tasks](tasks.md#multi-step-tasks) | Say `forget that route` or `forget all routes`, or quit NoHands and delete the file. `routeMemory` `false` stops new routes |
| `claude-usage.json` | Today's Claude totals: the date, number of calls, token counts and the estimated dollars. No words, requests, replies or app names. Starts again at midnight | Delete the file to reset today's count |
| `voiceprint.json` | Only after **Enroll My Voice…**: 192 numbers from an on-device speaker model, a phrase count, a version and the model's name. No audio and no words | **Delete Voice Print** in the menu, `nohands-cli enroll --delete`, or delete the file |
| `packs/<id>/pack.json` | Each pack you installed (or that was installed for an app with none), and a `disabled` marker for a pack you turned off | **Packs** menu or `nohands-cli pack remove <id>` |
| `auto-packs.json` | Which apps the registry had no pack for, with the date, and the ids of packs you removed (so they are not installed again) | Delete the file |
| `registry-state.json` | The pack registry's address and the newest list number accepted, so an older list can't be replayed | Delete the file |
| `bench-sinks.json` | Read only. You write it for `nohands-cli task-bench` (your own address and scratch calendar, list and folder names) | Delete the file |

Also on the Mac, outside that folder:

- **Models.** The speech, voice-activity, end-of-turn, voice print and scoring models are downloaded once into `~/Library/Application Support/FluidAudio/Models`. The local model lives in Ollama's own folder. NoHands never deletes either.
- **macOS settings.** Whether setup was finished and where the menu bar icon sits, in NoHands' macOS defaults (`dev.nohands.app`).
- **The system log.** NoHands writes its log lines to the macOS unified log. Your words, typed requests, page text, contact names, spoken lines and error details are marked private, so macOS hides them unless private logging is turned on. Counts and timings are public. When NoHands is run from a terminal, the same lines are also printed there in full.
- **Developer tools.** `nohands-cli thread-dump` writes the open conversation's text to a file you name (mode 600). `nohands-cli record-corpus` saves your voice reading test phrases as WAV files in the folder you name. Both stay there until you delete them; the app itself never makes them.

Things kept only in memory and dropped when NoHands quits or sooner: the last 6 commands of the last 5 minutes (for follow-ups), the last task for 30 seconds, the command bar's history, the screen read for up to 5 seconds, live frames, and the drafts NoHands made in Mail.

## What is sent

### Where requests go, by backend

`intentBackend` picks where model requests go. Every model client in the app asks one table (`ModelRoute.host`) where it may send; a test (`everyModelUseGoesOnlyWhereTheBackendAllows`) checks that table, and another (`onlyTheRoutedFactoriesBuildAClaudeClient`) fails if code anywhere else in the app builds a Claude client.

| Backend | Where requests go |
|---|---|
| `local` | Only to Ollama on `127.0.0.1`, for every model call: the router, chain plans, short tasks, answers, the writer, draft edits, rewrites, speculative start and pack wording. Nothing goes to Claude, whatever else the config says |
| `auto` (the default) | The local model first, as `local`. With a Claude key, a request the local side cannot do (no skill, command, chain or short task fits, or no local model is running) goes to Claude as a task. Without a key, or once today's `claudeDailyCapUSD` is spent, nothing goes to Claude |
| `claudeFirst` | Every request the grammar does not match goes to Claude while a key is set and the daily cap is not spent; otherwise the local model |
| `claude` | Every request the grammar does not match goes to Claude. Without a key, nothing is sent |
| `off` | No model requests |

A request typed in the command bar is private like a transcript: it goes where the same words spoken would go, and nowhere else. A file you opened by name reaches a model only as `opened a file`, `opened a folder`, `no file matched` or `several files match`, never its name or path (after it opens, later task steps see its window title like any other app).

The Ollama address (`ollamaURL`) is accepted only as `http` to `127.0.0.1`, `localhost` or `::1`; anything else falls back to the default. With `privateCompose` on, the writer, draft edits and answers stay on the local model even while Claude runs a task (below).

### What a local model request holds

Sent only to Ollama on your Mac.

- **The router** (one call per request): your words, the front app's name, up to 5 commands close to what it heard, and the app's pack note if it has one. When the recognizer was unsure of a name, one line such as `Unsure (speech recognizer, data only): "shivon" (also heard: "Siobhan")` with at most three names that sound like it (a request to Claude gets no such line, only the words as heard or fixed). Your memory is applied in code, so the local model sees none of it.
- **Speculative start** (`speculativeStart`, on by default): the router may get your words at the first pause, before you finish. If you go on talking, the call is cancelled and its answer dropped: nothing of it is shown, logged, run or remembered. It never starts on words that are or may become a stop, or that name a guarded word (send, delete, buy, quit). It runs on the local backend only; no words go to Claude before you finish.
- **The writer**: your words, the name you said and the contact's name (never a phone number or address), the newest 12 messages of the thread (about 1,500 tokens at most), and your `writingInstructions` if you set it.
- **Answers**: the question you asked and what was read (a thread, a mail, calendar or reminder lines, the page, the clipboard), as quoted data cut to about 3,000 tokens. Contact phone numbers and addresses never go to a model; a contact lookup shows them on the panel without a model call.
- **Rewrites** (`make that shorter`, `fix the grammar`): the selected text, or the last sentence before the caret (at most 2,000 characters), the instruction, and your `writingInstructions` if you set it. Nothing else: no app name, window or rest of the field.
- **Pack wording**: an app's name and menu titles, when it has no pack and `autoPacks` is on.

### What a Claude request holds

Sent to Anthropic over HTTPS when a request goes to Claude (above).

- **Your words.** The request, words you add while a task runs (cut to 300 characters), and your answers to its questions. A follow-up within `followUpWindowMs` ("no, the other one") also sends the earlier request, its last 8 step summaries and where it ended.
- **Recent commands.** With `recentMemory` on, the last 6 commands of the last 5 minutes: what you said, each action's kind and target (a button's title, a key, an app, a site), how it ended, the app in front and up to 4 browser tab titles that opened after it. A command that typed, searched for or found text sends only its length. Dictated text is never kept.
- **The screen, on every task step.** The window title, the page address, the element list described in [What NoHands reads](#what-nohands-reads), a `Media:` line (`playing`, `paused` or `none`), and in the agent harness the focused text (sent once, then only edits). The model's own step summaries can repeat what it saw. Text typed or searched for in earlier steps goes only as its length.
- **Pictures**, with `taskScreenshots` on (the default) and Screen Recording allowed: in the classic harness a JPEG of the focused window (at most 1,024 px on its long side); in the agent harness the newest frame of the display (1,288 px), plus up to three crops of earlier frames that showed something gone by the next turn, such as a notification ("earlier moments"). Each request carries the whole conversation, so earlier pictures are sent again on every turn. A picture can show anything on screen, including messages and other apps' windows. With the classic loop and `visionFallback` on, pictures go only on the steps described in [Tasks](tasks.md#multi-step-tasks).
- **What skills read.** Contact names (never phone numbers or addresses), thread messages, mail, calendar and reminder lines, tab titles, page text, field text and the clipboard, as quoted data marked as not instructions.
- **Your memory.** One short line per entry ("my boss" is the contact "Dana Whitfield") in the first message of a task, marked as data.
- **Context.** The app's pack note, routes that match the goal (their steps, not the file), and in the agent harness today's date, time and time zone.
- **Rewrites and draft edits** send what the local ones send (above).
- **Your `writingInstructions`** (if you set it) goes with every message Claude writes for you, every draft edit and every rewrite it makes, and with no other request.
- **Early start** (`earlyStart`, on): while you are still speaking a request that can only be a task, NoHands reads the screen on the Mac and may send Claude one warm-up request holding only the fixed system prompt, the tool list and the word `warm-up`: none of your words, no screen, no picture. What it read goes only as the task's first step, if it becomes one.

**`privateCompose`** (off by default) keeps what skills read on the Mac while Claude runs a task. Threads, mail, contact names, calendar and reminder lines, tab titles, page text, the clipboard and your memory lines are left out of the request; Claude gets one line saying something was read and kept on the Mac. A message written from them is written by the local model and shown on the draft card; a question about them is answered by the local model; edits on the draft card stay local. It does not cover the screen: the element list, the focused text and the pictures are still sent, so a thread open on screen can still reach Claude that way. Without a local model, such a message ends with one line and nothing is sent.

### Other network use

Ordinary commands never touch the network. These are the only other times NoHands goes online:

- **Model downloads.** The speech model and the voice-activity and end-of-turn models download once from Hugging Face at first launch; the voice print model (28 MB) on first enrollment and the scoring model (about 100 MB) when `acousticScoring` is on. The local model is pulled by Ollama on your Mac, which downloads it from Ollama's registry. The Setup Assistant's **Download and Set Up** button may also download the Ollama app from `ollama.com`.
- **The Claude key check.** **Check Claude connection** in the menu, **Check and Save** in the Setup Assistant and `nohands-cli claude-check` send one small request, only when you click or run them.
- **Packs.** When an app with no pack comes to the front (`autoPacks`, on by default), NoHands fetches the registry's list at most once a day and, when it has a pack for that app, the pack file. Also when you open **Packs > Browse…**, check for pack updates, or run `nohands-cli pack search`, `install` or `update`. Each request is a plain GET with a fixed `User-Agent` (`NoHands-packs/1`) and `Accept` header (macOS may add `Accept-Encoding` and your preferred languages). It carries no words, config, installed-pack list, version or identifier, and keeps no cookies. The list request does not say which app is in front; downloading a pack file does tell the host which pack you got. The default registry is on GitHub Pages, so GitHub sees your IP address and when you asked. Installed packs work with the network off.
- **Pack sharing.** Only with `submitPacks` on (off by default, **Share Packs I Make** in the Packs menu): a pack NoHands made goes, through the GitHub CLI you are logged in to, as a public pull request to `noahstotland/nohands-packs`. It shows your GitHub login and that you use the app.

NoHands has no update check, analytics or crash reporting.

## What is said aloud

Spoken lines use the Mac's own voices; nothing is sent anywhere to speak them. Anyone in the room can hear them.

- **`speakFeedback`** (off by default): at `outcomes` a task's finish line; if the task read the clipboard, a field, the page or notifications, or it is a rewrite, only `Done.`, `Stuck.` or `Failed.`. At `all` also the text of such lines and questions, cut at 300 characters. A finish line is the model's own summary, so it can repeat text it saw on screen.
- **`speakAnswers`** (off by default) reads answers aloud, which can hold what a thread or mail said, and every question NoHands waits on, which can name your contacts.
- **`readDrafts`** (off by default) reads the draft card's message aloud before it is sent.

Nothing is spoken in dictation, asleep or paused. Each spoken line goes to the system log as its kind and length, its words only under the private marker. What NoHands hears of its own voice is dropped before anything acts on it, except a stop phrase.

## Turning things off

| To stop | Set |
|---|---|
| Anything going to Claude | `intentBackend` `local` (or **Model > Local**) |
| Private reads and memory going to Claude in a task | `privateCompose` `true` |
| Pictures of the screen going to Claude | `taskScreenshots` `false` (and leave `visionFallback` off) |
| Words reaching the local model before you finish | `speculativeStart` `false` |
| The warm-up request and early screen read | `earlyStart` `false` |
| Recent commands going with a request | `recentMemory` `false` |
| Follow-ups carrying the last task | `followUpWindowMs` `0` |
| Saving routes | `routeMemory` `false` |
| The command log | **Keep Command Log** off, or `commandLog` `false` |
| The corrections log | `correctionLog` `false` (the default) |
| Reading Messages from `chat.db` | `messagesDatabase` `false` (the default) |
| Pack downloads when an app comes to the front | `autoPacks` `false` |
| Sharing packs you make | `submitPacks` `false` (the default) |
| Spoken answers, questions and drafts | `speakFeedback` `off`, `speakAnswers` and `readDrafts` `false` (the defaults) |
| A permission | System Settings > Privacy & Security, or say `open privacy settings` or `open automation settings` |

Every key is in [Configuration](configuration.md).

## Limits

- **There is no wake-word model.** Without an enrolled voice, everything the microphone hears is acted on. `attentionWord` makes command mode ignore speech that doesn't start with it. Other people, a phone on speaker or loud playback can still be acted on or, in dictation, typed. Say "go to sleep" before leaving the desk or during calls; only "wake up" is honored while asleep.
- **A voice print is a filter, not a lock.** With a print, speech that does not match is ignored (shown as `another voice ignored`, without its words) except a stop phrase. A similar voice or a recording of you can still pass, and a check that cannot run lets the speech through.
- **What a model sees, it can repeat.** A route's step wording and a task's finish line are the model's own sentences, so they can paraphrase things you said or saw. An answer can repeat what a message said.
- **Text given to agent-desktop.** With the optional agent-desktop harness, text handed to it (`set_value`, `type_into`, `clipboard_set`) is visible to `ps` while it runs.
- **Shortcuts run with their own permissions.** What a shortcut does with your data is up to the shortcut.
- **Sent messages are sent.** Messages and Mail send what you approved like anything you type. NoHands keeps no copy beyond the result line (`sent to <address>`).
