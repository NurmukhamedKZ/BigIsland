---
version: 2
name: BigIsland
description: A black island under the MacBook notch. Black and white, no colour accent, capsules, large-radius cards with a thin border, big digits in SF Mono. Source of truth for values is `Sources/BigIsland/Island/Theme.swift`.

colors:
  canvas: "#000000"     # island background, must match the notch
  bg: "#0C0C0D"         # Theme.bg: windows outside the island (chat)
  surface: "#161617"    # Theme.surface: cards, tab bar
  line: "#2A2A2C"       # Theme.line: borders, dividers, selected and raised fills inside a card
  press: "#3A3A3D"      # Theme.press: hold-button progress, secondary button border
  text: "#F2F2F0"       # Theme.text
  muted: "#98989C"      # Theme.muted: secondary text
  faint: "#66666A"      # Theme.faint: card captions, empty calendar days, week numbers
  accent: "#F2F2F0"     # Theme.accent: primary button, selected tab, progress, day goal
  on-accent: "#0C0C0D"  # Theme.onAccent: text on accent

typography:
  display-clock:  { size: 42, weight: 300, design: monospaced, tracking: -3 }
  session-clock:  { size: 22, weight: 300, design: monospaced, tracking: -1 }
  title:          { size: 17, weight: 600, tracking: -0.374 }
  body-strong:    { size: 14, weight: 600, tracking: -0.224 }
  button:         { size: 13, weight: 600, tracking: -0.12 }
  nav:            { size: 12, weight: 400, tracking: -0.12 }   # tabs (600 when selected), text
  caption:        { size: 11, weight: 600 }                    # card title, faint
  micro:          { size: 10, weight: 400 }                    # weekday and week-number headers

rounded:
  cell: 8          # Theme.radius: calendar cells, text fields inside cards
  thumbnail: 12
  card: 18         # Theme.cardRadius
  chat: 22         # chat window
  island: 28       # expanded island bottom corners (8 when collapsed)
  pill: capsule    # buttons, tab bar, chips

spacing:
  island-inset: 16   # horizontal padding of header and content
  content-top: 6
  content-bottom: 8
  cards-gap: 8
  card-padding: 10
---

## Overview

The island is always dark (`.colorScheme(.dark)`) and the canvas is pure black so it merges with the notch. There is no colour accent: white marks what is active or primary, grey everything else. The style follows the Sakshy project (black and white, SF Mono digits).

Priorities stay the app's priorities: speed, smoothness, easy to add features. The design system must never cost idle CPU or frame drops.

## Layout

- Expanded island: 700 pt wide, one height for every tab (`IslandModel.contentHeight` = 300, plus notch and tab bar). Tabs of different height would move the bar away from the cursor and collapse the island.
- Header row = notch height; only feature status badges on the right, the centre is left for the camera.
- Tab bar: a capsule "bubble" at the bottom (surface + line), four tabs: Фокус, Скриншоты, Инструменты, Настройки. Selected tab = accent fill, on-accent text, weight 600.
- Content sits in cards (`.card()`): surface fill, 1 pt line border, radius 18. «Инструменты» and «Настройки» are `CardsTab`s with a faint caption (icon + name) on each card.
- Screenshots: one card without a caption, two rows of 180x130 thumbnails, horizontal scroll under the card edge.
- Tools: «Набор» is a one-line card (text left, button right), «Звук» takes the rest.

## Components

- Focus settings: header with back and three page chips (Блокировка, Gatekeeper, Общее). The distractor list is two columns of `line` capsules; a pending removal shows its countdown and «Оставить».

- `PillButton`: primary = accent capsule with on-accent label; secondary = `press` outline capsule with text label.
- Chips and segmented options: selected = `line` capsule and text colour, unselected = muted.
- `HoldButton`: `line` capsule filled by `press` while held.
- Calendar day: studied ≥ half goal = `line` fill; goal reached = accent fill; today = 2 pt ring.
- Sliders and progress bars are tinted with accent. System `Slider` and `ProgressView` render gray in the inactive panel, so both are own capsules.
- Chat window: user bubbles and the input field use the card radius (one line reads as a capsule), the new-chat button is a 28 pt surface circle.

## Interaction

All buttons use `PressStyle`: hover = white 10% capsule behind the label plus `brightness(0.12)`; press = `scaleEffect(0.95)`. The cursor stays an arrow (non-activating panel). Screenshot thumbnails: hover = 2 pt accent border + scale 1.03, double-click opens, drag out, context menu.

## Motion

Values tuned by hand; don't change them without being asked:

- Island shape: `IslandView.spring` = `spring(response: 0.38, dampingFraction: 0.8)`.
- Content in/out: `.scale(0.3, anchor: .top) + .opacity`, `easeIn 0.15`.
- Never animate the window frame; only the SwiftUI shape inside the fixed-size panel.

## Copy

- Russian, sentence case. No em-dashes in new UI strings.

## Don't

- Add a colour accent or per-feature colours.
- Add shadows, gradients or glows.
- Add uppercase labels or new radii.
- Re-add the "flash on new screenshot" peek.
