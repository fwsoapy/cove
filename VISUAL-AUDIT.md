# Cove 1.5 visual audit

`scripts/audit.py` runs on a GitHub macOS 15 runner. It installs Cove from the DMG, drives it into each state, takes a screenshot, and asks the shell to check the screen. The 1.3 pictures and contact sheets are in `docs/screens/audit-1.3/`. The new 1.4 screens are in `docs/screens/audit-1.4/`, and the 1.5 screens, with contact sheets of every audit picture from the final run, are in `docs/screens/audit-1.5/`. `layout.json` there holds what the checker found on each screen.

## What was captured

- Lock screen: empty, typing, wrong password, the wrong-password shake, lockout.
- First launch wizard. The DMG window.
- Main window at 800×500, 1280×800 and 1440×900, each with:
  - 1, 5 and 30 tabs, and long titles.
  - Sound and mute icons, a tab group, split screen.
  - The vertical sidebar, open and folded.
  - The address pill with a long URL, focused, and starred with its toast.
  - The site popover.
  - The toolbar switches on and off.
- New tab page with no top sites and with many.
- Bookmarks bar with a folder, and the folder's dropdown open.
- All 13 settings sections.
- Command bar: empty, many results, no results, long text.
- Screenshot overlay and thumbnail.
- Update notices on the new tab page and in settings.
- New in 1.4:
  - Lock screen while someone watches the screen ("Unavailable right now").
  - Settings → Lock and Security scrolled to Remote Watch Guard, and Settings → Tabs.
  - Sleeping tabs in the tab strip at all three sizes.
  - Command bar with tab results only ("t ") and with tabs above other results.
  - The bookmark folder dropdown moved through with the arrow keys.
  - From the 1.4 feature run: the taken-shortcut warning, the sleeping tab pills and the command bar's tab rows.
- New in 1.5 (from `scripts/e2e15.py`):
  - The toolbar layout at 800×500, 1280×800 and 1440×900, with horizontal and vertical tabs.
  - Full screen: toolbar hidden, revealed at the top edge, "Always show the toolbar", a new tab, split screen, after Mission Control, and page full screen.
  - The menu bar at first start, locked, open and locked again.
  - The icon sheet: every toolbar and pill icon at 16, 20 and 24 pt, 1× and 2×, plain and filled.
  - Settings, Extensions with the network check table, and pages with each VPN on.
- The lock screen, main window, settings and command bar again with Reduce Motion, Reduce Transparency and Increase Contrast on, and again in the system's dark appearance.

## How it was checked

The shell's `audit` command walks every Cove window. It reports:

- Text cut off with no ellipsis.
- Wrapped text taller than its box.
- Contrast below 4.5:1 (3:1 for text 18 pt and up), using the window's own light or dark look.
- Bitmap icons drawn larger than their pixels.
- Controls VoiceOver cannot name or reach.
- Controls that overlap.

The new tab page reports sideways scrolling, cut-off text, overlap and contrast from inside the page. I also looked at every picture myself.

## Found and fixed

| Problem | Where | Fix |
|---|---|---|
| VoiceOver skipped every Cove control: toolbar buttons, tab pills, switches, address pill, bookmarks, settings sections, command bar rows | all windows | Controls with a role and a name now count as VoiceOver elements (`HoverView`) |
| A row's text ran under the control on its right | Settings: Delete history (both rows), Lunch menu page, Screenshot default mode | Row text now ends 12 pt before the control and keeps that gap when the window resizes |
| Short toasts were cut ("VPN…", "Already in bookma…") | toasts | The toast is sized from its label's real width |
| A faint square edge showed around rounded panels | toasts, popovers, command bar | The blur view gets a rounded mask, so the blur and shadow follow the corners |
| A long bookmark folder showed 3 of 24 items in a tall empty panel | folder dropdown | The dropdown scrolls |
| The macOS microphone prompt covered every picture after a test page played sound | test runner only | The audit answers it before it starts. The engine asked when a test page played sound; Cove's own code never uses the microphone. |
| 1.4: Two identical "Tab asleep" toasts stacked when two tabs were put to sleep one after another | toasts | The same message replaces the one still showing |
| 1.4: The folder dropdown cut titles to a few words ("A bookmark wit…") to make room for the address | folder dropdown | Titles only, as other browsers do, and the dropdown is 340 pt wide instead of 300 |
| 1.4: No picture showed the Remote Watch Guard settings, which sit below the fold | audit | The audit scrolls Lock and Security to the end for `settings-guard.png` |
| 1.5: In full screen the engine added its own tab row and address bar next to Cove's | full screen | The engine's full screen toolbar and overlay windows are hidden on every event loop pass while a window is in full screen; Cove's toolbar slides away and comes back at the top edge |
| 1.5: Tabs and controls shared one row | toolbar | Tabs alone on row 1; navigation, address, switches, extensions, split and star on row 2; bookmarks on row 3 |
| 1.5: The extensions, VPN and ad blocker icons needed redrawing | toolbar | Redrawn, and checked on the icon sheet at both scales |
| 1.5: The sound icon animated like an equalizer | tab pills | One still speaker glyph |
| 1.5: A magnifier from the engine sat in the menu bar | menu bar | The shell hides any status item the engine adds |
| The checker read system colours in light mode on dark windows and reported 46 false contrast failures | checker | Colours are read with each window's own look; AppKit's own button and title text is skipped |

Final run: no clipped, overflowing or overlapping text, no low contrast and no unlabeled control on any screen.

## Checked and fine

- Wrong-password message and lockout text fit under the field.
- The 30-tab strip switches to icon-only pills and shows a "More tabs" button; nothing overlaps.
- Long titles and URLs end in an ellipsis everywhere.
- The Remote Watch Guard row's one-line description ends in an ellipsis at the default settings width. The paragraphs under it explain what the guard does and does not see.
- The command bar's long query scrolls inside its field.
- Accent colour is used only as a faint fill behind text, so text contrast stays above 4.5:1.
- No Chrome or "Google Chrome for Testing" name shows in any Cove window, menu or the DMG. The one mention is the store's own name, "Chrome Web Store", in Settings → Extensions.
- Spelling in the shell's text: four wording fixes in Settings, nothing misspelled.

## Not covered

- Retina: the runner has one non-Retina display, so every screenshot is 1×. The 1.5 icon sheet draws each icon at 2× into an image, which is the closest CI gets.
- Several displays, Touch ID prompt: no such hardware on the runner.
- Light mode: Cove's windows always use their own dark navy look, so the system's light or dark setting does not change them. The pictures confirm this.
- The extension menu is a native menu that closes when the screenshot is taken.
- Animation smoothness was not measured. Reduce Motion is honoured (unit test `testMotion`).
- Keyboard-only navigation was not walked through screen by screen. The command bar and, since 1.4, the bookmark folder dropdown take the arrow keys, Return and Escape.
- The moon and fade on sleeping tabs (150 and 180 ms) are seen only as end states in still pictures.
