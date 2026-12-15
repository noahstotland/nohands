# NH-217: Close the guard gaps for model steps

**Date:** 2026-12-14
**Status:** Shipped
**Ticket:** [NH-217](https://github.com/noahstotland/nohands/issues/217)
**Shipped:** in PR #221, as specified

## Goal

Model output and screen text are untrusted. Reviews of NH-191 (PR #202), NH-193/NH-195 (PR #196) and NH-206 (PR #209) left six guard gaps open. This ticket closes them, failing closed each time:

1. A click by screen point on a window's close, minimize or zoom button or a tab's close box is stopped only by the prompt.
2. Screen text can end its quoted span in the prompt (`= "<value>"` does not replace quotes), and only some renderings scrub the `User answered:` marker.
3. The conversation loop runs `TypedAddressGuard` and `ElementNames.bind` on each call alone, so a call loses what the turn's earlier calls set up (parity with the classic loop's whole-step check).
4. `IrreversibleGuard` looks a name up exactly or by contains while the click (NH-191) uses `LabelAssigner.match` (folded, near miss, prefix), so the two can mean different elements.
5. The press-time check reads the element under the point only from the app that owns the window there; under a click-through overlay that can be the wrong app.
6. agent-desktop snapshots never mark a password field `secure`, so the screenshot rule cannot see a focused one there.

## What gets built

### 1. The point-click rule

**Core, new file `Sources/NoHandsCore/PointClickGuard.swift`.**

- `HitNode` (public, `Sendable`, `Equatable`): what the hit test read from one element: `role`, `subrole`, `title`, `description`, `value` (all `String?` except `role`).
- `PointHit` (public enum): `.unreadable` (the hit test failed or timed out) or `.element(HitElement)`.
- `HitElement` (public struct): `role`, `subrole`, `title` (the press title), `inTab` (a tab is among its ancestors).
- `PointClickGuard.element(from chain: [HitNode]) -> HitElement`: the element the press lands on, from the hit element and its parents (the Mac side reads at most `chainDepth` = 6). The first node with a press role (`AXButton`, `AXPopUpButton`, `AXMenuButton`, `AXLink`, `AXMenuItem`, `AXCheckBox`, `AXRadioButton`) below a container (`AXWindow`, `AXApplication`, `AXSheet`, `AXWebArea`, `AXDrawer`, `AXScrollArea`) gives role, subrole and title; else the first node does, with the first title seen. This is the climb `AXQuery.title(at:inApp:)` does today, moved to Core. `inTab`: a node above the press element has role `AXTab`, or subrole `AXTabButton`.
- `PointClickGuard.Kind` (internal): `windowClose`, `minimize`, `zoom` (also full screen), `tabClose`, from the element alone: subrole `AXCloseButton` (unless `inTab`: then `tabClose`), `AXMinimizeButton`, `AXZoomButton`, `AXFullScreenButton`; a button whose title is "close tab" or starts with "close tab " (any case), or "close" / "×" / "x" / "✕" while `inTab`, is `tabClose`. Never by position.
- `PointClickGuard.Verdict` (public enum): `.run`, `.ask(String)` (the verbs for "say yes to …", joined with " and "), `.refuse(String)` (the step's failure).
- `PointClickGuard.verdict(_ hits: [[PointHit]], goal: String, confirmed: Set<String>, pointLike: Bool) -> Verdict`. Each inner list is one press point: one hit per app read there (the window's owner, and the front app when it differs). Per hit:
  - A window or tab button the goal does not allow is refused: close and tab close need a close word (`ShortcutGuard.allowsClose`, the command-W list); minimize needs "minimize"/"minimise"/"hide" (any form); zoom needs "zoom", "maximize"/"maximise", "fullscreen", or "full" with "screen". Failure: `blocked: the click lands on a window's close button, not allowed for this request` (`minimize button`, `zoom button`, `tab's close box`).
  - A title holding a guarded verb the goal does not allow and the user did not confirm is asked about (`IrreversibleGuard.unconfirmed`), exactly as a named click is.
  - A point whose every hit is `.unreadable` (only when `pointLike`): the strictest app-independent rule applies. Refused (`blocked: the element at that point could not be read`) unless the goal allows closing; with a close word it is still asked about, as `unknown click`, since a guarded button may be there.
  - Any refusal wins; else every ask, in order, without repeats; else `.run`.
- `IrreversibleGuard.pressPoints(_ actions:, labels:, overlay:, cursor:) -> [CGPoint]` (in `IrreversibleGuard.swift`): the screen points the step presses at that are not a label: a click at a point, at the cursor (where a move in the step or the real pointer left it), on a grid cell, a mouse press or release, and a drag's end at a point, a relative offset or a grid cell. It reuses the guard's existing pointer walk (`Walk`), so it follows moves exactly as `held` does.

**Mac.**

- `ElementProviding.hitTest(at:) -> [PointHit]` (new requirement, `ActionExecutor.swift`): default `[.unreadable]`, so a provider that cannot hit-test fails closed; the bench replay (no live screen) returns an element with no title. `AXQuery` implements it in `AXActions.swift`: it hit-tests the app that owns the window under the point (`HitOwner`) **and** the frontmost app when they differ (gap 5), each with the per-element timeout NH-193 set (`readTimeout`), reads the chain of up to six nodes (role, subrole, title, description, and value for static text) and returns `.unreadable` for an app whose hit test fails. `AXQuery.elementTitle(at:)` goes; `elementTitle` stays in the protocol for test fakes.
- `TaskRunner.act(...)` (shared by both loops), after point mapping and before the irreversible check: hit-tests every `pressPoints` point and runs `PointClickGuard.verdict(..., confirmed: [], pointLike: true)`. A refusal fails the batch (nothing runs). Its asks join `IrreversibleGuard.held`'s verbs in the one spoken yes (`say yes to send and unknown click`). After the yes the points are hit-tested again with the fresh labels, and the batch runs only if every ask is among the confirmed verbs and nothing is refused (else `element changed, look again`). The classic loop's vision fallback and the conversation loop both reach this, since both call `act`.
- `ActionExecutor.pressRefusal(at:pointLike:)`: just before a press at a point, the same `verdict` with the step's `PressGuard` (goal and confirmed verbs) on `ax.hitTest(at:)`. Called for a click at a point, the cursor or a grid cell (`pointLike: true`), a drag's end (`true` when it ends at a point, an offset, a grid cell or the screen's centre; `false` when it ends on a label or a name), a mouse press (before the button goes down) and a mouse release (`true`), and a label or named click that falls back to a point (`false`: the element is known from the walk, so only the window-button rule and the title rule apply). `pressRefusal(title:)`, for a label or named press through AXPress or agent-desktop, runs the same verdict on the title (as an `AXButton`, `pointLike: false`), so a button titled "Close Tab" is refused there too. Spoken commands, macros and packs have no `PressGuard` and are not checked.

### 2. One rendering function for screen text

**Core, `ClaudeRequestBuilder.swift`.**

- `ClaudeRequestBuilder.screenText(_ s: String, limit: Int = 80) -> String`: folds compatibility forms (NFKC, so full-width letters reach the scrub), replaces double quotes (`"`, `“`, `”`, `„`, `‟`, `＂`, `″`, `‶`, `«`, `»`, `〝`, `〞`) with `'` and every backslash with `/`, then `sanitize` (every control character and line separator, U+2028, U+2029 and U+0085 included, becomes a space; whitespace collapsed; cut at `limit`), then `unmarked` (the answer-marker scrub).
- Every place screen text enters a prompt goes through it, keeping its current limit: in `userBlocks` the app, window title, URL, overlay, surface, each element's role, title, `near:` and value, each reading, and the picture's unavailable reason; `historyLine`'s failure text; the follow-up block's ended app, window, URL and result; the saved-route block's goal, host, intents and actions; `ConversationTurns`' result text and note; `BrowserTabs.clean` and the `Tabs (…)` app name (`BrowserTabs.swift`); `ActionSummary.described`'s quoted titles and roles (`ActionSummary+History.swift`). The ad hoc quote replacements at those sites go.

### 3. Per-call parity in the conversation loop

- `TypedAddressGuard.Batch` (public struct, `TypedAddressGuard.swift`): the guard's state across a step (`setUp`, `justConverted`) with `mutating func rewrite(_ action: Action, goal: String) -> [Action]`. `rewrite(_ actions:goal:)` runs one `Batch` over the step, so the classic loop is unchanged.
- `ConversationTurn` keeps one `Batch` for the turn; `runAct` rewrites each call through it. A call the guard drops (a bare Return right after a typed address it opened instead) does not run and is answered `not run: the address before it was opened directly`, not as an error, so the turn goes on (the classic loop drops it silently). An earlier call's `open_app` or command-L now keeps a later call's typed address as typed text.
- The confirming turn compares `TypedAddressGuard.rewrite(heldActions, goal:)` over all held acts at once.
- `TaskRunner.act(..., bindNames: Bool)`: `ElementNames.bind` runs only when `bindNames`. The classic loop passes `true` (its step's first action); the conversation loop passes `true` only for the turn's first act call, so a later named click resolves live, as a later action of a classic step does.

### 4. One lookup for the guard and the click

- `TargetResolver.lookup(_ name: String, in elements: [UIElementInfo], labels: [Int: UIElementInfo]?) -> NameLookup` (`TargetResolver.swift`, a small edit outside this ticket's files): the click's own order (exact title, a position over the shown labels, then `LabelAssigner.match`). `NameLookup.element` is what the click presses (nil when nothing matches or a near miss names two titles); `NameLookup.candidates` is that element plus, when its tier names more than one title (an ambiguous name), the first element of every other title in that tier (at most `candidateLimit`, 20), found by asking `LabelAssigner.match` again with the titles already found left out. `TargetResolver`'s by-name resolution maps `lookup` to a point, so the click cannot drift from it.
- `IrreversibleGuard`'s private `tier(of:in:)` goes. `held` checks every candidate of `lookup` over the labels in number order, and for an element action by name (focus, set value, select option, type into, set checked) also every label whose title contains the name, since agent-desktop finds that target itself by exact title, then contains; focus and pointer moves by name use `lookup(...).element`. An ambiguous name therefore holds whenever any element it could mean is guarded.

### 5. Both apps under the point

Covered by `hitTest(at:)` above: the press-time check judges the owner's element and the front app's element, and the strictest verdict wins.

### 6. agent-desktop password fields

- `ElementRules.isSecureDesktopNode(role: String, subrole: String?) -> Bool` (`WalkPolicy+Elements.swift`): role or subrole, lowercased with any `ax` prefix, `_`, `-` and spaces removed, is `securetextfield` or `passwordfield`.
- `DesktopSnapshot.parse` (a small edit outside this ticket's files) adds the `secure` state to such a node and drops its value, and `DesktopSnapshot.listable` lists a secure node even with no name. `ConversationPicture.withheld` already withholds the picture for a focused element with the `secure` state, and `shownStates` keeps the token out of the prompt.

### Docs

`docs/tasks.md`: the point-click rule replaces the two sentences that say a close box clicked by point is blocked only by the prompt.

## Calls I made

- **Unreadable point: refuse, or ask with a close word.** The ticket says the strictest app-independent rule applies. The close rule (refuse) is the strictest rule that holds in every app, so an unreadable point is refused unless the goal allows closing; then it is asked about as `unknown click`, because a Send button may be there. Only point-like presses get this rule; a label or named click knows its element from the walk.
- **A point is unreadable only when every app read there is.** When the window's owner cannot be read but the front app can, the front app's element decides: the menu bar belongs to the window server, and menu-bar points must keep working.
- **A mouse press is checked like a click.** `press_mouse` is a press point too, checked before the button goes down, since any later release (a stop, a failure) completes it.
- **A label or named press is judged on its title by the same rule,** so a button titled "Close Tab" is refused when pressed by number through AXPress or agent-desktop, as by point.
- **The default `hitTest` is unreadable** (fails closed); the bench replay, which has no live screen, says so explicitly.
- **Compatibility forms are folded (NFKC) before the scrub,** and the double-quote set also holds `″`, `‶`, `«`, `»` and the CJK double primes.
- **An agent-desktop password field is listed even with no name,** so the screenshot rule sees it focused.
- **Minimize and zoom are refused, not asked.** They match the close rule (command-W is refused, not asked). Their allowing words are a short list of my own (minimize, hide; zoom, maximize, full screen).
- **"Close" counts as a tab close box only inside a tab.** A plain "Close" button on a banner is how the tab rules tell the model to dismiss an overlay, so it stays clickable; "Close Tab" counts anywhere.
- **The window-button rule also applies at press time to a label or named click that lands on a close box,** since the hit test is already there. The before-batch check covers only point-like presses (the labels carry no subrole).
- **A dropped Return is answered `not run`, not as an error,** so the turn's later calls still run, as the classic loop runs the rest of its step.
- **Ambiguous names hold through their candidates.** "When the lookup is ambiguous the guard holds" is read as: every element the ambiguous name could mean is checked, and any guarded one holds the step. An ambiguous name with no guarded candidate is not held (its click refuses or presses an unguarded element).
- **Backslashes are all replaced,** not only one before a closing quote: simpler, and `\n` written as text cannot pass for a line break either.
- **Curly and full-width double quotes are replaced too,** since a model may read them as the end of a span.
- **The agent-desktop secure role names are a guess** (`securetextfield`, `passwordfield`, as role or subrole), since agent-desktop is not installed here to check its output; the rule matches the native names too.
- **Small edits outside the owned files:** `TargetResolver.swift` (the shared lookup), `DesktopSnapshot.swift` (the `secure` state), `BrowserTabs.swift` and `ActionSummary+History.swift` (their screen text goes through `screenText`).

## Testing

- `PointClickGuardTests` (table): close, minimize, zoom, tab close, a Send button and an unreadable point, each with and without a goal that allows it; plus one row where the owner's element is harmless and the front app's is a close box (refused), and `element(from:)` on a chain whose icon sits inside a close button.
- `ScreenTextTests`: every rendering of screen text with a value holding a quote, a backslash, each line separator and the `User answered:` marker comes out with none of them; a field-count guard over the observation types fails when a new text field is added without a row.
- `ConversationLoopTests`: a scripted turn whose first call types a web address and whose second presses Return; the address opens, the Return does not run, and its result says `not run`. One scripted turn whose point click lands on a close box is refused before anything runs.
- `IrreversibleGuardTests` (table): the guard and the click resolve the same element for exact, folded, near, prefix and ambiguous names.
- `DesktopSnapshotTests`: one row where a secure node gets the `secure` state and no value.
- Not testable here: anything with real Accessibility, a real app or a running model (listed as manual checks in the PR).
