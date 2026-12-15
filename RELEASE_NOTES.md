# Release notes

## 2026-12-15 Close complete commands sooner: pack commands, optional arguments, an end-of-utterance model (NH-228) (#230)

Merged 2026-12-15 10:43 UTC.

NoHands acts sooner on many commands: an app's own commands ("reply all", "new folder", "command palette"), "open youtube", and commands a number may follow ("volume up", "right click", "zoom in") no longer wait a full second of silence, and "volume up … five" still runs once with the number. A new end-of-utterance model (about 215 MB, downloaded on first launch) hears when you have finished a request and sends it sooner; set `endOfTurnModel` to `false` to wait by silence only.

## 2026-12-15 Fix the flaky pipeline test and the review leftovers (NH-231) (#232)

Merged 2026-12-15 09:16 UTC.

A near miss of "stop" said while a task runs is no longer run as a new request when the task happens to end just before NoHands gets to it, and one stop shows one row. A task can no longer minimize or maximize a window unless your request says so (minimize or hide; zoom, maximize or full screen).

## 2026-12-15 use the audio to choose between commands and on-screen names (NH-219) (#226)

Merged 2026-12-15 08:37 UTC.

New setting `acousticScoring` (off by default). When on, NoHands re-checks a short command it didn't catch exactly against the audio. That can recover a misheard command, such as "Last channel." heard for "last tab", or an on-screen name after "click". It downloads a 99 MB model once, and everything stays on your Mac.

## 2026-12-15 Start tasks early, steer and pause them by voice, wire near-miss stops (NH-227) (#229)

Merged 2026-12-15 07:44 UTC.

While you are still saying a longer request, NoHands now reads the screen and warms up Claude so the first step comes sooner. With Claude you can add to or correct a running task by voice ("also…", "no, the other one"), and taking over the mouse or keyboard pauses the task until you say "continue". Stop phrases that are heard slightly wrong ("aboard") now stop a running task, a stop never waits on the voice check of something said before it, and a "don't send" (or delete, close…) later in a request takes back an earlier one, so NoHands asks first.

## 2026-12-15 Close commands on known targets; restore fast text deletions; wire the short hold (NH-218) (#224)

Merged 2026-12-15 06:45 UTC.

NoHands acts sooner on commands that name something it can see or knows about ("click save", "open notes", "menu bookmark this tab", "switch to the youtube tab"): it no longer waits a full second of silence when the name can only mean one thing. "Backspace", "delete that" and "delete the last sentence" are quick again in command mode. When you take over during a macro, NoHands now says you took over.

## 2026-12-15 Apply the press check to labelled window buttons and click fallbacks (NH-222) (#225)

Merged 2026-12-15 06:32 UTC.

During a task, NoHands no longer lets the model close, minimize or zoom a window, or close a tab, unless you asked for it. This now holds however the button is pressed: by its number, by name, through agent-desktop, or when filling or checking a field falls back to a click. A saved route now only reuses your words in a web address on the site you started on, a known search site, or the well-known site you named.

## 2026-12-15 Only act on the enrolled voice; drop the app's own speech by sound (NH-220) (#223)

Merged 2026-12-15 06:32 UTC.

You can now enroll your voice (**Enroll My Voice…** in the menu, or `nohands-cli enroll`) so NoHands acts only on you: other people, calls and videos are ignored, and so is NoHands' own spoken feedback. `stop` still works from any voice. Nothing changes until you enroll, and **Delete Voice Print** turns it off.

## 2026-12-15 Close the guard gaps for model steps: point clicks, quoted screen text, per-call checks (NH-217) (#221)

Merged 2026-12-15 05:44 UTC.

During a task, a click by screen point on a window's close, minimize or zoom button or a tab's close box now needs the request to ask for it, and a click on a button such as Send waits for your yes, as a click on it by name does. A click at a point where nothing can be read is refused unless the request says close, and then it waits for your yes. Text from the screen can no longer pass for the prompt's own structure, and with agent-desktop no screenshot is taken while a password field has focus.

## 2026-12-15 match inflected verbs, compounds and near-miss stops; never a hesitation (NH-214) (#216)

Merged 2026-12-15 05:17 UTC.

NoHands understands more of what the recognizer writes for a command: a verb in the past tense ("dragged 5 to 12", "skipped ahead 30 seconds"), a compound split in two ("clear scroll back" in Terminal), and a dropped "h" ("select hall"). A lone "hmm" no longer presses the Home key.

## 2026-12-15 act on speech sooner: partial transcripts, endpoint by command, instant stop (NH-205) (#211)

Merged 2026-12-15 05:14 UTC.

NoHands acts sooner on short commands that are easy to undo, such as scrolling, showing numbers or switching mode: it now waits about 200 ms of silence instead of about half a second. While a task runs, saying "stop" stops it as you finish the word. Commands that close or delete things now wait the full pause, so you can still go on speaking.

## 2026-12-15 Replay a task done before without the model, checking each step (NH-213) (#215)

Merged 2026-12-15 05:07 UTC.

When you ask NoHands for a task it has finished before, even with a different search term, it now does the steps itself without asking the model, checking the screen after each one and handing back to the model if anything looks different. `"routeReplay": false` turns it off.

## 2026-12-15 guard keyboard shortcuts that send or delete in task steps (NH-210) (#212)

Merged 2026-12-15 04:54 UTC.

When a task step tries a shortcut that sends or deletes (command-Return, command-shift-D in Mail, command-Delete in Finder, a Return in a chat box and the like), NoHands now asks you to say yes first, unless your request said "send" or "delete". Nothing to set up.

## 2026-12-15 match spoken commands despite recognition errors (NH-191) (#202)

Merged 2026-12-15 04:23 UTC.

Commands work when the recognizer writes them a little differently: "Right-click.", "Command-S", "um, click save", "click on save", "click number five", and one-sound slips like "next tap" or "scrolled own" now run the command instead of going to the model, while anything that closes, quits, deletes, sends or presses Return still needs the exact words. "Stop doing that", "just stop" and "no no no" stop a task, and a lone "click" acts after 600 ms instead of 1.5 s.

## 2026-12-15 Run Claude tasks as one conversation with tools, screenshots and streaming (NH-206) (#209)

Merged 2026-12-15 04:15 UTC.

Claude tasks now run as one continuous conversation and start acting while the reply is still streaming. **Screenshots are now on by default:** with Claude, each task step sends a picture of the focused window (never while a password field is active); before, pictures went only with `visionFallback`, which is off by default. Set `"taskScreenshots": false` to stop pictures and refuse point clicks (a close box clicked by point is otherwise stopped only by the prompt), or `"taskLoop": "classic"` for the old loop.

## 2026-12-15 show numbers and click by name answer from the kept read (NH-204) (#208)

Merged 2026-12-15 03:49 UTC.

Saying `show numbers` or `click <name>` again within a few seconds, while the app reported no change, now answers at once instead of reading the whole screen again. Anything that may have changed the screen makes the next command read again, as before.

## 2026-12-15 task benchmark: 53 safe scenarios scored for success, false done, time per phase and cost (NH-203) (#207)

Merged 2026-12-15 03:48 UTC.

There is a new task benchmark: `nohands-cli task-bench --away` runs 53 safe everyday tasks and reports how often they succeed, how often the model wrongly says it is done, how long each phase takes and what it costs, and `--compare` shows the difference between two runs. It takes over the screen, so run it when you are away; touching the keyboard or mouse stops it.

## 2026-12-15 settle the screen from Accessibility notifications instead of polling (NH-200) (#201)

Merged 2026-12-15 03:14 UTC.

Task steps should move on faster: after each action NoHands now waits for the app to stop reporting changes (150 ms of quiet, `settleQuietMs`) instead of re-reading the whole screen until it stops changing, and an action that changes nothing is read again after 300 ms. Apps that report nothing keep the old wait; set `"settleQuietMs": 0` to use the old wait everywhere.

## 2026-12-15 Task loop: remember actions, confirm done, survive errors (NH-194) (#199)

Merged 2026-12-15 03:06 UTC.

Tasks now get a second look before they end: when the model says it's done right after acting, NoHands checks the screen again and asks once more. Set `"confirmDone": false` to skip that check. A brief network or rate-limit error is retried instead of ending the task, a garbled model reply is asked again instead of half-running, and a task that flips between two actions now stops.

## 2026-12-15 speech benchmark that scores accuracy, false triggers and latency (NH-192) (#198)

Merged 2026-12-15 03:02 UTC.

New `nohands-cli speech-bench` measures how often NoHands hears commands right, how often ordinary speech triggers a command, and how long it takes, on a generated corpus of 470 clips (`scripts/make-speech-corpus.sh`). You can also score your own voice with `nohands-cli record-corpus`.

## 2026-12-15 synthesized input follows the keyboard layout, the focus and the user (NH-195) (#197)

Merged 2026-12-15 02:57 UTC.

Shortcuts now work on non-US keyboard layouts such as AZERTY and Dvorak. If you touch the keyboard, mouse or trackpad while a task runs, NoHands stops the task and its row shows `you took over` (turn this off with `stopOnUserInput`). Typing stops if another app comes to the front, a click on a number or named element checks the element is still there and uncovered, and the pointer glides visibly to clicks.

## 2026-12-15 read the screen completely: batched reads, Electron apps, states, untitled controls (NH-193) (#196)

Merged 2026-12-15 02:38 UTC.

NoHands now sees more of the screen. Electron apps such as Slack, VS Code and Notion get numbers and clicks like a browser page. Untitled buttons are listed, and tasks see which boxes are checked, which controls are disabled and what each text field holds (never a password). A task is told when the screen list was cut.

## 2026-12-15 run the tests without Xcode; move the last XCTest files to Swift Testing (NH-189) (#190)

Merged 2026-12-15 01:56 UTC.

none

## 2026-11-25 measure the Claude tiers on the intent fixtures; eval --model/--effort and p50/p95 (NH-39) (#187)

Merged 2026-11-25 01:46 UTC.

`nohands-cli eval` can now score a specific Claude model and effort (`--model`, `--effort`) and prints p50 and p95 latency. Measured on the intent fixtures, Haiku at `low` passes 73% to 81%, Sonnet 85% to 92% and Opus 88% to 92%; the default stays Haiku at `low`.

## 2026-11-24 ignore the closed Apple menu agent-desktop reports as an open menu (NH-185) (#188)

Merged 2026-11-24 15:16 UTC.

NoHands tasks in Chrome and other apps no longer waste steps pressing Escape to close an Apple menu that was never open.

## 2026-11-24 Slack voice commands (NH-81) (#141)

Merged 2026-11-24 15:05 UTC.

In Slack you can now say "threads", "next unread", "start huddle" and more. "jump to design team" opens the quick switcher with the name typed; say "enter" to go. "send" asks first, then presses Return in Slack.

## 2026-11-24 task log names the harness; live harness verification (NH-4) (#186)

Merged 2026-11-24 02:04 UTC.

`nohands-cli task` now prints which desktop harness it used, `harness: agent-desktop` or `harness: native (fallback: …)`, after the first step. The harness was run for real on TextEdit and Chrome, and a TextEdit task saved a file through it.

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-24 close the gaps in the irreversible-step confirm (NH-154) (#184)

Merged 2026-11-24 00:20 UTC.

Stricter confirm for risky task steps: NoHands now also asks before a task presses Send, Delete, Pay and similar buttons reached by pointer, grid cell, drag or the Space key, re-reads the screen after your yes, and refuses a press that landed on such a button the task never named.

Context size: pass skipped (not collective-wisdom)

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-23 apply quit, close and Apple menu guards to menu bar click_in (NH-155) (#183)

Merged 2026-11-23 23:26 UTC.

A model step that clicks the menu bar by name can no longer press Quit, Close, Shut Down or other Apple menu items unless you asked for it.

## 2026-11-23 make the timing tests reliable in a parallel run (NH-153) (#181)

Merged 2026-11-23 23:26 UTC.

Test-only change: the parallel `swift test` run no longer fails random timing tests. Nothing changes for users of the app.

Context size: pass skipped (no skill, role doc or agent file changed)

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-23 clear and off switch for the command log, saturating token sums (NH-156) (#182)

Merged 2026-11-23 23:25 UTC.

You can now clear the command log and turn it off from the Recent commands menu (or with `commandLog` set to `false` in config.json); turning it off keeps existing entries until you clear them. A very large token count can no longer crash the app.

Context size: pass skipped (not collective-wisdom)

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-23 remove the never-written droppedJobs from VoicePipeline (NH-157) (#180)

Merged 2026-11-23 23:19 UTC.

No visible change: dead code removed from the voice pipeline.

## 2026-11-23 point agent docs at docs/ pages instead of the README (NH-148) (#178)

Merged 2026-11-23 23:05 UTC.

Agent docs now send readers to `docs/voice-commands.md`, `docs/cli.md` and `docs/configuration.md` instead of the README. Nothing to do.

## 2026-11-23 set up the agent team (#179)

Merged 2026-11-23 22:55 UTC.

Agent-team config refreshed for the latest collective-wisdom; no app change.

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-16 reject control characters in a vocabulary say and cap spellings per entry (NH-152) (#177)

Merged 2026-11-16 23:36 UTC.

A vocabulary entry whose `say` contains a newline, tab or other control character is now skipped (and counted in the launch log) rather than typed as a key press. Each `hear` list keeps at most its first 10 spellings. Nothing to do unless your config relies on either.

## 2026-11-16 list every built-in pack id in the pack and CLI docs (NH-151) (#176)

Merged 2026-11-16 23:36 UTC.

The CLI and pack docs now list every built-in pack id: `terminal`, `vs-code`, `mail`, `messages`, `safari`, `finder` and `chrome`.

## 2026-11-16 ask for a spoken yes before irreversible fixed phrases (NH-149) (#175)

Merged 2026-11-16 23:29 UTC.

Mail "send message", "delete message", Messages "delete conversation", Finder "move to trash", Chrome "delete browsing data" and "empty trash" now ask first: say "yes", "confirm" or "do it" within 30 seconds, or the phrase is dropped. Mail also accepts a bare "send". Pack authors can mark any phrase with `"confirm": true`, and phrases that send or delete are always marked.

## 2026-11-16 add the eval row to the CLI docs table (NH-158) (#174)

Merged 2026-11-16 20:42 UTC.

`docs/cli.md` now lists `nohands-cli eval`, which scores the configured backend on a fixture file.

Context size: pass skipped (not collective-wisdom)

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-16 exact pack menu steps, negated quit/close and lookalike titles (NH-150) (#173)

Merged 2026-11-16 20:30 UTC.

Packs you install now press a menu item only when its title matches exactly, so a short title can no longer press a longer one. Saying "don't quit Safari" no longer lets a task quit it. Menu items disguised with lookalike letters are ignored.

## 2026-11-16 dark mode and Do Not Disturb by voice (NH-163) (#172)

Merged 2026-11-16 20:29 UTC.

Say `dark mode`, `light mode` or `toggle dark mode` to change the Mac's appearance. The first time, macOS asks to let NoHands control System Events; allow it and say the phrase again. `do not disturb on` and `do not disturb off` run two Shortcuts you make once, named `NoHands Do Not Disturb On` and `NoHands Do Not Disturb Off` (steps in the voice command docs).

## 2026-11-16 Chrome voice commands: windows, tabs, bookmarks, history and more (NH-74) (#171)

Merged 2026-11-16 20:28 UTC.

In Chrome you can now say `new window`, `new incognito window`, `reopen closed tab`, `bookmark this page`, `show history`, `downloads`, `developer tools`, `address bar` and dozens more, with or without "open" in front. `open settings` opens Chrome's settings while Chrome is in front, and browsing data is `delete browsing data`.

Context size: pass skipped (not collective-wisdom)

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-16 Finder voice commands (NH-78) (#169)

Merged 2026-11-16 20:25 UTC.

In Finder you can now say `new folder`, `go to downloads`, `list view`, `get info`, `rename`, `move to trash`, `put back`, `show hidden files` and more; see the Finder rows in the voice command list. `open the downloads folder` still opens a folder as before, and moving to the Trash is undone with `undo`.

Context size: pass skipped (not collective-wisdom)

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-16 Safari voice commands (NH-77) (#170)

Merged 2026-11-16 20:17 UTC.

In Safari you can now say "new private window", "reopen closed tab", "address bar", "bookmark this page", "add to reading list", "show reading list", "show history", "show downloads", "tab overview", "reader", "view source" and more. Tab, reload, back, forward, find and zoom phrases work in Safari as before.

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-16 pack marketplace, browse, install and update packs from a registry (NH-85) (#168)

Merged 2026-11-16 19:54 UTC.

You can now browse and install app packs from a registry, and update them, from the Packs menu or with `nohands-cli pack search|install|update`. Nothing is fetched unless you ask, installed packs work with the network off, and no registry is set up by default yet (set `packRegistryURL` and `packRegistryKey` in `config.json`).

## 2026-11-16 spoken feedback (NH-60) (#167)

Merged 2026-11-16 18:55 UTC.

NoHands can now speak how a task ended ("Done: open the menu", "Stuck: no Raptors game listed"). Choose Speak Feedback in the menu or say "spoken feedback on"; it is off until you do. "All" also speaks questions and what it read, and "stop" cuts it off.

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-16 pack new drafts an app pack from the menu bar (NH-98) (#166)

Merged 2026-11-16 18:38 UTC.

`nohands-cli pack new` writes a starter pack file from the menus of the app in front, for you to edit and install with `pack add`. Items NoHands already handles, irreversible items and anything the pack checker rejects are left out and listed.

## 2026-11-16 pointer and page grammar: drag, page edges, zoom, centre (NH-59) (#164)

Merged 2026-11-16 18:18 UTC.

You can now say "drag 5 to 12", "click 12 and hold", "top of page", "zoom in", "actual size" and "move to center". Saying "stop" now also lets go of a mouse button you were holding.

## 2026-11-16 open files, folders and recent documents by voice (NH-58) (#165)

Merged 2026-11-16 18:16 UTC.

You can now say "open the downloads folder", "open the budget spreadsheet" or "open my last Keynote". If several files match, NoHands lists up to six and you say the number. Apps, scripts and hidden or library files never open this way.

## 2026-11-16 rewrite the selection with the model (NH-55) (#160)

Merged 2026-11-16 16:38 UTC.

You can now say "make that shorter", "fix the grammar" or "translate that to French" to have Claude (or your local model) rewrite the selected text in place; "undo" brings the original back. The selected text is sent to the model when you do.

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-16 system controls by voice (NH-52) (#161)

Merged 2026-11-16 16:34 UTC.

Say `lock screen`, `screenshot`, `mission control`, `next space`, `open settings for bluetooth` and similar to do Mac chores by voice. `empty trash` uses Finder's own confirm: say `enter` or `escape`.

Context size: pass skipped (not collective-wisdom)

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-16 remember routes that worked (NH-46) (#162)

Merged 2026-11-16 16:28 UTC.

NoHands now remembers how a finished task went and offers those steps to the model the next time you say a similar goal. They are kept in `~/.config/nohands/routes.json` (only you can read it). Say "forget that route" or "forget all routes" to clear them, or set `routeMemory` to `false` to turn it off.

## 2026-11-16 voice macros (NH-57) (#159)

Merged 2026-11-16 15:39 UTC.

You can now name a sequence in `~/.config/nohands/config.json` under `macros` (for example `"night game": ["open chrome", "go to streameast.app", "find raptors", "click"]`) and say the name to run it. A failed step or a stop ends it, and the row says which step.

## 2026-11-16 Messages voice commands (NH-82) (#143)

Merged 2026-11-16 14:53 UTC.

In Messages you can now say "new message", "next conversation", "search", "show details", "mark as unread", "emoji", "tapback", "close window" and "delete conversation". Nothing changes in other apps.

## 2026-11-16 harness minors from the PR #2 review (NH-7) (#147)

Merged 2026-11-16 14:36 UTC.

Dragging to a point left of or above the main display now works with the agent-desktop backend, and saying "stop" during a traced task closes the trace session.

## 2026-11-16 follow-up commands that refer to the last task (NH-48) (#146)

Merged 2026-11-16 14:29 UTC.

Say "no, the other one", "the next one" or "also mute it" within 30 seconds of a task and NoHands continues that task instead of starting over. Set `followUpWindowMs` to `0` in the config to turn it off.

Context size: pass skipped (not collective-wisdom)

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-16 custom vocabulary for misheard words (NH-56) (#145)

Merged 2026-11-16 14:25 UTC.

Add a `vocabulary` list to `config.json` to fix words NoHands mishears: `{"hear": "raptures", "say": "Raptors"}`. Every command and dictation then uses your spelling. Restart NoHands after editing the file.

## 2026-11-16 Mail voice commands (NH-79) (#140)

Merged 2026-11-16 14:24 UTC.

In Mail you can now say "new message", "reply", "reply all", "forward", "send message", "archive", "delete message", "next message" and more. "Send" needs two words so a stray word cannot send a draft; "undo send" takes it back during Mail's undo delay.

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-16 installable app packs (NH-80) (#142)

Merged 2026-11-16 13:38 UTC.

You can add voice commands for more apps by installing a pack file with `nohands-cli pack add <file>`, no new build needed. NoHands shows what the pack does and asks before installing; packs only act in their own apps and can't type text, click, or touch "stop". Turn packs off or remove them from the new Packs menu.

## 2026-11-16 VS Code voice commands (NH-83) (#144)

Merged 2026-11-16 13:33 UTC.

Say `command palette`, `go to definition`, `toggle terminal`, `step over` and many more while VS Code is in front. They only work in VS Code and need its default keybindings.

## 2026-11-16 short README, reference pages and refreshed contributing guide (NH-119) (#139)

Merged 2026-11-16 00:44 UTC.

The README is now a short guide to installing and trying NoHands. The full voice command list, CLI tools, config keys and privacy details are on pages under `docs/`.

## 2026-11-16 cut the repo docs to a fraction of their length (NH-99) (#135)

Merged 2026-11-16 00:28 UTC.

The repo docs are about 57% shorter. Nothing changes for users of the app.

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-16 text editing by voice (NH-54) (#136)

Merged 2026-11-16 00:23 UTC.

You can now edit text by voice: say "select the last sentence", "delete meeting", "replace meeting with call", "go to the end of the line" or "uppercase that" in any text field, in command or dictation mode. "delete line" now deletes the whole line.

## 2026-11-15 media controls by voice (NH-51) (#137)

Merged 2026-11-15 20:47 UTC.

You can now say "pause", "play", "next track", "skip ahead 30 seconds", "mute", "volume up", "volume 30 percent", "full screen video" and "exit full screen" to control video and music without touching anything. On YouTube, play, pause, next, skip and full screen use the player's keys; elsewhere play, pause and next use the Mac's media keys and full screen uses the window's. Volume and mute set the Mac's output volume anywhere. Skip works on YouTube only.

## 2026-11-15 Terminal voice commands (NH-84) (#138)

Merged 2026-11-15 20:38 UTC.

In Terminal you can now say "new window", "clear", "clear scrollback", "scroll to top", "split pane", "bigger font" and "interrupt" (control-C). They work only while Terminal is in front.

## 2026-11-15 log Claude token usage and show a session total in the menu (NH-112) (#134)

Merged 2026-11-15 19:58 UTC.

The menu now shows how many tokens Claude has used this session (calls, input, cached and output), and each Claude call logs its output tokens. Nothing to do; it resets when you restart NoHands.

## 2026-11-15 command log and View Logs window (NH-111) (#132)

Merged 2026-11-15 19:48 UTC.

NoHands now remembers your last 50 commands. Open "View Logs…" from the menu bar to see each one step by step, with how long each step took and, for Claude commands, the tokens used. The log stays on this Mac.

## 2026-11-15 browser tabs by name and number (NH-53) (#133)

Merged 2026-11-15 19:30 UTC.

You can now say "tab 3", "last tab", "switch to the YouTube tab", "close the other tabs" and "list tabs" in a browser.

## 2026-11-15 green checkmark by the Claude status when Claude works (NH-109) (#131)

Merged 2026-11-15 19:12 UTC.

After "Check Claude connection" succeeds, the menu shows a green checkmark by "Claude: connected at HH:mm".

## 2026-11-15 per-app voice commands, packs and menu items by name (NH-76) (#129)

Merged 2026-11-15 18:51 UTC.

Say `menu <name>` in any app (for example `menu bookmark this tab`) to run that menu command without opening the menu. "open a new tab" now works like "new tab". Apps can now bring their own phrases; none ship yet.

Context size: pass skipped (not collective-wisdom)

## 2026-11-15 a task asks the user a question and takes the answer by voice (NH-47) (#130)

Merged 2026-11-15 18:36 UTC.

When a request fits two things on screen, like two games or two drafts, NoHands now asks which one and takes your next words as the answer. Say "stop" to cancel; 30 seconds of silence ends the task.

## 2026-11-15 read page text for the model (NH-50) (#128)

Merged 2026-11-15 17:38 UTC.

NoHands can now read the visible text of a web page when it plans a task, so on a schedule page it can tell which "Watch" link belongs to which game. Nothing to set up.

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-15 find on page, scroll until a named element or text is visible (NH-44) (#126)

Merged 2026-11-15 17:15 UTC.

Say "find <words>" or "scroll to <words>" and NoHands scrolls the page until that link, heading or label is on screen and leaves the pointer on it, so "click" opens it. Long task goals can use the same find instead of guessing scroll amounts.

## 2026-11-15 status bar in the bottom-right corner, no idle Listening line (NH-92) (#127)

Merged 2026-11-15 17:07 UTC.

The status bar now sits in the bottom-right corner and only shows when NoHands has something to say; the always-on "Listening" line is gone. The Status Bar menu offers Off or Bottom Right, and an old Top or Bottom choice becomes Bottom Right.

## 2026-11-15 show the step number alone in the task panel (NH-110) (#125)

Merged 2026-11-15 16:58 UTC.

The task panel now shows just the step you are on ("step 2") instead of "step 2 of 12", because NoHands cannot know how many steps a task will need.

## 2026-11-15 action-aware settle waits after each task step (NH-38) (#124)

Merged 2026-11-15 16:50 UTC.

Multi-step tasks now wait less after each step: typing, scrolling and similar local steps re-check the screen once instead of polling for up to 3 seconds, and a changing value such as a clock or counter no longer holds the task. Page loads still wait as before. Nothing to configure; `settleMs` is still the most a step can wait.

## 2026-11-15 show the model's phase while it works, with a spinner and fades (NH-118) (#123)

Merged 2026-11-15 16:40 UTC.

While NoHands works on a command, the corner panel now says what stage it is in (reading the screen, thinking, acting) with a small spinner, and everything fades out smoothly about a second or two after a result (a little longer after a failure). Saying "stop" clears the panel at once.

## 2026-11-15 site playbooks, fixed routes for common sites in the task request (NH-45) (#122)

Merged 2026-11-15 16:19 UTC.

When you ask for something on YouTube, Google, Wikipedia, Amazon or Reddit, the model now gets a short, fixed route for that site, such as "search for the channel, open its Videos tab, play the first video". Nothing for you to do.

## 2026-11-15 confirm before irreversible task steps (NH-61) (#120)

Merged 2026-11-15 16:18 UTC.

NoHands now asks "say yes to send" before a multi-step task clicks Send, Delete, Pay, Place order and similar buttons you didn't mention in your request. Say "yes" to go ahead; saying anything else, or nothing for 30 seconds, stops the task. If you use an attention word, start your yes with it.

## 2026-11-15 resolve ordinal click targets like "first video" (NH-93) (#121)

Merged 2026-11-15 16:03 UTC.

Saying "click the first video" (or "second result", "third link", "last video") now clicks that item on the page instead of failing with "no element named".

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-10 number badges and click-by-name reach web page content (NH-17) (#20)

Merged 2026-11-10 01:49 UTC.

- Number badges and "click <name>" now cover the links, buttons and fields on a web page in Chrome and other browsers, not just the toolbar.
- The first number-badge or click-by-name command in a Chromium browser such as Chrome can take about a second longer while the page is prepared (once per launch of the browser).

## 2026-11-10 Model menu toggle between Claude and the local model (NH-116) (#117)

Merged 2026-11-10 00:57 UTC.

The menu now has a **Model** item that shows whether NoHands is using Claude or the local model and switches between them with one choice, no restart. The choice is saved in `config.json`; Claude is greyed out until an API key is in effect (a key saved from the menu applies after a restart).

## 2026-11-09 set approval risk tolerance to permissive (NH-113) (#115)

Merged 2026-11-09 21:15 UTC.

The team now approves Low and Medium risk specs and merges on its own in this repo. High risk ones still wait for your approve. To go back, set the `Approval risk tolerance` row in `docs/agents/project.md` to `balanced` or `strict`.

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-09 full-colour app icon for NoHands.app (NH-33) (#114)

Merged 2026-11-09 21:05 UTC.

NoHands now has its own app icon, the winking green face, in Finder, Get Info, Launchpad and a Dock tile you pin yourself. It is still a menu-bar app, so it doesn't show a Dock tile or a Cmd-Tab entry while running.

## 2026-11-09 set the Claude API key from the menu (NH-94) (#107)

Merged 2026-11-09 20:24 UTC.

You can now paste your Claude API key from the menu (Set Claude API key…) instead of editing `config.json` by hand. Restart NoHands to apply it.

## 2026-11-09 model-written task plans run and checked in code (NH-91) (#106)

Merged 2026-11-09 20:22 UTC.

Some multi-step web goals, like "put on the latest video from a channel", are now planned once up front: the model picks the site and search words, and NoHands runs and checks each step on screen. If a check fails, the usual step-by-step loop takes over.

## 2026-11-09 send Claude a step schema Anthropic accepts (NH-104) (#108)

Merged 2026-11-09 20:21 UTC.

Claude commands work again. Every Claude request was being rejected by Anthropic, so natural-language commands and tasks failed whenever Claude was the backend. Nothing to change on your side.

## 2026-11-09 Claude status in the menu and Check Claude connection (NH-103) (#105)

Merged 2026-11-09 19:36 UTC.

The menu now shows whether Claude is set up and which key it uses. `Check Claude connection` (or `nohands-cli claude-check`) sends one small request and tells you whether Claude commands will work; it spends about one step's input tokens.

Context size: pass skipped (not collective-wisdom)

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-09 repeatable latency benchmark, nohands-cli bench (NH-40) (#102)

Merged 2026-11-09 05:58 UTC.

none. This is a developer command; users will not notice.

## 2026-11-09 task scenario suite with pass/fail and step counts (NH-49) (#101)

Merged 2026-11-09 05:39 UTC.

New `nohands-cli scenarios` command runs scripted multi-step goals on your Mac and scores each against the screen, with steps and time. It takes over the screen and keyboard while it runs.

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-09 winking logo and menu-bar icon (NH-32) (#100)

Merged 2026-11-09 05:14 UTC.

NoHands has a new logo, a winking face with its tongue out. It is in the README and replaces the microphone symbol in the menu bar. The mode text beside it is unchanged.

## 2026-11-09 small-model slip guards for the task loop (NH-90) (#97)

Merged 2026-11-09 04:55 UTC.

Small local models now recover better in multi-step tasks: a typed web address is opened instead of typed, a stray click on the app's menu bar is refused, and a model that repeats a step is told to try something else. Nothing for you to do.

## 2026-11-09 default the Claude model to Haiku at low effort (NH-95) (#96)

Merged 2026-11-09 04:49 UTC.

NoHands now asks Claude Haiku at low effort by default instead of Opus, which cuts API cost. If you want the stronger model back, set `"intentModel": "claude-opus-5-5"` and `"intentEffort": "medium"` in `~/.config/nohands/config.json` and restart.

Context size: pass skipped (not collective-wisdom)

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-09 Apache-2.0 licence, third-party notices and community files (NH-31) (#89)

Merged 2026-11-09 03:59 UTC.

NoHands now has an Apache-2.0 licence, a list of third-party licences, and contributing and security guides. Nothing changes in the app.

## 2026-11-09 vision fallback for the task loop (NH-41) (#86)

Merged 2026-11-09 03:59 UTC.

With `visionFallback` turned on and a Claude key, NoHands can look at the focused window when it cannot find a control by name (an unnamed play button or close box) and click what it sees. It is off by default; turn it on in `config.json` and grant Screen Recording from the menu. Pixels leave your Mac only on those steps, only to Claude.

## 2026-11-09 close short grammar commands at 350 ms of silence (NH-36) (#87)

Merged 2026-11-09 03:33 UTC.

Short commands such as "new tab", "scroll down", "click 12" and "stop" now run about half a second after you stop talking instead of after a full second. Free-text commands and anything unclear still wait as before. If you pause inside a short command and it fires early, set `earlySilenceMs` to 0 in `~/.config/nohands/config.json`.

Context size: pass skipped (not collective-wisdom)

## 2026-11-09 keep the status bar up and warn on stale builds (NH-75) (#88)

Merged 2026-11-09 03:24 UTC.

The status bar no longer disappears when "show numbers" has nothing to label, and `scripts/bundle.sh` now warns when you build from a checkout that is behind `main`. If the bar is missing, rebuild from an up-to-date `main`.

## 2026-11-09 corner panel with the phrase, step trail and progress bar (NH-70) (#73)

Merged 2026-11-09 02:22 UTC.

While a request runs, a panel at the bottom right of the screen now shows what you said, the steps done so far and a "step 3 of 12" progress bar, then keeps the outcome for a few seconds. It has no setting.

## 2026-11-09 turn on No Hands with 10 ticket and $200 caps (NH-71) (#72)

Merged 2026-11-09 02:11 UTC.

No Hands runs can now be started in this repo: after this merges, send `no hands` in the Chief of Staff thread. Each run is capped at 10 tickets and $200.

## 2026-11-09 move to the collective-wisdom v0.2 machine install (#69)

Merged 2026-11-09 01:30 UTC.

The agent team now runs from the machine install of collective-wisdom v0.2. To update it later, check out a newer release in the clone and rerun `./install.sh`.

## 2026-11-09 always-on status bar overlay with a menu setting (NH-66) (#68)

Merged 2026-11-09 01:10 UTC.

NoHands now shows a small status bar on screen that always says what it is doing, such as Listening, the step of a running task, Paused, or what permission to fix. Use the menu's Status Bar item to move it to the bottom or turn it off.

## 2026-11-07 install collective-wisdom f49afcc, reject a negated approval (NH-35) (#64)

Merged 2026-11-07 05:59 UTC.

The Chief of Staff no longer treats a message such as "don't approve 30 yet" or "approve 30, no rush" as an approval. Send a plain `approve N` to approve; `cancel N` and `resume` need the same plain form. `stop everything`, `hold N`, `changes N` and answers are not affected by a "don't" in the message.

## 2026-11-07 close pop-ups, overlays and tabs a page opened until the video plays (NH-42) (#65)

Merged 2026-11-07 05:41 UTC.

When you ask NoHands to play or watch something in a browser, it now closes pop-under tabs, windows and overlays that the page opened, and returns to the tab it was working in. It never closes tabs you already had open unless you say "close". An ad blocker in the browser is still the first line of defence.

## 2026-11-05 cache the Claude system prompt and log cache usage (NH-37) (#62)

Merged 2026-11-05 19:09 UTC.

Task steps and one-shot commands that go to Claude now reuse a cached copy of the long system prompt, which should cut the time to first token and the input cost of each step. The log shows `cache=<read>/<written>` for each Claude response.

## 2026-11-05 media-playing signal so a task knows the video plays (NH-43) (#63)

Merged 2026-11-05 19:09 UTC.

Tasks now know whether a video is actually playing: "turn on the latest video" no longer finishes when the page merely loads. Say "is it playing" to see `playing`, `paused` or `none` for the window in front.

## 2026-11-05 install collective-wisdom d3df944 so owner-authored PRs can merge (NH-29) (#30)

Merged 2026-11-05 16:33 UTC.

The agent team is updated to collective-wisdom `c8bf556`. `approve N` in the Chief of Staff thread is now the whole merge approval: no GitHub review is posted and no branch protection is needed, so owner-written PRs merge without a 422. The per-agent GitHub user setup is gone; rotate the Chief of Staff thread after this merges so it loads the new skill.

## 2026-11-05 optional attention word so stray speech is not acted on (NH-12) (#27)

Merged 2026-11-05 15:29 UTC.

New optional `attentionWord` setting in `~/.config/nohands/config.json`: set it (for example `"computer"`) and command mode only acts on speech that starts with it, so calls and background talk stop pressing keys. It is off by default; "stop", "wake up" and dictation work as before.

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-05 search for X on a site searches the open site (NH-15) (#28)

Merged 2026-11-05 15:27 UTC.

"Search for X on YouTube" (and the other sites NoHands knows) now searches inside that site when it is the page in front of you, in the same tab. If it is not open, the results still open in your default browser.

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-05 Start at Login and Open config.json menu items (NH-11) (#25)

Merged 2026-11-05 15:27 UTC.

The menu now has a Start at Login checkbox and an Open config.json item. Start at Login makes NoHands launch when you log in (run the bundled app, not `swift run`); Open config.json creates the file if needed and opens it, and changes apply after you restart NoHands.

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-05 spell command for letter-by-letter typing (NH-10) (#26)

Merged 2026-11-05 15:14 UTC.

Say "spell capital kilo nine x ray" to type `K9x` letter by letter, for passwords and codes. If a word isn't recognised, nothing is typed and the row tells you which word.

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-05 turn on echo cancellation on the microphone input (NH-13) (#24)

Merged 2026-11-05 13:45 UTC.

NoHands now cancels echo from your Mac's own speakers, so a video playing out loud should no longer be typed or acted on. Other people talking and very loud playback can still get through, so "go to sleep" is still the safe choice for calls. Set `"echoCancellation": false` in `~/.config/nohands/config.json` to turn it off.

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-05 scratch that and delete word in dictation (NH-9) (#21)

Merged 2026-11-05 05:34 UTC.

In dictation mode you can now say "scratch that" to delete what your last phrase typed, and "delete word" to delete the previous word. Saying them inside a longer sentence still types them as text.

🤖 Generated with [Claude Code](https://claude.com/claude-code)

## 2026-11-05 land the prompt board and the search action (NH-3) (#23)

Merged 2026-11-05 05:25 UTC.

Every prompt you speak now gets a row at the top of the screen showing how it is going, and "search for <words>" searches in the page or app in front of you (YouTube, Finder, Amazon and more) instead of only the address bar. If a search does nothing, the log now names the route it tried. Text that looks like a script or browser address is refused with "can't search for that".

## 2026-11-05 install the collective-wisdom agent team (#16)

Merged 2026-11-05 04:27 UTC.

Internal: adds the agent-team tooling. No app behaviour change.

🤖 Generated with [Claude Code](https://claude.com/claude-code)
