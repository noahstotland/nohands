# NH-222: Apply the press check to labelled window buttons and to element actions that fall back to a click

**Date:** 2026-12-14
**Status:** Shipped
**Ticket:** [NH-222](https://github.com/noahstotland/nohands/issues/222)
**Shipped:** in PR #225, with differences: [as-built](../as-built/2026-12-14-nh-222-press-check-everywhere.md)

## Goal

The security review of NH-217 (PR #221) left two Medium routes and two Low gaps open. A model step can press a window's close, minimize or zoom button, or a tab's close box, without the point-click rule:

1. **By label or name.** A listed element carries no subrole (`UIElementInfo`), so a traffic-light button pressed by number or name through AXPress or agent-desktop is judged only by its title, and "close button" is not a title the rule refuses.
2. **Through an element action's click fallback.** `focus_element`, `set_checked`, `set_expanded`, `type_into`, `set_value` and `clear_field` click the element's centre with no press check.
3. **A pointer move while a button is held** (Low) is not checked, though a later release (a stop, `releaseAll`) lands there.
4. **The route trusted-host rule** (NH-213, Low) accepts a host named by a slot word and a look-alike host whose label before the top-level one matches a goal word.

This ticket closes all four with one rule in one place, failing closed.

## What gets built

### 1. Listed elements carry their subrole and whether they sit in a tab

**Core, `LabelAssigner.swift`** (a small additive edit outside the owned files): `UIElementInfo` gets two fields with defaults, so every existing call site keeps compiling:

- `subrole: String?`: the Accessibility subrole as the walk read it, `""` when the element has none. `nil` means it could not be read, or the source does not report one (agent-desktop's snapshot today). nil is the default, so an element nobody filled in is unknown, which fails closed.
- `inTab: Bool` (default false): a tab is among its ancestors (role `AXTab`, or subrole `AXTabButton`; agent-desktop role `tab`).

**Native walk, `AXQuery.swift`.** The subrole is already the second attribute of the batched node read NH-193 added (`Walker.nodeAttributes`), so no new round trip. `AXQuery.batch` maps every per-attribute error to nil; a new `AXQuery.subrole(_ raw: CFTypeRef?) -> String?` reads the raw subrole slot: a string is the subrole; `kAXErrorNoValue`, `kAXErrorAttributeUnsupported` or a null value is `""` (none); any other error is nil (unknown). `Walker.visit` keeps the raw slot for this (`AXQuery.batchRaw`, with `batch` built on it). `Walker.Context` gains `inTab`, set for the children of a tab. `Found` carries both into `UIElementInfo`.

**agent-desktop, `DesktopSnapshot.parse`.** A node's `subrole` key gives the subrole (a string as is, null as `""`); a node with no key has nil (unknown). `inTab` is set below a node whose role or subrole, in plain form, is `tab` or `tabbutton`.

### 2. One press verdict for every route

**Core, `PointClickGuard.swift`.**

- `HitElement` gains `subroleKnown: Bool` (default true; a live hit test reads it) and `init(_ e: UIElementInfo)`: role, subrole, title, `inTab`, and `subroleKnown = e.subrole != nil`.
- `PointClickGuard.plain(_:)`: a role or subrole lowercased with any `ax` prefix, `_`, `-` and spaces removed, so AX names (`AXCloseButton`) and agent-desktop's (`close_button`, `button`) compare alike.
- `kind(_:)` compares plain names: subrole `closebutton`, `minimizebutton`, `zoombutton`, `fullscreenbutton`; role `button` for the tab-close titles. For a button whose subrole is unknown, AX's own names for the window buttons also count: "close button" (a tab close box when `inTab`), "minimize button" / "minimise button", "zoom button", "full screen button".
- `verdict` keeps its signature. Per point, an element *settles* the point when its subrole is known or its role is not a button (a checkbox, field or link can never be a window button). A point with hits but nothing that settles it gets the unreadable rule (refused, or asked about as `unknown click` when the request allows closing) when it is `pointLike` **or** holds a button of unknown subrole. So a labelled button whose subrole could not be read is treated as an unreadable point, as the ticket asks.
- The guarded-title rule no longer applies to text-entry roles (`textfield`, `textarea`, `searchfield`, `combobox` in plain form): clicking a field focuses it and presses nothing, and a composer titled "Send a message" must not ask "send" for every `type_into`.
- `PointClickGuard.probe(for e: UIElementInfo) -> CGPoint?`: the element's centre when its subrole is unknown, it could be a button, and it has a frame: where a live hit test can settle it. nil otherwise.
- `PointClickGuard.hits(known: UIElementInfo?, at point: CGPoint?, hitTest: (CGPoint) -> [PointHit]) -> [PointHit]`: the one list a press is judged by: the live hit test at `point` (a point press or a click fallback), else at `probe(for:)` of the known element, plus the known element itself. Both the before-batch check and the executor call it, so the route cannot change the verdict.

**Core, `IrreversibleGuard.swift`.**

- `PressTarget` (public struct): `point: CGPoint?` (a point press) and `element: UIElementInfo?` (a known element).
- `IrreversibleGuard.pressTargets(_ actions:, labels:, overlay:, cursor:) -> [PressTarget]`: every press the step makes, from the guard's own pointer walk (`Walk`). Points as `pressPoints` finds them today, plus:
  - a click on a label, or on a badge number while labels are shown (the element);
  - a click by name (every candidate of the click's own lookup, `TargetResolver.lookup`);
  - a drag released on a label or name;
  - each element action with a click fallback (`set_value`, `type_into`, `clear_field`, `set_checked`, `set_expanded`, `focus_element`): its label, or, by name, every candidate of the lookup and every label whose title contains the name (agent-desktop's contains step);
  - a pointer move while the step holds a button down (after `press_mouse`, before `release_mouse`): its destination, as the drag it is.
- `IrreversibleGuard.pressRoute(_ action: Action) -> PressRoute` (public enum: `.none`, `.point`, `.element`, `.clickFallback`), an exhaustive switch with no `default`, so a new action kind cannot compile without saying how it presses. `pressTargets` and the test that walks the action kinds both read it.
- `pressPoints` stays, as the points of `pressTargets`.

**Mac, before the batch (`TaskRunner.pointVerdict`,** a small edit outside the owned files): judges every `pressTargets` target with `PointClickGuard.hits(known:at:hitTest:)` and `verdict(..., pointLike: true)`. So a labelled close button is refused before anything in the step runs, and its asks join the one spoken yes as today.

**Mac, at press time (`ActionExecutor`).**

- `pressRefusal(_ known: UIElementInfo?, at point: CGPoint?, pointLike: Bool) -> String?`: the one press check. `pressRefusal(at:pointLike:)` becomes `pressRefusal(nil, at:pointLike:)`. `pressRefusal(title:)` stays for presses whose element is not a listed one and can never be a window button: a menu item, a Dock or menu-bar-extra item, a `click_in` match and the focused button under Return or Space; it builds a button of known, empty subrole.
- Called with the known element for: a label click through an agent-desktop ref; a click that AXPresses its element (`ClickCheck` `.press`); a label or named click that falls back to a point (the live hit test plus the element); an agent-desktop drag released on a ref; a native drag ending on a label or name.
- `ActionExecutor+Harness`: the element actions' fallback click goes through `pressAt(_ r: Resolved, _ p: CGPoint)`, which runs the check at the click point (hit test plus the element) before `input.click` and throws `PressRefused` (answered with its reason) on a refusal. `Resolved` keeps the element it came from (`info`). agent-desktop's own `check`, `toggle` and `expand` commands press too, so they run the same check on the element before the command. `focus`, `type`, `set-value` and `clear` through agent-desktop press nothing and are not checked; their native fallback click is.
- `.moveCursor` while a button is held (`input.isHoldingButton()` or a button this step pressed) checks the destination as a release point before the move.

### 3. The route trusted-host rule

**Core, `RouteCompiler.swift`.**

- `RouteCompiler.trustedHost(_ action:, start:, goal:)` gains `outside: Set<Int>`: the indices of goal words that are not in a slot. In `compile`, before the query values join the slots, that is every word outside the typed spans and outside the action's own query values; in `routeAction`, every word outside the final slots. A host named only by a slot word is not trusted.
- `RouteCompiler.canonicalHost(_:) -> String?`: lowercased, NFKC (so full-width letters fold, as IDNA mapping does), trailing dot and `www.` dropped; nil unless every character is ASCII `a-z`, `0-9`, `-` or `.`. A look-alike (Cyrillic `о`) is not ASCII and so not trusted by name.
- By name, a host is trusted only when it is exactly `<word>.<top-level>`: two labels, the first a goal word outside the slots of at least three letters, neither label punycode (`xn--`). `youtube.attacker.com`, `youtube-login.com`, `youtube.com.evil.net` and `attacker.com` with `attacker` in a slot are not trusted. The start host and the known search sites still match as whole hosts, compared in canonical form.

### Docs

`docs/tasks.md`: the Point clicks bullet says the rule covers presses by label and name, element actions' click fallbacks and a pointer move with a button held; the Replaying a route bullet says which hosts a goal can name.

## Calls I made

- **`UIElementInfo` gets the fields, not `ObservedElement`.** The guards read `UIElementInfo` (labels); the model's element list does not need the subrole. `LabelAssigner.swift` is outside the owned files; the edit is two defaulted fields.
- **Unknown subrole is nil, and nil is the default.** An element built anywhere without one is unknown, which fails closed; the native walk sets `""` for "none".
- **agent-desktop reports no subrole today** (the fixture snapshot has none), so its elements are unknown. Refusing every agent-desktop button press would disable agent-desktop in model steps, so an unknown-subrole button is settled first by a native hit test at its frame's centre (the same hit test NH-217 uses for points); only when that cannot settle it (no frame, or nothing readable there) does the unreadable rule apply.
- **Only a button can be a window button.** A known role that is not a button settles the question even with an unknown subrole, so agent-desktop checkboxes, fields and links found by name are unaffected.
- **The title rule skips text-entry roles.** This also changes a point click on such a field (it no longer asks); a click on a field presses nothing guarded.
- **AX's own window-button names count when the subrole is unknown** ("close button", "minimize button", "zoom button", "full screen button"), so a traffic light seen only through agent-desktop's name is caught even without a frame.
- **Menu items, Dock and menu-bar-extra items, `click_in` matches and the focused button** keep the title-only check: none of them can be a window button, and they carry no listed element.
- **agent-desktop's `focus`, `type`, `set-value` and `clear` are not press-checked;** they set focus or a value without a press. Their native click fallback is checked.
- **The owning app is not an input to the verdict.** No rule depends on it; the hit test already reads the window's owner and the front app (NH-217).
- **Trusted hosts by name are two labels only.** Foundation has no public-suffix list, so `bbc.co.uk` or `music.youtube.com` named in the goal are not trusted by name; that costs a model call, never safety. The start host and the search sites still match whole.
- **Look-alikes are refused, not folded to ASCII.** Folding Cyrillic to Latin would make a look-alike match; only compatibility forms (full width) are folded.
- **Small edits outside the owned files:** `LabelAssigner.swift` (the two fields), `TaskRunner.swift` (`pointVerdict` judges `pressTargets`), `Tests/NoHandsMacTests/Fakes.swift` (a holdable button on `FakeInput`).

## Testing

- `PointClickGuardTests.everyRouteToAWindowButtonGetsTheSameVerdict` (table): each window button and a tab close box pressed by point, by label (native subrole known; agent-desktop subrole unknown with and without a readable hit at its centre; no frame) and by name, each with and without the request asking for it; a button of unknown subrole with nothing readable; a field titled "Send a message".
- `PointClickGuardTests.pressTargetsFindEveryPress` (table): labels, names, badge numbers, drags, every click-fallback element action, a move while held.
- `ActionExecutorHarnessTests.everyClickFallbackRunsThePressCheck`: walks every action kind whose `pressRoute` is `.clickFallback` (so a new one is covered by construction), with and without agent-desktop, against a close button at the click point; the step fails with the close reason and nothing is clicked. Plus rows for an agent-desktop ref click on a labelled close button, an AXPress on one, and a move while a button is held.
- `RouteCompilerTests`-style table in `RouteReplayTests.onlyAWholeHostTheGoalNamesOutsideTheSlotsIsTrusted`: slot words, look-alikes, subdomains, punycode, full width, the start host and a search site.
- `DesktopSnapshotTests`: a row for the subrole (present, null, absent) and `inTab`.
- Not testable here: anything with real Accessibility, agent-desktop or a running model (manual checks in the PR).
