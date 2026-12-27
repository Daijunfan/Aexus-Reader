# User Dissatisfaction Pattern Ledger (Audit Focus Guide)

> **Purpose**: Distills recurring real-world pain points reported by the product owner across versions so every code auditor and real-user tester hunts **real high-impact defects** instead of trivial nitpicks. Every audit round MUST proactively probe all 6 pattern families below.

## Pattern 1 — Core Daily Operations Broken or Missing on Sibling Formats / Modes
- **Past Real Failures**:
  - PDF `single` / `spread` modes ignored two-finger horizontal swipe (`deltaX`) and wheel paging because a format whitelist only included `epub`/`markdown`.
  - Bottom progress slider & immersive locator could not be dragged in macOS WKWebView due to `setPointerCapture` on native `<input type="range">`.
  - EPUB / Markdown / TXT could not zoom via pinch, `Cmd+Wheel`, `Cmd+`/`Cmd-`/`Cmd+0`, menus, or appearance controls.
  - Study Set lacked lasso selection; freehand lasso cropped to rectangle instead of preserving polygon transparency; lasso outline vanished immediately on `pointerup`.
  - MindMap `Sibling` / `Child` buttons spawned nodes instead of acting as mutually exclusive mode toggles; node-into-node drag broke; keyboard arrows could not reach all nodes in some skeletons.
  - Pasting complex Markdown into notes caused `Cmd+A` to select only a partial region.
- **How Auditors Must Hunt Similar Bugs**:
  - Never test only the "happy default mode" (e.g. vertical PDF). Test **every format** (PDF, EPUB, Markdown, TXT) × **every layout mode** (Continuous, Single, Spread, Immersive, Standalone, Study Split) × **every input device** (real mouse drag, horizontal/vertical wheel, keyboard shortcuts, toolbar clicks, context menus).

## Pattern 2 — Popovers, Menus, Modals & Toolbar Controls Misplaced, Unclosable, Duplicated, or Hidden
- **Past Real Failures**:
  - Popovers/menus could not be dismissed by clicking outside or pressing `Escape`, or closed and immediately reopened on second click.
  - Cold-start lazy routes broke popover CSS, dropping menus to the bottom-left and pushing headers offscreen.
  - Floating menus overlapped HUD bars, flipped over window traffic lights, showed transparent bleed-through backgrounds, or got clipped mid-icon/mid-text.
  - Duplicate toolbar buttons (rectangle + lasso + dropdown simultaneously); obscure icon (`I` letter instead of mouse pointer); permanent Settings & Update hidden inside top overflow menu; annoying confirmation dialog on single-click reversible delete.
  - Switching tabs or picking a mode left keyboard focus trapped on buttons/tabs instead of returning to the workspace.
- **How Auditors Must Hunt Similar Bugs**:
  - Click every toolbar button, dropdown, right-click menu, and modal in both **Light & Dark** themes and **cold-start routes**. Verify: exact anchor alignment, solid opaque surface, zero clipping/overlap, single-click outside & `Escape` dismissal, second-click toggle close (no flash-reopen), and immediate keyboard focus return after closing.

## Pattern 3 — Visual Jitter, Flicker, Scrambled Layout & Large-Document Performance Collapse
- **Past Real Failures**:
  - 500+ section outline jittered violently and lagged due to unvirtualized DOM, `rAF` scroll-fighting, active font-weight line-wrap shifts, and `updatedAt` progress saves wiping the outline back to loading/top.
  - Clicking an outline item flashed the PDF page white/blank and jumped the excerpt HUD to the bottom.
  - Outline hierarchy was flat/scrambled, showed raw `&amp;` HTML entities, over-indented narrow split panels into 1-char vertical columns, lost collapsed state across tabs, and forced sniper-clicking a tiny arrow to collapse.
  - Deleting a mind map node flew diagonally toward the parent and yanked the camera back to root.
  - Switching Light → Dark live failed WKWebView repaint (dark text on dark background); light-theme rounded white cards showed subpixel black corner dots.
- **How Auditors Must Hunt Similar Bugs**:
  - Test with **large realistic payloads** (500–1000+ page / 500+ TOC PDF, multi-chapter EPUB with tables/code/images, long Markdown, dense 40+ node multi-skeleton MindMap). Inspect **mid-transition frames**, **live theme toggling**, and **narrow split-pane widths**, not just idle static screenshots.

## Pattern 4 — Broken Cross-Module Sync & OS Boundary Failures
- **Past Real Failures**:
  - Deleting a mind map node failed to delete the corresponding highlight/row in the document, or unexpectedly switched the active document tab.
  - Outbound PDF drag from Library/Tabs failed to drop into external OS apps (Chrome, QQ, WeChat, Finder).
  - macOS Retina 2x drag-drop coordinates were halved, missing target folders in Library.
  - In-app updater coupled to workspace dirty state; split databases lost books.
- **How Auditors Must Hunt Similar Bugs**:
  - Verify **both directions** of every linked action (Create → Sync → Delete → Undo → Redo → Reload) and verify OS/WebView boundary assumptions (Retina 2x coordinates, native menus, WKWebView CSS/input quirks, cross-platform macOS & Windows behavior).

## Pattern 5 — Ugly / Cheap / Inconsistent Visual Craft
- **Past Real Failures**:
  - Unstyled bare-text buttons in modals/drawers; oversized/stretched dialogs (`AppUpdateModal` full-height clipping version badge); awkward orphan-character line wraps in layout popovers; cluttered clipart aesthetics; uneven padding, clipped badges, low-contrast dark-mode inputs/placeholders.
- **How Auditors Must Hunt Similar Bugs**:
  - Inspect full-window Retina screenshots in **both Light and Dark themes** with ruthless product-design taste: flag every ugly/unstyled control, cramped alignment, clipped text, low contrast, jarring visual inconsistency, or awkward empty space — with concrete screenshot proof.

## Pattern 6 — False-Positive / Useless "Noise" Reports (Strictly Forbidden)
- **Do NOT waste rounds on**:
  - Style-only bikeshedding, theoretical edge cases that cannot occur in real usage, speculative security/copyright lectures, or code refactors that have zero user/stability/maintainability benefit.
  - Every reported issue MUST have **concrete proof** (exact repro steps + observed failure/screenshot for UI/UX, or exact `file:line` + concrete trigger/impact for code) and MUST be **ranked strictly by severity (`P0` > `P1` > `P2`)**.
