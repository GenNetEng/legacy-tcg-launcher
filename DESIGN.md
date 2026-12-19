# DESIGN.md

Design system for the PTCGO Launcher (native SwiftUI, macOS). Approved layout: `docs/design/mvp-0.2.0-layout.png` (2026-12-17).

## Rationale

- Launcher feel (sidebar of servers, tabs, big Play bar), styled to match the sparklab lab-notebook look (`sparklab/frontend/src/styles.css`, `ptcg.css`).
- Dark only for now. System fonts (SF Pro for text, SF Mono for values). No bundled fonts, no new assets.
- Accessibility: WCAG AA text contrast; status is never color alone (shape + text); every control has an accessibility label; full keyboard navigation; default action = Play.

## Tokens

| Token | Value | Use |
|---|---|---|
| bg | `#0a0e0c` | window, hero (with grid) |
| surface | `#131a16` | sidebar, tab bar, bottom bar, sheets, cards |
| raised | `#1a231e` | selected row, secondary buttons |
| border | `#1c2621` | dividers |
| border-strong | `#2a3730` | control and card outlines |
| text | `#c4d1cc` | body |
| text-strong | `#e4ede8` | titles, values |
| text-muted | `rgba(196,209,204,.65)` | labels, captions |
| primary | `#5a9e8a` | Play, Save, selection bar, links (`#6fb39f` hover) |
| on-primary | `#0a0e0c` | text on primary |
| status-online | `#5a9e8a` | circle |
| status-warn | `#ffd700` | starting (circle), partial (diamond) |
| status-offline | `#e8604c` | circle |
| grid | `rgba(255,255,255,.035)` | 28 pt grid-paper lines on bg |
| mark-copper | `#c98a5a` | SparkLab mark only (icon pins, card borders). Not used for UI controls or text. |
| mark-steel | `#aebfb8` / `#7d918a` | SparkLab mark only (chip body, card edges). |
| mark-die | `#101814` | SparkLab mark only (card back fill). |

Spacing: 4 / 8 / 12 / 16 / 24 / 28 pt. Radius: 6 (controls), 8 (cards, Play), 10 (window/sheet). Control height 30, icon button 28, Play 52.
Type: title 32 semibold (rounded system design stands in for Fredoka), body 13, caption 11, values monospaced 12.

## Brand mark

Approved 2026-12-18: IC chip with three fanned cards, steel and copper, SparkLab coil on the card backs (`docs/design/mvp-0.6.0-icon-final.png`). Source SVGs in `docs/design/icon/` (full art 64 px and up, simplified chip at 32, cards-only glyph at 16 and 22). `tools/make-icon.swift` renders `Resources/AppIcon.icns`. Sidebar header 22 px (cards-only glyph), empty states 84 pt (full art). No lettering, no game imagery.

## Components

- **Button**: one height and radius. Variants: primary (filled primary, Play/Save/Import), secondary (outlined raised, Refresh/Cancel/Choose), ghost (text only, sidebar Import). Disabled = 40% opacity, Play disabled = outlined muted.
- **Segmented control**: Paste / Choose file.
- **Status dot**: one shape per state so it works without color: filled circle online, half-filled circle starting, circle with ✕ offline, diamond partial, hollow circle checking. The state word is also in the tooltip, the accessibility label and the Play tab.
- **Card**: surface, 1 pt border-strong, label caption over value.
- **Field** (Edit tab and import Name only): 30 high, bg fill, border-strong, monospaced value, inline eye for secrets.

## States

Every data-driven view: loading = hollow dot "Checking…" (only with no prior result); offline = red reason box; invalid field = red outline plus message and Save disabled; empty list = "No profiles. Click + to add one."
