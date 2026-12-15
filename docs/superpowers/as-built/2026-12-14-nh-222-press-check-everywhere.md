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
