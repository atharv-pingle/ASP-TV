# ASP TV — Design System (`DESIGN.md`)

ASP TV follows a **Content-First Darkness** design language tailored for 10-foot Android TV viewing and D-pad remote navigation.

## 1. Color Palette & Surface Elevation
- **Canvas (`background`)**: `#0B0B0D` — Deep OLED charcoal; UI recedes behind channel artwork.
- **Sidebar (`sidebarBackground`)**: `#111216` — Subtle tonal step separating navigation from content.
- **Resting Card (`cardBackground`)**: `#181A20` — Low-noise surface with `1px` hairline border (`rgba(255,255,255,0.06)`).
- **Focused Card (`cardFocusBackground`)**: `#24262F` — Elevated surface with `2px` `#FFFFFF` focus ring and `#38BDF8` glow.
- **Primary Accent (`focusColor`)**: `#38BDF8` — Focus glow, EPG progress bars, and active badges.
- **Live Indicator (`liveGreen`)**: `#30D158` — Live broadcast dot and status pills.
- **Text Hierarchy (WCAG AA 4.5:1+)**:
  - Primary: `#F5F5F7` (100%)
  - Secondary: `rgba(245,245,247,0.82)`
  - Muted: `rgba(245,245,247,0.65)`

## 2. Typography & Readability
- **Minimum body/label size**: `12px` everywhere for 10-foot TV legibility.
- **Section titles**: `15px–18px` Bold/ExtraBold.
- **Card titles**: `13px–14px` SemiBold/Bold (`maxLines: 1–2` with ellipsis).

## 3. Geometry & Iconography
- **Cards**: `16px–18px` rounded corners.
- **Pills & Badges**: Full pill (`999px` radius) for search bar, channel counts, and status chips.
- **Icons**: Consistent Material vector icons (`Icons.*_rounded`) — no OS emojis.

## 4. TV Focus & Interaction Rules
- **Single Active Focus**: Every focusable region owns a dedicated `FocusNode`; `didUpdateWidget` keeps listeners synced so two cards never appear focused simultaneously.
- **Performance**: Wrap animated focus cards in `RepaintBoundary` and expose `Semantics` labels.
