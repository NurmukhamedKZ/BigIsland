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

typography:             # explicit point sizes: macOS text styles are smaller than iOS ones
  countdown:     { size: 76, weight: 300, design: monospaced, tracking: -4 }  # deep time, rest, Pass and Hold
  screen-title:  { size: 34, weight: 600 }   # «Настройки» of Focus
  title:         { size: 22, weight: 500 }   # month, start banner
  gatekeeper:    { size: 22, weight: 500 }   # its replies, no bubble
  body:          { size: 17, weight: 400 }   # your replies, chat window text, fields in conversations, card titles
  button:        { size: 17, weight: 600 }   # primary; quiet is 500; compact (height < 48) is 15
  row:           { size: 16, weight: 400 }   # list rows
  row-value:     { size: 19, weight: 400, design: monospaced } # session clock
  secondary:     { size: 15, weight: 400 }   # status lines, unit lines
  caption:       { size: 13, weight: 400, color: muted }
  calendar:      { size: 11 }                # weekday headers and time in a cell

rounded:
  cell: 8          # Theme.radius: calendar cells
  card: 22         # Theme.cardRadius: cards, screenshot thumbnails, chat window
  bubble: "20, bottom right 6"
  arch: "top 132 on width 280, bottom 22"
  island: 28       # expanded island bottom corners (8 when collapsed)
  pill: capsule    # buttons, chips, fields, tab bar

spacing:
  steps: [4, 8, 12, 16, 24]
  island-inset: 24    # horizontal padding of header and content
  content-top: 8
  content-bottom: 12
  cards-gap: 12
  columns-gap: 24     # Focus: today and calendar, conversation and arch
  card-padding: 16    # 24 for the card with the big countdown
---

## Overview

The island copies the phone app (`sakshy`: `docs/design.md`, `ios/Sakshy/Theme.swift`, read only). Copy its details exactly, not "in the same spirit". The one difference: at the top, around the camera, the island stays pure black, and the spots start below the notch behind a 40 pt fade.

It is always dark. There is no colour accent: white marks what is active or primary, grey everything else.

Priorities stay the app's priorities: speed, smoothness, easy to add features. The design system must never cost idle CPU or frame drops: the spots are static.

## Layout

- Expanded island: 700 pt wide, one height for every tab (`IslandModel.contentHeight` = 400, plus notch and the 50 pt tab bar). Tabs of different height would move the bar away from the cursor and collapse the island.
- Content is large and sparse. Cards only where they group something, and they hug their content: empty space is background.
- Header row = notch height; only feature status badges on the right, the centre is left for the camera.
- Focus: left column 300 pt (status line with round buttons, the countdown card, the main button at the bottom), calendar on the right without a card.
- Gatekeeper: round close button and a centred caption, then the conversation (column up to 440 pt); a Pass or a Hold stands in an arch to the right of it.
- Screenshots: caption and two rows of 200x150 thumbnails, no card around them.
- Tools: two columns of cards («Набор», «Звук»). Settings: «Раскладка» and «Не спать» in a row, «Жесты» under them.

## Components (all in `Theme.swift` unless said otherwise)

- `PrimaryButtonStyle`: white capsule, 54 high, full width. `height: 32/40, wide: false` for a button inside a row.
- `QuietButtonStyle`: muted text, no border.
- `RoundButtonStyle`: 40 circle (32 in dense rows), surface with a line border, muted icon. Every icon button is round.
- `ChipStyle`: a choice among several; the selected one has a white border. `large: true` is the phone size (44, 17 pt, used for the tone); the compact one (30, 13 pt) is for the rows that would not fit the island otherwise (hours, gestures, page tabs).
- `segment(_:)` inside `segmented()` (strictness, tab bar): surface capsule, the selected segment filled with `press`.
- `TickScale`: 30 ticks 2 pt wide, 14 high, every fifth 22. Under the big digits instead of a progress bar.
- `userBubble()`, `surface()`, `card(padding:)`, `inputCapsule(height:)` (40 in conversations, 44 in settings), `listRow()` (1 pt separator below), `Haze`.
- `HoldButton` (FocusView): the phone's emergency pass button (48, outlined, muted) filled with `press` while held. Unavailable loses the outline, not the contrast.
- Arch (GateView): gradient `#222224` → surface at 75 %, border `press`; countdown, what it means and until when, «Готово» (primary) or «Закрыть» (quiet).
- Calendar day: studied ≥ half goal = `line` fill; goal reached = accent fill; today = 2 pt ring. Sliders are own capsules (system ones render gray in the inactive panel).
- Chat window: the same background, round buttons around a centred caption, your messages in `userBubble()`, answers as plain 17 pt text, a capsule field and a round send button.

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
