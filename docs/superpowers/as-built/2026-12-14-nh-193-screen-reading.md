# As-built: Read the screen completely: batched reads, Electron apps, states, untitled controls

**Shipped:** in PR #196
**Ticket:** NH-193
**Spec:** [2026-12-14-nh-193-screen-reading-design.md](../specs/2026-12-14-nh-193-screen-reading-design.md)

## Differs from the spec

- The spec keeps "any untitled element with a `near:` hint". As shipped, `ElementRules.keeps(role:title:)` keeps a named element or an untitled control. A `near:` hint goes only to an untitled control, or to a link or button with a generic title (`ElementRules.wantsNear`). In a list or table, the text before an untitled row or cell is another row's, so such rows and cells are never listed by a hint.
- An untitled clickable group or image is named after the first visible text inside it (`ElementRules.namedByContent`), and a clickable static text is named by its own text. The spec named press-only elements only from their title, description, placeholder or help.
- The spec drops other windows' elements that sit wholly behind the focused window. As shipped, that applies only to windows listed after the focused one, and never to floating panels (`AXFloatingWindow`, `AXSystemFloatingWindow`), which stay in front of it (`VisibleArea.mayBeCovered`).
- An open menu, sheet or popover on a web page narrows the page's clip instead of replacing it. An overlay with no usable frame keeps the clip it inherited.
