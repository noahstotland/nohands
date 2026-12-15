# NH-193: Read the screen completely: batched reads, Electron apps, states, untitled controls

**Date:** 2026-12-14
**Status:** Shipped
**Ticket:** [NH-193](https://github.com/noahstotland/nohands/issues/193)
**Shipped:** in PR #196, with differences: [as-built](../as-built/2026-12-14-nh-193-screen-reading.md)

## Goal

The native screen read that voice commands and tasks plan on is incomplete and stale. Each element costs several Accessibility round trips, only six Chromium browsers are asked for their web tree, untitled controls are dropped, nothing reports checked, selected, disabled or a field's value, the list is capped before it is filtered, "visible" means "on some screen", and a walk that runs out of time looks the same as a short screen. This ticket makes one walk read more, in fewer calls, and say when it was cut.

## What gets built

### Core (pure, table-tested)

1. **`Sources/NoHandsCore/WalkPolicy+Elements.swift`** (new):
   - `RawElement` and `RawValue`: what one element's batched read returned (role, subrole, title, description, help, placeholder, value as text or number, enabled, focused, selected, expanded), with no CoreFoundation types.
   - `ElementRules`:
     - `actionableRoles`: today's list plus `AXMenuButton`.
     - `isActionable(role:pressable:insidePressable:)`: an actionable role, or a group, image or static text that advertises `AXPress` and is not inside an element already listed (Chromium gives the text inside a link the link's press; it must not get its own number).
     - `probesPress(role:insidePressable:)`: whether the walk spends the one extra call to read an element's actions.
     - `name(_:)`: title, then description, then placeholder (roles whose value is user data), then value (the short-label roles `TitleSource` allows), then help text; `password field` for a secure field; else empty.
     - `keeps(role:title:near:)`: a titled element, or an untitled control (button, menu button, pop-up, checkbox, radio, text field and area, combo box, slider, link, tab, disclosure triangle, incrementor), or any untitled element with a `near:` hint. Untitled rows, cells and press-only groups with no hint are dropped.
     - `states(_:)` and `value(_:)`: the agent-desktop tokens in the same words: `disabled` (enabled is false), `focused`, `selected`, `checked` (checkbox, radio button or switch whose value is 1), `expanded` and `collapsed` (from `AXExpanded`, or a disclosure triangle's value). Values for text fields, combo boxes, search fields, sliders, pop-up buttons and incrementors. A secure field never reports a value; a text area's value is never read (it is a document, and it can be megabytes).
   - `VisibleArea`: `clip(_:to:)` (the part of a frame inside a clip rect, nil when it has no area or is not finite), `narrow(_:by:)` (a walk's clip rect after entering a window, scroll area or web area), `onScreen(_:screens:)`, and `covered(_:by:)` (a frame wholly inside a higher surface's frame).
   - `WalkReport` and `WalkPhase`: nodes visited, Accessibility calls made, elements found, whether the walk finished, and the milliseconds of each phase (expose, menu bar, page, windows).
   - `HitOwner.pid(at:windows:own:frontmost:)`: the owner of the frontmost on-screen window under a point, skipping NoHands' own overlay windows; the frontmost app when no window is there.
2. **`WalkPolicy.swift`**: `WalkPolicy.exposesWebContent(bundleID:frameworks:)`: true for the six known Chromium browsers (unchanged), and for any app whose `Contents/Frameworks` holds `Electron Framework.framework`, `Chromium Embedded Framework.framework`, or a `<name> Chrome|Chromium|Edge|Brave Browser|Vivaldi|Opera Framework.framework`.
3. **`LabelAssigner.swift`**: `UIElementInfo.surface` (new, `.focusedWindow` by default) with `ElementSurface` `.overlay`, `.focusedWindow`, `.otherWindow`. `LabelAssigner.ordered(_:)` dedupes by frame, then orders menu-bar items first (so the voice path's 200 cap never cuts "click edit"), then overlays (sheet, popover, open menu), then the focused window, then other windows, each in reading order (rows top to bottom, left to right). `assign(_:limit:)` numbers the first `limit` of `ordered`. `LabelAssigner.find` is not touched.
4. **`IntentStep.swift`**: `ScreenObservation.leftOut` (elements found but not listed, default 0) and `ScreenObservation.complete` (false when the walk or agent-desktop stopped early, default true), and `truncationNote`, the one line the prompt shows when either is set: `  (12 more elements not listed)`, `  (the screen read stopped early; more elements may exist)`, or both in one line.
5. **`ClaudeRequestBuilder.swift`**: one added line after the element list appends `truncationNote`. Nothing else in the file changes, so a request with a complete, uncut list (every intent fixture) is byte-for-byte what it was.
6. **`DesktopCommand.swift`**: `--` before positional text in `type`, `set-value`, `select`, `clipboard-set` and `close-app`; text-valued flags sent as one token (`--name=…`, `--text=…`, `--window=…`, `--title=…`) so text starting with `-` is never read as a flag.

### Mac (Accessibility calls; not unit tested)

7. **`AXQuery.swift`**:
   - `AXQuery.batch(_:_:)` reads a list of attributes with one `AXUIElementCopyMultipleAttributeValues` call; error slots become nil.
   - The `Walker` reads each node with one batch (role, subrole, title, description, position, size, children, enabled, focused, selected), and a kept element with a second (value where `ElementRules.value` wants it, help, placeholder, expanded). Static text and headings read their value for the `near:` hint in every window, not only a browser page. A group, image or static text not inside a listed element also reads its action names.
   - Visibility: the walk carries a clip rect, narrowed at each window, scroll area and web area; an element is kept when its clipped frame has area and is on a screen, and its frame becomes the clipped one (badges and clicks land on the visible part). Elements of other windows wholly behind the focused window are dropped.
   - Surfaces: elements under an `AXSheet`, `AXPopover` or open `AXMenu` are `.overlay`; under the focused window `.focusedWindow`; under any other window `.otherWindow`.
   - `WalkReporting` (new protocol in this file) with `walk(screens:) -> (elements, report)`; `actionableElements(screens:)` returns its elements. The report counts every Accessibility call the walk makes.
   - Exposure: `exposeWebContent` (was `exposeChromiumTree`) reads the app bundle's `Contents/Frameworks` folder once per bundle path and sets `AXManualAccessibility` on any app `WalkPolicy.exposesWebContent` accepts. An exposed app gets the browser walk policy (more time and nodes, page first). `AXEnhancedUserInterface` is never set.
   - Timeouts: `element(_:_:)` and `elements(_:_:)` set a messaging timeout (default 50 ms) on every element they return, so no element NoHands calls runs on the 6 s default. `elementTitle(at:)` no longer sets a timeout on the system-wide element: it hit-tests the app that owns the window under the point (`HitOwner`, from `CGWindowListCopyWindowInfo`), falling back to the frontmost app.
8. **`AXMenuReader.swift`**, **`BrowserTabReader.swift`**, **`SystemControl.swift`**: their child reads go through the stamped helpers (menu items at 100 ms, the clock at 300 ms), and a press sets a 500 ms timeout on the pressed element first (it was the 6 s default, on the main actor for menus).
9. **`ScreenObserver.swift`**: the native observation keeps what `ElementRules.keeps` keeps, numbers after ordering and filtering, caps last, and sets `leftOut` and `complete` from the walk. Native elements carry their states and value into `ObservedElement`, so a native line reads like an agent-desktop line: `  7 [checkbox] Bold (checked)`, `  9 [textfield] = "cats"`. The agent-desktop path sets `complete` from the snapshot and `leftOut` from the listable elements past the cap. `ScreenObserver.listNative(...)` builds the native observation from a walk, for the CLI.
10. **`AgentDesktopClient.swift`**: a child that has not exited 500 ms after `terminate()` (timeout or cancel) gets `SIGKILL`.

### CLI

11. **`nohands-cli snapshot [app] [--native] [--time]`**: with agent-desktop in use and no `--native`, as today plus `complete=` and `left out=`; otherwise the native walk of the frontmost app (an `app` that is not frontmost is an error, since the native walk reads only the front app). It prints the observation (states, values, the truncation line) and a `list: complete|cut` line. `--time` adds one line per walk phase in milliseconds, then nodes, calls, elements found and listed. It never prints anything but the observation the model would get and counts.

### Docs

12. `docs/cli.md` (`snapshot`), `docs/privacy.md` (what the screen read sends: native field values now too, never a password field), `docs/voice-commands.md` (Electron apps get numbers too).

## Calls I made

- `AXEnhancedUserInterface` is never set. Chromium and Electron both honour `AXManualAccessibility`, and setting `AXEnhancedUserInterface` is known to break window moves and animations, which NoHands itself uses (`setFocusedWindowFrame`). No app here is known to need it.
- An app that exposes web content gets the browser walk policy (600 ms, 5000 nodes, page first): an Electron window is one web page.
- A text area's value is never read: it is a document (a note, a code editor), can be megabytes over IPC, and rarely says what a control is. Text fields, combo boxes and search fields do report their value, as agent-desktop already does; secure fields never do.
- Untitled rows, cells and press-only groups or images are dropped unless they have a `near:` hint: they would crowd the cap with lines the model cannot use.
- Menu-bar items stay first in `assign` (the voice path), ahead of overlays, so a 200-element page never cuts "click edit". The task loop still moves them last (`menuBarLast`), as today.
- The element frame becomes its visible part. Clicks and badges land on what the user sees; `LabelAssigner` dedupes on the clipped frame.
- Other windows' elements are dropped only when wholly behind the focused window; a partly covered one stays.
- The hit test for the press guard targets the app that owns the window under the point, found from the window server's list (no Accessibility call, no screen-recording permission needed for owner and bounds), and the frontmost app when only system UI (the menu bar) is there.
- The `=` form for text-valued agent-desktop flags is a small extension of the ticket's `--`: the same bug for flag values. The existing `--from-xy=` shows the parser takes it.
- `snapshot` falls back to the native walk when agent-desktop is not in use, instead of failing, so the command measures both paths.

## Testing

One table-driven test per rule in `NoHandsCoreTests`: actionable and press-probe roles, naming and keeping, states and values (a password field never has a value), visibility clipping and covering, surface ordering and capping, the truncation line in the prompt, Chromium and Electron detection from a framework list, the hit owner, and the agent-desktop argument list. In `NoHandsMacTests`: the observer filters before it caps and reports `leftOut` and `complete`; the client kills a child that ignores `SIGTERM`. `scripts/test.sh` runs with no permissions.

Manual (needs Accessibility, not run by the builder): `nohands-cli snapshot --native --time` in a native app, a Chromium browser and an Electron app, before and after, for walk time and element counts.
