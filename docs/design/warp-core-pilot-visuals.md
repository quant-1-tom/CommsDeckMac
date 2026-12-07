# Warp Core: pilot, orbitals and suborbitals (visual and interaction spec)

Design only, with no code. It is concrete enough to implement against `WarpCoreView.swift`, `WarpCoreScene.swift`, `DeckTheme.swift`, `TurnActivityViews.swift` and `CommsFeedView.swift`.

## 0. What the current code means for this design

- `Subagent.parent` holds a **seat ID**. Suborbitals have a sub-agent as their parent, so the core needs a parent kind (seat or sub-agent) or a `depth` field.
- `Subagent.created: TimeInterval` already exists, in seconds since **1970**. It is the clock for the creation animation. Convert it to reference-date time before comparing it with `TimelineView`'s date.
- There is **no "raise budget" action** in the view model. A new `raiseTurnLimit(id:by:)` is needed.
- **Colour clash:** Lumo's `.purple` (0.68, 0.44, 0.98) is almost the same as `brandPurple` (0.55, 0.36, 0.96), the core's colour. §2 covers the fix.
- The detail sheet is shown by `SidebarView` through `model.selectedSubagentID`. The Warp Core sets the same property. Move the `.sheet` to `ContentView` so it also works when the sidebar is hidden.
- Hover already goes through the model (`hoverWarpSeat`). Everything new does the same, because `@State` can't be used.

---

## 1. The core

### 1a. Empty state (no pilot)

```
┌─ ▾ Warp Core ───────────────────────────────── NO PILOT ─┐
│        ·            ·                 ·                  │
│   ·              ╭ ─ ─ ─ ╮                    ·          │
│              ╭─ ─         ─ ─╮      ·                    │
│        ·    ╎    ╭───────╮    ╎                          │
│             ╎    │   +   │    ╎    ← dashed seat ring,    │
│   ·         ╎    ╰───────╯    ╎      turning slowly       │
│              ╰─ ─         ─ ─╯                   ·       │
│        ·         ╰ ─ ─ ─ ╯          ·                    │
└──────────────────────────────────────────────────────────┘
```

- **Core body:** `brandPurple` at 0.35 opacity, so it looks hollow and dim. The radius is `diameter × 0.045`, but never less than **14 pt**, so the core can still be clicked when the strip is 120 pt tall.
- **Inner glyph:** SF Symbol `plus`, white at 0.55, size `coreRadius × 0.9`. The glyph is the invitation, so the strip shows no text.
- **Seat ring:** a dashed circle of radius `coreRadius + 10·scale`, stroked in `brandPurple` at 0.45, 1.5 pt wide, with a 4/4 dash pattern. Its dash phase advances at 8 pt/s, so the ring turns slowly. With Reduce Motion the ring is static.
- **Breathing:** keep the existing idle pulse (`0.035 × sin(t·1.6)`). With Reduce Motion it is off.
- **Planets:** the old seat planets are removed. Connected seats now appear only in the picker.
- **Header pill:** `NO PILOT` in secondary grey. With a pilot, it reads `PILOT · Claude · 3 orbitals` in the pilot's accent colour.

### 1b. Hover on the core

State: `model.warpHover: WarpHoverTarget?` (`.core`, `.orbital(id)`, `.suborbital(id)`, `.overflow(parentID)`) plus `model.warpHoverChangedAt`. These replace `hoveredWarpSeatID`.

- The ring goes to 0.9 opacity and a 2 pt stroke, and its dashes become solid over 0.15 s with easeOut. With Reduce Motion, the change is instant.
- The core body goes up to 0.55 opacity when there is no pilot. With a pilot seated, the halo goes up by 0.15.
- The cursor is `NSCursor.pointingHand`, set while the core is the hit target.
- **Tooltip:**
  - No pilot: "**Choose a pilot**".
  - With a pilot: "**Claude is piloting** · Click to swap".

### 1c. The picker: a popover, not a sheet

A popover suits this better than a sheet:
- It is a quick choice of one item from a short list.
- It doesn't hide the feed.
- It points at what the user clicked.

**Anchor:** a 1×1 clear view placed over the Canvas at `layout.center` with `.position`. Use `arrowEdge: .bottom`, bound to `model.isPilotPickerOpen`. The same picker view can also be anchored to the composer (§6), and `model.pilotPickerAnchor` (`.core` / `.composer`) says which anchor is in use.

```
            ┌──────────────────────────────────────┐
            │  Choose a pilot                      │
            │  The pilot gets your notes and runs  │
            │  the crew.                           │
            ├──────────────────────────────────────┤
            │ (☀) Claude          ● PILOT  ✓  ⓘ   │  ← current pilot
            │ (</>) Codex         ● Ready          │
            │ (⚡) Grok           ● Busy           │
            │ (🔨) Devin                           │
            │      Not connected · Connect…        │  ← disabled, link
            ├──────────────────────────────────────┤
            │  Stand down pilot                    │  ← destructive, only if seated
            └──────────────────────────────────────┘
               width 300, rows 44 pt, padding 12
```

**Each row:**
- A 28 pt circle filled with the agent's accent at 0.16, holding its `symbolName` in the accent colour (the same token as `ActivityCardFrame`).
- The name in `.subheadline.weight(.semibold)`.
- On the right, a presence dot from `presenceColor` plus a short status.
- The current pilot shows a `PILOT` capsule in its accent colour, a check, and an ⓘ button that opens the pilot's details.

**Rows to show:** every CLI-hook seat that can be a pilot. Disconnected seats are listed too, so it is clear why they aren't available.

**Unavailable rows:** drawn at 0.45 opacity and not clickable. The reason sits on a second line in `.caption2`, secondary colour:

| Reason | Text | Action |
|---|---|---|
| Not configured | "Not connected" | "Connect…" → `selectedSection = .accounts` |
| Quota spent | "Out of quota until 14:20" | none |
| Away or offline | "Offline" | none |
| Pull-only (Lumo) | "Can't receive notes directly" | none |
| Currently an orbital | selectable, with the caption "Will be promoted from orbit" | — |

**Behaviour:**
- Choosing a row seats that agent and closes the popover.
- **Swap confirmation, inline:** when a pilot is seated, the row expands to:
  ```
  Swap to Codex?   ◉ Keep Claude in orbit   ○ Dismiss Claude
                                      [Cancel] [Swap]
  ```
  If the current pilot is mid-turn, add "Claude is mid-turn; its reply will still arrive."
- Keyboard: ↑/↓ and Return. Esc closes the popover.

### 1d. The core with a pilot seated

The core stays purple, because it is the reactor. The pilot is shown as a jewel inside it.

```
                 ╭─────────────╮
              ╭──┤  ░░░░░░░░░  ├──╮   ← outer halo = pilot accent 0.35, 6·scale
              │  │ ░ ╭─────╮ ░ │  │
              │  │ ░ │  ☀  │ ░ │  │   ← inner disc = pilot accent, icon white
              │  │ ░ ╰─────╯ ░ │  │
              ╰──┤  ░░░░░░░░░  ├──╯   ← body = brandPurple 0.85
                 ╰─────────────╯
                     Claude            ← caption2 semibold, pilot accent
```

- **Body:** `brandPurple` at 0.85. Radius `coreRadius`, at least 16 pt.
- **Inner disc:** radius `coreRadius × 0.55`, filled with the pilot's accent. The pilot's SF Symbol sits on it in white, at `coreRadius × 0.6` pt.
- **Halo:** the ring that is purple today becomes the pilot's accent at 0.35.
- **Label:** under the core, at `center.y + coreRadius + 14·scale`. It is hidden when the strip is shorter than 160 pt, where the header pill carries the name instead.
- **Pilot working:**
  - The halo pulses (`0.08 × sin(t·4.2)`). The body and disc stay still, which keeps the icon readable.
  - No expanding ring: the ripple pulse is gone from the pilot (and from every orbital). Work shows through the orbitals' spin instead (§2a).
  - With Reduce Motion, there is no pulse. The halo stays at 0.7, and three static 2 pt dots sit after the label.

---

## 2. Orbitals (agents started by the pilot)

### 2a. Layout for 1–5 orbitals

Use **one shared orbit**, replacing the current eccentric per-planet orbits. The orbit is an **ellipse**, because the strip is wide and short:
- `ry = diameter × 0.34`
- `rx = min(width × 0.40, ry × 1.9)`

Slots are spaced evenly at `-π/2 + 2π·i/n`. Each body then turns around the pilot by its own extra angle on top of its slot, integrated from an `OrbitMomentum` kept per agent id:
- **Floor:** 0.035 rad/s, about one turn every 3 minutes. A new body starts here, and idle or failed bodies drift at it.
- **Spin-up:** while the agent is working, its speed rises at 0.0025 rad/s² up to a **cap of 0.55 rad/s**, so the longer it works the faster it circles.
- **Spin-down:** while idle or failed, its speed decays at 0.008 rad/s² back to the floor, never below it.
- Each frame's step is clamped to 0.1 s. The angle moves by the new speed × that step. There is no shared ring rotation on top of it, so bodies never drift twice. State for a body that leaves is dropped.
- Suborbitals follow the same rule. Rings and slots are assigned as before.
- With Reduce Motion, nothing advances and every body sits on its even slot. The orbit path is stroked at white 0.06, 1 pt.

```
n=1          n=2              n=3              n=5
   ●          ●                  ●                 ●
  (◉)       (◉)            ●   (◉)   ●        ●   (◉)   ●
             ●                                  ●     ●
```

**Re-slotting:**
- When an orbital is added or removed, each slot lerps from its old angle to its new one over **0.6 s** with easeInOut (shortest angular path). With Reduce Motion, slots snap.
- The store keeps `previousAngles`, `angles` and `slotsChangedAt` (§7).

**More than 5 orbitals:** n is not capped. Each orbital beyond 5 shrinks the bodies by `×0.85`.

### 2b. Sizes (`scale = diameter / 420`)

| Body | Radius | Floor | Hit radius |
|---|---|---|---|
| Core | `0.045·d` | 14 pt (16 pt seated) | body + 6 pt |
| Orbital | `13·scale` | 7 pt | body + 8 pt |
| Suborbital | `4.5·scale` | 3 pt | body + 6 pt |

### 2c. Colour, shape and labels

- **Fill:** the accent of the orbital's **kind**, from `DeckTheme.seatColor(agent.target)`. A Codex orbital is cyan and a Grok orbital is pink.
- **Highlight:** a 1 pt arc at white 0.35, from 200° to 280°, so the body reads as a sphere.
- **Glyph:** the kind's SF Symbol in black at 0.55, `radius × 1.0` pt. It is drawn only when the radius is at least 9 pt.
- **Lumo fix:** every orbital gets a 1 pt white rim at 0.25. Lumo gets 1.5 pt at 0.6, so it doesn't blend into the purple core.
- **Shape rule:** orbitals are **circles** and suborbitals are **diamonds**.
- **Label:**
  - The one-word `agent.name` in 10 pt medium, white 0.75, centred `radius + 9·scale` below the body.
  - For orbitals in the lower part of the ellipse (`sin(angle) > 0.3`), the label goes **above** the body.
  - At strip heights under 170 pt, labels show only on hover and for the pilot.

### 2d. States

| State | Body | Extra | Reduce Motion |
|---|---|---|---|
| **Working** | accent at 1.0 | Spins up around the pilot (§2a). The expanding ripple pulse is gone. Plus a **3-dot arc**: three 2 pt dots on an arc at `radius + 5` above the body, using `ThinkingDots.wave` with the same 0.9 rad phase step. | On its even slot, no spin. The dots are still at 1.0. |
| **Idle** | accent at 0.55 | Brightness drifts ±0.05 over 4 s | Flat 0.55 |
| **Failed** | accent at 0.35, lerped 50% toward grey | A 1.5 pt red ring at 0.85 and an `xmark` badge (7 pt red disc) at the upper right (45°). **One** shake when the state changes: x offset `3·sin(t·40)·(1 − t/0.35)` over 0.35 s. | No shake |

**Budget sweep, in every state:**
- A 1 pt arc at `radius + 2.5` in the accent colour at 0.5.
- It sweeps `turnsLeft / turnLimit × 360°`, clockwise from 12 o'clock.
- It turns amber (`presenceColor(.spent)`) when `turnsLeft ≤ 1`.

---

## 3. Suborbitals (agents started by orbitals)

```
             ◆                      ← suborbital (diamond) on a dim mini-ring
         ·       ·
       ◆    (●)    ◆               ← orbital (circle, kind colour, glyph)
         ·  Rook  ·                ← label
             ◆
```

- **Shape:** a diamond filled with the kind's accent, with a 0.75 pt white rim at 0.7. Failed suborbitals get a red rim and no badge.
- **Mini-orbit:**
  - Radius `r_sub = orbitalRadius + 9·scale`.
  - The ring is stroked in the **parent's** accent at 0.25, 0.75 pt.
  - Suborbitals are spaced evenly at `2π·j/m + phase_i`.
- **Rotation:** the same momentum rule as orbitals (§2a): 0.035 rad/s floor, spinning up toward 0.55 rad/s while working and decaying back while idle or failed.
- **Phase offset:** each orbital's mini-system starts at `phase_i = i × 0.7` rad, so the diamonds of neighbouring orbitals don't line up.

**Readability with 5 orbitals × 5 suborbitals:**
- **Spacing:** neighbouring orbitals are at least about 85 pt apart at d = 420, and mini-orbits need about 53 pt, so they fit. Clamp `r_sub = min(r_sub, 0.42 × distance to the nearest orbital)`.
- **Collapse rule:** with **more than 4** suborbitals, **or** when `r_sub < orbitalRadius + 4`:
  - Draw 3 diamonds and a "+n" badge (8 pt, white 0.7) on the mini-ring.
  - Hovering the badge lists all of them. Clicking it opens the orbital's detail sheet.
- **Labels:** none, except in hover tooltips.
- **States:**
  - Working: scale pulses `1 → 1.25 → 1` over 1.1 s, phase-shifted by index. With Reduce Motion it is static at 1.0.
  - Idle: 0.55 opacity.
  - Failed: red rim.

---

## 4. Animations

All times are in seconds, measured from a timestamp kept in the store (§7).

### 4a. Creating an orbital: ejection (1.1 s)

```
 t=0.00          t=0.15            t=0.55              t=0.80         t=1.10
  (◉)●  ──▶     (◉)  ·✦         (◉)      ✦·····      (◉)    ✺●       (◉)    ●
 core charges    spark leaves     arc out to slot      flare at slot   settled
```

| Phase | Time | What happens | Easing |
|---|---|---|---|
| 1. Charge | 0.00–0.15 | The core's halo swells to 1.3× its width, and its opacity rises from 0.35 to 0.8 in the **new orbital's accent colour** | easeOut |
| 2. Eject and arc | 0.10–0.70 | A spark (radius `4·scale`: a white core plus 3 accent glow rings at 0.5/0.25/0.1) travels a quadratic Bézier. It starts at the core rim, passes a control point placed outward and rotated +25° in the orbit's direction, and ends at the slot's **current** position, because the slot is moving. A trail of 6 dots is sampled at `p − k·0.03`, with opacity `0.5·(1 − k/6)`. | easeOutCubic `1−(1−x)³` |
| 3. Flare | 0.65–0.95 | An accent ring expands from `radius` to `radius + 22·scale`, opacity 0.9→0. At the same time the body scales 0 → 1.15 → 1.0. | ring easeOut; body easeOutBack (s = 1.4) |
| 4. Label | 0.85–1.10 | The name fades from 0 to 0.75 and moves up 4 pt | easeOut |

**Suborbitals:** the same sequence at 60% scale and **0.7 s**. The spark launches from the parent orbital, and there is no charge phase.

**Reduce Motion (0.3 s):**
- No spark, trail or motion.
- The body fades in at its slot, opacity 0→1, with no scale change.
- One static accent ring at `radius + 8` fades from 0.6 to 0.
- The label is visible from the start.

### 4b. Closing: implode (0.8 s)

| Time | What happens | Easing |
|---|---|---|
| 0.00–0.20 | The body brightens toward white 0.8. The label fades out. | easeOut |
| 0.20–0.70 | The body shrinks 1→0.2 while its centre moves in a straight line to the core. Its suborbitals fold into it first, finishing 0.15 s earlier. | easeInCubic `x³` |
| 0.65–0.80 | The core's "swallow" pulse: radius +6% for 0.15 s, in the accent colour of the agent that closed | easeOut |

- **Closing a failed body:** no white flash, and the swallow pulse is grey.
- **Reduce Motion:** a 0.25 s opacity fade where it sits. Then the remaining slots snap to their new angles.

### 4c. Hot-swapping the pilot (1.4 s)

The owner chooses "keep the old pilot in orbit" (the default) or "dismiss" in the picker.

**Case A: the old pilot becomes an orbital**

```
 0.00–0.35  The old jewel lifts out: scale 1→0.8, moves to the core rim. The halo
            fades from the old accent to neutral purple.
 0.30–0.90  The old jewel follows the ejection Bézier (§4a) to a new slot and
            becomes a full orbital (flare in the old accent).
 0.50–1.10  The new pilot comes in. From orbit: it moves from its slot to the core
            (easeInOutCubic) and shrinks to jewel size. From the roster: it fades
            in at the centre, scale 0.4→1.
 1.05–1.40  Seat lock: the halo fades to the new accent while one 1.5×-size ring
            expands from the core. The label cross-fades.
```

**Case B: the old pilot departs**
- From 0.00 to 0.35, the old jewel lifts out as in Case A.
- From 0.30 to 0.80, it flies straight toward the nearest edge of the strip and fades out (easeIn).
- The existing orbitals **stay** and are adopted by the new pilot. Their mini-orbits don't move, and each gives a 0.2 s blink in the new pilot's accent.

**Reduce Motion:**
- The jewel's colour and icon cross-fade over 0.3 s.
- In Case A, the old pilot appears in orbit using the Reduce Motion version of §4a.
- In Case B, it simply disappears.

---

## 5. Interaction

### 5a. Hit testing

`layout.hit(at:)` checks the smallest bodies first: suborbital or "+n" badge, then orbital, then core. It uses the hit radii in §2b. With at most 31 bodies, a linear search is fine.

### 5b. Click

| Target | Action |
|---|---|
| Core, no pilot | Open the pilot picker |
| Core, pilot seated | Open the picker in swap mode (current pilot checked) |
| Core, ⌥-click | Open the pilot's detail sheet |
| Orbital or suborbital | `model.selectedSubagentID = id` → the existing `SubagentDetailView` |
| "+n" badge | The parent orbital's detail sheet, scrolled to its sub-agents |
| Empty space | Clear the selection |

- **Selected body:** a 1 pt white ring at 0.8, at `+3·scale`.
- **Opening the pilot's details:** the core's main click goes to the picker, because that is the action the owner asked for. The pilot's details are reached by:
  - ⌥-click on the core
  - the ⓘ button on the picker's pilot row
  - "About Claude (pilot)…" at the top of the core's right-click menu

  The pilot sheet is a variant of `SubagentDetailView`. It shows the seat's status, the current turn and elapsed time, and its orbitals as a list whose rows open their own sheets.

### 5c. Hover tooltips

The tooltip reuses `hoverCard`, with a border in the body's accent colour.

**Placement:**
- Near the body, offset 14 pt toward the strip's centre and clamped inside the strip.
- When the strip is under 170 pt tall, it is pinned bottom-leading, as today.

```
┌──────────────────────────────┐
│ ● Rook · Codex               │  name + kind (accent)
│ orbital of Claude            │  parentage (secondary)
│ "Refactor the sync queue…"   │  currentTask, 2 lines max
│ ▮▮▮▮▮▯▯▯  5 of 8 turns left │  budget bar, 6 pt tall segments
│ Working · 42s                │  state + elapsed
└──────────────────────────────┘
```

- **Failed:** the state line reads "Last task failed" in red.
- **Suborbital:** the parentage line reads "suborbital of Rook".
- **"+n" badge:** a list of the hidden suborbitals, each with its name, kind and state.
- **Core:** see §1b.

**Timing:** the tooltip appears after a 0.25 s hover delay, so it doesn't flicker while the mouse passes over. Compare `warpHoverChangedAt` with now. The tooltip itself is a SwiftUI overlay, not a Canvas drawing, because the TimelineView already redraws every frame.

### 5d. Right-click menu

A Canvas has no per-shape context menu. Put `.contextMenu` on the Canvas and build its contents from `model.warpHover`. `onContinuousHover` keeps that current, so the menu matches what is under the cursor.

- **Orbital or suborbital:**
  - Show Details
  - Raise Budget ▸ +3 turns / +5 turns / +10 turns. This needs a new `model.raiseTurnLimit(id:by:)`.
  - Close Rook. It is destructive, and an alert confirms it if the agent is working or has suborbitals ("Closes Rook and its 2 suborbitals").
- **Core with a pilot:** About Claude (pilot)… · Swap Pilot… · Stand Down Pilot.
- **Core with no pilot, or empty space:** Choose Pilot…

### 5e. Accessibility

Canvas is invisible to VoiceOver. Add `.accessibilityChildren { … }` with one element per body:
- "Claude, pilot, working"
- "Rook, Codex orbital of Claude, working, 5 of 8 turns left"

Each element has `accessibilityAction`s: Show Details, Raise Budget, Close. The core also has Choose Pilot. State changes post `AccessibilityNotification.Announcement`, for example "Rook launched", "Rook closed" and "Codex is now the pilot".

---

## 6. The feed and composer

### 6a. The "To:" line

The recipient chips are replaced by one fixed line:

```
To:  ( ☀ Claude · pilot  ⇄ )                         Quiet ☐   Local ☐
     └ capsule: pilot accent 0.24 fill, 0.8 stroke ┘
```

- **Capsule contents:** the pilot's icon, its name, a dim "· pilot", then `arrow.left.arrow.right`.
- **Click:** opens the same pilot picker, anchored here with `arrowEdge: .top` (`pilotPickerAnchor = .composer`).
- **Text field:** the placeholder reads "Message Claude…".
- **Recipients:** `model.composerRecipients` becomes computed as `[pilotID]`. `toggleComposerRecipient` is no longer used by the composer.
- **Help text:** "Your notes go to the pilot. Click to swap pilots."

### 6b. No pilot

```
To:  ( ◌  No pilot )   Choose one in the Warp Core ↑
┌───────────────────────────────────────────┐  ┌────────┐
│ Choose a pilot to start…                  │  │  Send  │ ← disabled
└───────────────────────────────────────────┘  └────────┘
```

- **Capsule:** dashed, in secondary grey. Clicking it opens the picker.
- **Hint:** "Choose one in the Warp Core ↑" is a plain button. Clicking it:
  1. sets `warpStripCollapsed = false`
  2. sets `model.warpCoreAttention = Date()`, so the core plays its hover highlight and one outward ring over 0.6 s
  3. opens the picker anchored on the core
- **Text field:** stays editable, so a draft is kept. `canSendDraft` is false and Send is drawn disabled, using `cardBackground` and secondary text as today.
- **Empty feed:** the icon becomes `circle.dashed` and the copy reads "Click the core above to choose a pilot." Remove "Load Sample Crew Flow", or keep it under a secondary style.
- **Collapsed strip with no pilot:** the `NO PILOT` header pill gives one gentle opacity blink every 60 s. With Reduce Motion it doesn't blink.

### 6c. What the feed shows

- The owner's notes to the pilot.
- The pilot's replies to the owner.
- One working card.

Traffic between agents is not shown. It stays in the Delivery Inspector and in each agent's detail sheet.

### 6d. The working card as a tree

There is one **grouped card** at the foot of the feed, replacing the separate `GrokTurnRow` and `SubagentActivityCard` stacks.

```
┌──────────────────────────────────────────────────────────┐
│ (☀)  Claude  is working          • • •   1m12s  4 steps  │  pilot row (TurnActivityCard layout)
│      Reading WarpCoreView.swift                          │
│  ├─ (</>) Rook   Codex          • • •   42s   5/8        │  orbital row, 24 pt indent
│  │       Refactor the sync queue…                        │
│  │   └─ ◆ Ash    Grok           • • •   10s   2/3        │  suborbital row, 48 pt indent
│  ├─ (⚡) Vex    Grok           ⏸ idle         3/5        │  idle, shown at 0.5 opacity
│  └─ ✕ Wren  Codex              Failed · details          │  red, clickable
└──────────────────────────────────────────────────────────┘
```

- **Pilot row:** today's `TurnActivityCard` layout: icon disc, name in accent, `ThinkingDots`, elapsed time, steps, activity line and reasoning preview.
- **Orbital and suborbital rows:**
  - One compact line: a 20 pt icon disc (suborbitals get a 10 pt diamond), the name in the kind's accent, the kind in secondary, `ThinkingDots` (scaled to 0.8), elapsed time, then `turnsLeft/turnLimit` in monospaced digits.
  - A second line holds `currentTask`, truncated to 1 line.
- **Indentation:** 24 pt per depth level. The tree guides are 1 pt `subtleBorder` lines drawn with a `Path` in each row's background. Don't use text glyphs for them.
- **Which rows appear:**
  - Working and failed agents always appear.
  - Idle orbitals appear only while one of their siblings is working.
  - When the pilot is idle and nothing is working, the card disappears. A failed agent with nothing else running stays as a single-row card until it is dismissed with the × on its row or closed.
  - Above 8 rows, show the first 8 and a "+n more · show in Warp Core" link.
- **Row click:** sets `selectedSubagentID`, which opens the sheet. It also sets `model.warpPing = (id, Date())`, so the body in the core shows a 0.5 s ring.
- **Reduce Motion:** `ThinkingDots` already handles it. Rows appear and disappear with `.opacity` only, without `.move(edge:)`.
- **Accessibility:** each row is its own element: "Rook, Codex orbital, working, 42 seconds, 5 of 8 turns left".

---

## 7. Implementation notes (Canvas and TimelineView, no `@State`)

### 7a. Animations as pure functions of time

Each animation is a **pure function of `(now, timestamps)`**. The model publishes the timestamps, and the Canvas interpolates.

```
WarpBody (CommsDeckCore, Equatable & Sendable)
  id, kind (seat id), name
  depth            // 1 = orbital, 2 = suborbital
  parentID         // pilot seat id or a sub-agent id
  status, turnsLeft, turnLimit, currentTask
  appearedAt: TimeInterval      // reference-date seconds; derived from Subagent.created
  closedAt: TimeInterval?       // set on close; purged after 0.8 s
  statusChangedAt: TimeInterval // drives the failed shake and state cross-fades

PilotState
  pilotID: String?
  seatedAt: TimeInterval
  previousPilotID: String?
  previousPilotFate: .orbit | .depart     // cleared after 1.5 s

SlotState
  angles: [String: Double]
  previousAngles: [String: Double]
  changedAt: TimeInterval

View-model attention markers
  warpCoreAttention: Date?
  warpPing: (id: String, at: Date)?
  warpHover: WarpHoverTarget?
  warpHoverChangedAt: TimeInterval
  isPilotPickerOpen: Bool
  pilotPickerAnchor: .core | .composer
```

**The draw:**
- `age = now − body.appearedAt`
- `p = clamp(age / 1.1, 0, 1)`
- The value for each phase is `ease(remap(p, phaseStart...phaseEnd))`.
- Once `age > 1.1` (or `> 0.3` with Reduce Motion), the draw takes the cheap "settled" path.

**Put the maths in `WarpCoreScene` (CommsDeckCore)** so it is unit-testable with fixed `now` values:
- `slotAngle(id:now:)`
- `orbitalPosition(id:now:size:)`
- `ejection(age:) → (sparkPoint, trail, flare, bodyScale, labelAlpha)`
- `implode(age:)`
- `swap(age:fate:)`

The view only fills and strokes.

**Timestamp rules:**
- **Startup:** don't replay animations for bodies that existed before launch. On restore, set `appearedAt = launchTime − 10`.
- **One clock:** use `Date().timeIntervalSinceReferenceDate` everywhere. `Subagent.created` is seconds since 1970, so convert it, or every age is off by 31 years.
- **Removal:** the model keeps closed bodies in the published array until `closedAt + 0.8`, then purges them. Purge lazily on the next publish, or with a single `Task.sleep(0.8)`.
- **Status changes:** set `statusChangedAt` only when a status actually changes, not on every republish.

### 7b. State without `@State`

| Need | Where |
|---|---|
| Hover target and when it changed | view model |
| Picker open and anchor | view model (the popover binds to it) |
| Selected body | `selectedSubagentID` (existing) |
| Attention and ping markers | view model |
| Strip collapsed and height | `@AppStorage` (existing) |
| Resize drag | `@GestureState` (existing) |

### 7c. Performance

- **Pause when nothing moves.**
  - Use `TimelineView(.animation(minimumInterval: interval, paused: !needsFrames))`.
  - `needsFrames` is true when any body is working, any `age < 1.5`, a body is closing, a swap is in flight, or attention/ping is younger than 0.6 s.
  - With Reduce Motion off and nothing else happening, the slow rotation still needs frames, but at a low rate: `minimumInterval = 1/15`.
  - With Reduce Motion on and nothing changing, stop the clock entirely. The scene still redraws when the model publishes.
- **Frame-rate cap:** `1/30` normally. Use `nil` (display rate) only while an ejection, implode or swap is running.
- **Skip work when hidden:** skip the reactor when the strip is collapsed (already true) and when the window isn't visible.
- **Build the scene once per frame,** at the top of the TimelineView closure, and pass it to every draw function and the hover card. Today `scene` is a computed property that is evaluated several times per frame.
- **Text and symbols:**
  - Resolve labels once per name per frame with `context.resolve(Text…)`, at most 30.
  - Use `Canvas(symbols:)` with tagged SF Symbol views, looked up by `context.resolveSymbol(id:)`. That is cheaper than building a new `Image` every frame.
- **Glows:** draw them as 2–3 strokes of decreasing opacity. Avoid `addFilter(.blur)` and shadows at 60 fps.
- **Stars:** move them to a separate static `Canvas` behind the animated one, so they redraw only when the size changes.
- **Hit testing:**
  - Cache the last drawn layout in the model as a non-`@Published` property, so hits match what is on screen.
  - Hit testing is linear over at most 31 bodies on each hover event, which is fine.
  - Don't publish hover changes unless the target actually changed.

---

## Assumptions

- Only CLI-hook seats can be pilots, so Lumo can't.
- There is one pilot at a time.
- Orbitals are `Subagent`s whose parent is the pilot seat. Suborbitals need a new parent kind (a sub-agent) in the core model.
- Clicking the core always opens the picker. The pilot's details are reached by ⌥-click, the picker's ⓘ button and the context menu.
- On a swap, the default is "keep the old pilot in orbit", and the existing orbitals are adopted by the new pilot.
