# As-built: Apply the press check to labelled window buttons and to element actions that fall back to a click

**Shipped:** in PR #225
**Ticket:** NH-222
**Spec:** [2026-12-14-nh-222-press-check-everywhere-design.md](../specs/2026-12-14-nh-222-press-check-everywhere-design.md)

## Differs from the spec

- **A button of unknown subrole that no hit test can read is judged by its name only.** That covers a button with no frame, or one agent-desktop marks `offscreen`. The spec gave it the unreadable-point rule. A window's buttons are on screen with their window, and AX's names for them ("close button", "minimize button", "zoom button", "full screen button") still refuse. The unreadable rule now applies only to an on-screen button with a frame and nothing readable at its centre. `HitElement.canHitTest` carries this.
- **The text-entry exemption also covers a live hit inside a field.** When text or a group sits inside a field with no button between them, the hit is marked `HitElement.inField` and its title is not asked about. A contenteditable composer named "Send a message", or one holding a draft that says "delete", no longer asks at the fallback click. `securetextfield` is a text-entry role too.
- **The live hit test reads its subrole with the error code.** A failed read (a timeout) is unknown (`HitNode.subroleKnown`), not "none". The spec left the hit test as NH-217 had it.
- **An element agent-desktop finds by name takes the listed element with the same ref** for the press check: its frame, subrole and tab. Only an unlisted match is a bare element of unknown subrole.
- **Slot words are subtracted from the goal as words, not by index.** A word that appears both inside and outside a slot never names a host. That is stricter than the spec.
- **`everyClickFallbackRunsThePressCheck` walks a written list of element actions,** filtered by `pressRoute == .clickFallback`. Swift cannot list an enum's cases that carry values, so a new click-fallback action needs a row there. The exhaustive `pressRoute` switch still forces every new action to say how it presses.
- **A trusted host by name must be the known site the word names** (`WebAddress.knownSites`: "espn" names `espn.com`, "gmail" names `mail.google.com`), compared whole. The spec trusted any `<word>.<top-level>`, which let `clipbox.xyz` stand in for a goal that says "clipbox". A site that is not in that list is trusted only as the start host or a search site.
- **A null `subrole` from agent-desktop is unknown, not "none"**, so a subrole agent-desktop failed to read cannot settle a button.
- **A "Close", "×", "x" or "✕" button of unknown subrole that no hit test can read counts as a tab's close box** even when no tab is known above it, since agent-desktop may report a tab as a radio button.
- **A move with a button held is also checked at a drag's start and in `scroll_element`'s native fallback**, not only for `move_cursor`.

## Left open

- A pressable group inside a text field (a clickable element in a contenteditable) is not asked about for its title. Window and tab controls there are still refused.
- AX's window-button names are English. On another system language, a traffic light that no hit test can read is not known by name. Every on-screen one is still read at its centre.
- The listed element for an agent-desktop `find` match is found by ref. If `find` returns refs from another snapshot, the match is judged by name, which is still safe.
- Because of the off-screen close-box rule above, a dialog's own "Close" button that agent-desktop marks `offscreen` or returns frameless is refused unless the request has a close word. This fails closed.
- The held-button check at a native drag's start has no test of its own: the test fakes return the same hit at every point, so the drag's end check would refuse first. The `move_cursor` and `scroll_element` cases are tested. The check before the step sees a move with a button held only through `move_cursor`; a drag start or scroll point reached while a button is held is caught at press time.
- A model step's `window` minimize or maximize action is not held to the minimize or zoom words. This predates the ticket, and new guarded verbs are out of scope.
