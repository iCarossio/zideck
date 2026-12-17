# Hanzi design reference

Approved by the owner on 2026-12-15 ("the design looks great"). Canvas: https://claude.ai/artifact/Gda2aScTFNK1SYRs4kgh3C

The files under `screens/` are the source of each mockup screen (HTML with inline styles, 390 x 844 pt). They do not open in a plain browser (they need the canvas runtime): read them for the exact layout, sizes and copy. The SwiftUI screens must match them; where a screen is not drawn, extend the same system.

| Screen | File | Built by |
|---|---|---|
| Today | `screens/Main.dc.html` | `today-screen` |
| Card front | `screens/CardFront.dc.html` | `card-screen` |
| Card back, character | `screens/CardBack.dc.html` | `card-screen` |
| Characters list | `screens/Characters.dc.html` | `characters-screen` |
| Card back, word with sentence and regional variant | `screens/WordBack.dc.html` | `card-screen`, `words-screen`, `variants-ui` |
| Words by category | `screens/Categories.dc.html` | `cat-ui` |

Not drawn (build in the same system): Words list, Settings, the introduction step of a new card, dark appearance, empty and error states.

## Tokens

| Token | Light | Use |
|---|---|---|
| ground | `#FFFFFF` | every screen |
| ink | `#16181D` | text, characters |
| muted | `#5B6270` | pinyin, secondary text, inactive tabs |
| line | `#E4E6EA` | 1 pt borders and dividers |
| soft | `#F4F5F7` | search field, segmented control, info boxes, progress track |
| accent | `#0F766E` | primary buttons, progress, active tab, links, "learned" cells |
| accent tint | `#CFEDE9` | "learning" cells |
| error | `#B42318` | wrong-answer mark |

Dark appearance: derive it in `design-system` (ground near black, ink near white, the accent lightened until white text on it and accent text on ground both keep 4.5:1). The three statuses must differ in lightness, not hue alone.

Type: the system font (SF Pro) for Latin text, PingFang SC for characters. Sizes in points: screen title 34 bold; character on the card front 148; character on the card back 88; word on the card back 56 with pinyin 20; ruby in a sentence 28 with pinyin 13; ruby in a list row 24 with pinyin 12; grid cell 26; primary gloss 20 semibold; body 15 to 17; captions 12 to 13.

Shape and spacing: screen margin 24; gaps 8 / 16 / 24; card radius 16 to 20; buttons 56 high with radius 16; fields 52 high with radius 14; grid cells radius 12 with 8 gaps, 6 columns; every touch target at least 44.

## Components

- Ruby text: each character in its own column, pinyin above in muted, 2 pt gap; the target word of a sentence in accent.
- Primary button: accent fill, white 17 semibold label.
- Grade buttons: four equal columns, label over the next interval; "Good" filled with accent, the others outlined.
- Verdict row: check or cross, a caption ("Your pinyin"), the typed answer in semibold, a short note at the right.
- Play button: 52 pt accent circle for the main pronunciation; 44 pt outlined circle for a regional variant; plain accent icon inside list rows.
- Session top bar: close button, thin progress bar, "3 of 34".
- Tab bar: four tabs with icon and label, the active one in accent.

Numbers shown in the mockup (24 reviews, 120 learned, "about 51%") are placeholders.
