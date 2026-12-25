---
version: 3
name: BigIsland
description: A black island under the MacBook notch that looks like the Sakshy phone app. Black and white, no colour accent, soft blurred spots behind the content, big thin SF Mono digits with a 30-tick scale, white capsule primary buttons. Source of truth for values is `Sources/BigIsland/Island/Theme.swift`.

colors:
  notch: "#000000"      # around the camera the island is pure black
  bg: "#0C0C0D"         # Theme.bg: under the spots
  surface: "#161617"    # Theme.surface: cards, bubbles, fields, round buttons
  line: "#2A2A2C"       # Theme.line: 1 pt borders, separators, empty ticks
  press: "#3A3A3D"      # Theme.press: selected segment, hold fill, arch border
  text: "#F2F2F0"       # Theme.text
  muted: "#98989C"      # Theme.muted: captions, quiet buttons, placeholders
  faint: "#66666A"      # Theme.faint: calendar weekday headers and empty days
  accent: "#F2F2F0"     # Theme.accent: primary button, filled ticks, day goal
  on-accent: "#0C0C0D"  # Theme.onAccent
  haze-top: "#2E2E31"   # 320 pt circle, blur 70, opacity 0.8, offset (-110, -90) from top left
  haze-bottom: "#262628" # 280 pt circle, blur 70, opacity 0.65, offset (140, -60) from bottom right

typography:             # explicit point sizes. Smaller than the phone's: the island is 300 pt of content
  countdown:     { size: 52, weight: 300, design: monospaced, tracking: -2 }  # Pass and Hold; deep time 56, typeclip 44
  screen-title:  { size: 22, weight: 600 }   # «Настройки» of Focus
  gatekeeper:    { size: 19, weight: 500 }   # its replies, no bubble
  title:         { size: 17, weight: 500 }   # month, start banner
  body:          { size: 15, weight: 400 }   # your replies, fields in conversations, card titles; chat window 17
  button:        { size: 15, weight: 600 }   # primary; quiet is 500; compact (height < 36) is 13
  secondary:     { size: 13, weight: 400 }   # status lines, list rows, settings fields
  row-value:     { size: 15, weight: 400, design: monospaced } # session clock, volume
  caption:       { size: 13, weight: 400, color: muted }
  small:         { size: 12 }                # compact chips and card descriptions
  calendar:      { size: 10-11 }             # weekday headers and cells

rounded:
  cell: 8          # Theme.radius: calendar cells
  card: 22         # Theme.cardRadius: cards, screenshot thumbnails, chat window
  bubble: "20, bottom right 6"
  arch: "top 112 on width 240, bottom 22"
  island: 28       # expanded island bottom corners (8 when collapsed)
  pill: capsule    # buttons, chips, fields, tab bar

spacing:
  steps: [4, 8, 12, 16, 24]
  island-inset: 24    # horizontal padding of header and content
  content-top: 6
  content-bottom: 8
  cards-gap: 8
  columns-gap: 24     # Focus: today and calendar, conversation and arch
  card-padding: 16    # 12 on the Tools and Settings tabs and the failure card
---

## Overview

The island copies the phone app (`sakshy`: `docs/design.md`, `ios/Sakshy/Theme.swift`, read only). Copy its details exactly, not "in the same spirit". Two differences: at the top, around the camera, the island stays pure black (the spots start below the notch behind a 40 pt fade), and everything is scaled down to the island height, which the owner wants unchanged.

It is always dark. There is no colour accent: white marks what is active or primary, grey everything else.

Priorities stay the app's priorities: speed, smoothness, easy to add features. The design system must never cost idle CPU or frame drops: the spots are static.

## Layout

- Expanded island: 700 pt wide, one height for every tab (`IslandModel.contentHeight` = 300, plus notch and the 42 pt tab bar). Don't make the island taller to fit something: make the thing smaller. Check the worst cases (start banner over a screen, a six-week month). Tabs of different height would move the bar away from the cursor and collapse the island.
- Cards only where they group something, and they hug their content: empty space is background.
- Header row = notch height; only feature status badges on the right, the centre is left for the camera.
- Focus: left column 300 pt (status line with round buttons, the countdown card, the main button), calendar on the right without a card. Both columns fill the whole height, with 36 pt header rows and 14 pt under them: spare height goes inside (taller card, taller calendar rows), never into an empty band above or below. The calendar alone stops 12 pt short of the bottom line.
- Gatekeeper: round close button and a centred caption, then the conversation (column up to 440 pt); a Pass or a Hold stands in an arch to the right of it.
- Screenshots: two rows of 180x130 thumbnails, no card around them.
- Tools: two columns of cards («Набор», «Звук»). Settings: «Раскладка» and «Не спать» in a row, «Жесты» under them.

## Components (all in `Theme.swift` unless said otherwise)

- `PrimaryButtonStyle`: white capsule, 40 high (phone: 54), full width. `height: 24/32/36, wide: false` for a button inside a row.
- `QuietButtonStyle`: muted text, no border.
- `RoundButtonStyle`: 32 circle (28 in the mixer, 40 in the chat window), surface with a line border, muted icon. Every icon button is round.
- `ChipStyle`: a choice among several; the selected one has a white border. 24 high, 12 pt; `large: true` (32, 15 pt) for the Gatekeeper tone.
- `segment(_:)` inside `segmented()` (strictness, tab bar): surface capsule, the selected segment filled with `press`.
- `TickScale`: 30 ticks 2 pt wide, 10 high, every fifth 16. Under the big digits instead of a progress bar.
- `userBubble()`, `surface()`, `card(padding:)`, `inputCapsule(height:)` (36 in conversations, 32 in settings), `listRow()` (1 pt separator below), `Haze`.
- `HoldButton` (FocusView): the phone's emergency pass button (36, outlined, muted) filled with `press` while held. Unavailable loses the outline, not the contrast.
- Arch (GateView): gradient `#222224` → surface at 75 %, border `press`; countdown, what it means and until when, «Готово» (primary) or «Закрыть» (quiet).
- Calendar day: studied ≥ half goal = `line` fill; goal reached = accent fill; today = 2 pt ring. Sliders are own capsules (system ones render gray in the inactive panel).
- Chat window: the same background, round buttons around a centred caption, your messages in `userBubble()`, answers as plain 17 pt text (it is a separate window, so it keeps the larger sizes), a capsule field and a round send button.

## Interaction

Press feedback is the phone's: opacity only (0.8 primary, 0.6 others, 0.35 disabled), no scaling. Hover, which the phone does not have, brightens a little (darkens the white button). The cursor stays an arrow (non-activating panel). Screenshot thumbnails: hover = 2 pt accent border + scale 1.03, double-click opens, drag out, context menu.

## Motion

Values tuned by hand; don't change them without being asked:

- Island shape: `IslandView.spring` = `spring(response: 0.38, dampingFraction: 0.8)`.
- Content in/out: `.scale(0.3, anchor: .top) + .opacity`, `easeIn 0.15`; the spots only fade, on the same curve.
- Never animate the window frame; only the SwiftUI shape inside the fixed-size panel.

From the phone: a hold fills linearly and runs back in 0.2 s when released.

## Copy

- Russian, sentence case. No em-dashes in new UI strings.

## Don't

- Add a colour accent or per-feature colours.
- Add shadows, glows or gradients beyond the two spots, the fade under the notch and the arch.
- Add uppercase labels or new radii.
- Put a box around content just to fill space.
- Re-add the "flash on new screenshot" peek.
