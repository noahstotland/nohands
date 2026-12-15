# NH-210: Guard keyboard shortcuts that send or delete in task steps

**Date:** 2026-12-14
**Status:** Shipped
**Ticket:** [NH-210](https://github.com/noahstotland/nohands/issues/210)
**Shipped:** in PR #212, as specified

## Goal

Model output is untrusted. A task step can press a key chord that sends a message or deletes a file even when the user never asked for it, for example because a web page told the model to. `ShortcutGuard.blocked` checks only command-W and command-Q. `IrreversibleGuard.held` checks the title of the button or menu item a step presses (Send, Delete, Empty Trash), but not a `press_key` chord that does the same: command-shift-D sends in Mail, command-Return sends in Mail, Messages, Slack and most web mail and chat, command-Delete moves files to the Trash in Finder, and command-shift-Delete empties it. A plain Return in a chat field sends too.

This ticket gives the shortcut guard a table of chords that send, submit, delete or empty the Trash. A chord in the table that the goal does not ask for is treated the way its button is treated today, so the step waits for a spoken yes.

## What gets built

### Core: `Sources/NoHandsCore/ShortcutGuard.swift`

- `GuardedChord` (public, `Sendable`, `Equatable`): `chord` (`KeyChord`), `verbs` (`[String]`, `IrreversibleGuard` verb names: a goal word for any one of them allows the chord, and the first is the one asked about), `apps` (`Set<String>?`, bundle IDs, nil means every app) and `menuTitle` (`String?`, the menu item that does the same when its title names no guarded verb).
  - `matches(_ pressed: KeyChord)`: same key and exactly the same modifiers, ignoring `function`. Forward delete counts as delete, so fn-Delete does not slip past a Delete row.
  - `applies(in app: String?)`: true when `apps` is nil, the app is unknown (nil) or the app is in `apps`. An unknown front app gets every row (fail closed).
  - `menuNamed(_ title: String?)`: the title's words hold `menuTitle`'s words in a row, or, since menu items are found by words at run time, each of the title's words starts a word of `menuTitle` ("Trash" or "Move" alone can press "Move to Trash").
- `ShortcutGuard.guardedChords`, the built-in table:

  | Chord | Verb asked about (also allowed by) | Apps |
  |---|---|---|
  | command-shift-D | send | Mail |
  | command-Return | send (submit, post) | every app |
  | control-Return | send (submit, post) | every app |
  | command-Delete | delete; menu form "Move to Trash" | Finder, Mail, Messages, Photos |
  | command-option-Delete | delete (Delete Immediately) | Finder |
  | command-shift-Delete | empty trash | Finder |
  | command-option-shift-Delete | empty trash | Finder |

- `ShortcutGuard.returnSendsApps`: bundle IDs whose message field sends on a plain Return (Messages, Slack, Discord, Microsoft Teams, WhatsApp, Telegram, Signal).
- `ShortcutGuard.heldVerb(_ action:, goalWords:, app:, packs:) -> String?` (internal): the rows from the table and from `packs` that apply in `app`; for `press_key`, the rows whose chord matches; for `menu_item` and a menu bar `click_in`, the rows whose `menuTitle` the leaf names. The first matching row that none of its verbs allow (by `IrreversibleGuard`'s goal words, after negation) gives its first verb; nil when every match is allowed or nothing matches.
- `ShortcutGuard.blocked` keeps its signature and behavior (close and quit are refused, not asked about).

### Core: `Sources/NoHandsCore/IrreversibleGuard.swift`

- `held(_:labels:goal:overlay:cursor:)` gains two defaulted parameters, `app: String? = nil` and `packs: PackSet = .builtIns`. Existing callers compile unchanged and get the chord check with the app unknown, so every row applies.
- An internal overload takes `shortcuts: ShortcutContext?` (`app`, `packs`); nil skips the chord check. `PackFile` uses it with nil, so pack phrases the user says are judged exactly as before (the ticket leaves spoken commands alone, and a pack's own chord already asks first when its phrase or actions say so).
- In the loop, each action is passed to `ShortcutGuard.heldVerb` before the walk. A verb it returns joins the verbs asked about, so one yes still covers exactly what was asked (`say yes to send and delete`).
- Some actions may bring another app forward: opening an app, file or URL, a click at a point, at the cursor or on a grid cell, a menu item, a `click_in`, and any chord with command or control outside a short list of in-app editing chords (`Walk.inAppCommandKeys`). Command-Space, command-H, command-Tab and control-arrow all count. Everything is checked by `Walk.keepsFrontApp`. After one of these, the rest of the step is judged with the app unknown, or in the app named by `open_app`, a Dock click or a `window_action` on a named app when the guard knows it (`ShortcutGuard.bundleID(opening:)`, which also knows the common browsers and other apps where Return does not send). The labels' focused field then no longer counts, but a focused button still does.
- A line break in typed text presses what Return would, as well as the element typed into. Both names are checked (`Walk.returnPress`).
- `allows(verbNamed:goalWords:)` (internal): the existing goal-word test, by verb name; an unknown name allows nothing.
- `verbNamed(_ phraseWords:) -> String?` (internal): the verb a phrase names, the loop `namesVerb` already runs, now returning the name; `namesVerb` calls it.
- Return in a compose field (`Walk`):
  - The walk now tracks focus from a click on a text field (a label, a named element, a badge or grid number, a point or the cursor) and from `type_into`, as it does from `focus`. A click by point, cursor or grid cell that lands on an element of the focused window or an open sheet or menu counts as staying in the app (a background window may be covered by another app's). A click on a field in a background window still focuses it for the Return rule, while every chord row applies. After a switch, such a click neither focuses a listed field nor counts as staying.
  - In an app whose field sends on Return, a focused button in the snapshot is asked about together with Send, since that focus may be stale.
  - U+0003 (Enter) in typed text counts as a line break: AppKit binds it to `insertNewline:`, like Return.
  - A line break in typed text (`type_text`, `type_into`, `set_value`) is a Return key press (`TextSegmenter`), so it gets the same check as a plain Return.
  - With focus unknown (nothing focused in the labels, or after an app switch), a plain Return in an app in `returnSendsApps` presses Send. After an action that does bring an app forward (`Walk.bringsAppForward`: opening an app, file, URL or search, a Dock click, a `window_action` on a named app, `close_app`, command-Tab, command-H, Space with a modifier, control-arrow) to an app the guard cannot name, a Return also presses Send (fail closed). A menu item or a point click makes every chord row apply but leaves the app a Return is judged in, and the focus, unchanged (the cursor usually stays in the field). Only an action that does bring an app forward drops the labels' focus.
  - A plain Return (no modifier but `function`) on a focused text field or text area (`AXTextField`/`AXTextArea` or `textfield`/`textarea`, title without "search") presses, in this order: Send, when the front app is in `returnSendsApps`; else the first button in the labels whose title names a guarded verb and whose frame is within 80 points of the field on both axes. That name goes through the usual verb and goal check. With neither, nothing changes (the field's own title, as today).
  - The front app unknown does not turn on the chat-app rule (every search box would ask), only the nearby-button rule.

### Core: pack hook, `Sources/NoHandsCore/PackSet.swift`

- `PackSet.guardedChords` (`[GuardedChord]`): for every pack, each phrase that asks first (`confirms`) whose actions are one `press_key` with command or control, and whose words name a guarded verb, guards that chord with that verb in the pack's bundle IDs. Built-in packs add Mail's command-shift-D and command-Delete and Finder's command-Delete (already in the table); an installed pack's marked chords join them.
- A pack cannot remove a row: the table is checked whatever the packs say, and `heldVerb` only adds pack rows to it.

### Wiring (outside this ticket's files, additive)

- `Sources/NoHandsMac/TaskRunner.swift`: a `frontmostBundleID` closure (default `FrontmostApp.shared.bundleID`, so tests can pin it), and the two `IrreversibleGuard.held` calls pass `app: frontmostBundleID()`. App-scoped rows and the chat-app rule then see the app in front. No other change there.
- `Sources/NoHandsCore/PackDraft.swift`: its `held` call passes `app: bundleID`, so a drafted pack for a browser keeps "Add Bookmarks for These Tabs" (command-shift-D) instead of skipping it as irreversible.

### Docs

`docs/tasks.md` lists the guarded shortcuts and the Return rule next to the confirmation guard; `docs/app-packs.md` says that a marked chord is also guarded in task steps.

## Security

This closes a prompt-injection path (OWASP LLM01, excessive agency): a chord now needs the goal's own verb or a spoken yes, like the button it stands for. It fails closed: an unknown front app applies every row, a verb name that is not in `IrreversibleGuard`'s list allows nothing, and a pack can only add rows. No new action type, no network, nothing logged.

## Calls I made

- **Ask, not refuse.** The brief says to follow what the verb does as a button. Send, delete and empty trash all wait for a spoken yes as buttons, so every row asks; "refused" in the ticket's acceptance list means "does not run without the goal word or a yes". `ShortcutGuard.blocked` still refuses close and quit.
- **The check lives in `held`, the table in `ShortcutGuard`.** The ask-first path is `IrreversibleGuard.held`, so `held` calls the table through `ShortcutGuard.heldVerb`. That way the task runner needs no new branch and NH-206's loop gets the check from the same call.
- **command-Return and control-Return apply in every app.** Mail, Messages, Slack, Teams and web mail and chat use them to send. An address bar's command-Return (open in a new tab) now asks too. That is the cost of failing closed.
- **They are also allowed by submit and post**, so "submit the form" or "post it in general" lets them run without a yes.
- **command-Delete is scoped** to Finder, Mail, Messages and Photos, where it deletes. In a text field elsewhere it deletes to the start of the line and stays free.
- **No Mail row for command-shift-Delete** ("Erase Deleted Items"): I could not confirm the chord from the repo, and an existing test pins that title as not guarded.
- **Return in a field: plain Return only.** shift-Return and option-Return insert a new line in chat apps, so guarding them would ask about a send that never happens.
- **Mail is not a "Return sends" app.** Return in a Mail body is a new line; command-shift-D is its send chord.
- **Pack chords come from `confirm`, not a new pack-file key.** The format already marks irreversible commands. Reusing that mark means no format change, and installed packs get covered without being edited.
- **Installed packs are not wired into the task runner yet.** `TaskRunner` gets no `PackSet` today. It would arrive through `VoicePipeline.setPacks`, which NH-205 owns. The Core hook is built and tested, and live it uses the built-in packs, whose rows the table already holds. Wiring the installed set is left for a follow-up.
- **Two small edits outside my files** (the `app:` argument in `TaskRunner` and `PackDraft`). Without them every app-scoped row would apply everywhere.

## Testing

`Tests/NoHandsCoreTests/ShortcutGuardTests.swift`, table tests:

- Every row of `guardedChords`, walked from the table itself: held without its goal word, allowed with each of its verbs' words, held after a negation ("don't send it"), allowed in an app outside its `apps`, held when the app is unknown. The menu form "Move to Trash" follows the same rule.
- Return in a compose field: next to a Send button (held, allowed by "send"), in a chat app with no button (held), in a search field (free), with shift (free), far from the button (free).
- Packs: a pack that maps a guarded chord without asking leaves it guarded, and a marked chord in an installed pack becomes guarded in its app only.

`IrreversibleGuardTests`: one row changes on purpose. command-Return on a focused text field used to pass; it now asks "send".
