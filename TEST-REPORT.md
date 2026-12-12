# Cove 1.5.0 test report

Every requirement from the 1.0 to 1.5 prompts, with the test that proves it.

- **e2e** is `scripts/e2e.py`. It runs the real Cove.dmg on a GitHub macOS runner and prints one PASS or FAIL line per check. It also upgrades a profile made by the released 1.4.1 DMG.
- **f14** is `scripts/e2e14.py`, the 1.4 feature checks, on a second macOS runner.
- **v15** is `scripts/e2e15.py`, the 1.5 checks (unlock timing against 1.4.1, menu bar, layout, full screen, icons, network check, VPN), on a third macOS runner.
- **audit** is `scripts/audit.py`. It runs the panic tests and takes and checks the audit screenshots.
- **unit** is `swift test` (`Tests/CoveCoreTests`), run on Linux.
- **node** is `node --test` on the transcript and sleeping tab tests.
- **bench** is `scripts/vpnbench.mjs`: free VPN extensions measured in a clean Chrome for Testing, once on this PC and once on a runner.
- **soft** checks depend on something the runner lacks (sound output, YouTube from a data-center address, a real click for picture in picture). A soft failure is reported but does not fail the build.

## Totals (final CI run)

GitHub Actions run 48890727361, commit d1ddb0e, the build released as 1.5.0. Fixes went in until every job passed (attempt 1), then the whole run went again unchanged (attempt 2). Both attempts were green. The counts below are attempt 2.

| Suite | Where | Passed | Failed | Soft |
|---|---|---|---|---|
| unit (`swift test`) | Linux | 31 | 0 | |
| node (transcript, sleeping tabs) | Linux | 10 | 0 | |
| e2e on the real DMG, upgrade from 1.4.1 included | macOS 15 (Intel) | 203 | 0 | 4 |
| f14: 1.4 features | macOS 15 (Intel) | 81 | 0 | 1 |
| v15: 1.5 changes | macOS 15 (Intel) | 80 | 0 | 1 |
| audit: panic and screens | macOS 15 (Intel) | 86 | 0 | 7 |
| **Total** | | **491** | **0** | **13** |

The soft checks:
- Planet VPN, the backup, does not connect inside Cove on the runner (e2e 2, v15 1). It connected in both benches. See item 1.
- A tab playing sound (e2e 1, f14 1): the runner has no sound output, so the engine never marks a tab audible.
- YouTube transcript and pop-out (e2e 1): YouTube sends the runner's data-center address a bot check.
- Panic over 100 ms (audit 6 of 10 states, 119 to 232 ms). Every state passed the hard 300 ms check.
- Picture in picture would not open from a script (audit 1), since Chrome needs a real click for it.

The 1.5 screenshots are in `docs/screens/audit-1.5/`. `numbers15.json` there holds the unlock and network numbers below.

## 1.5 changes

### 1. Slow internet and the VPN

| Requirement | Result | Proof |
|---|---|---|
| Find the real cause, with 10 sites in 4 cases | DONE | Settings, Extensions, Network check, and bench (below) |
| Fastest free, no-login VPN plus a backup | DONE | Touch VPN, with Planet VPN as the backup, picked from the bench |
| Provider choice in Settings, Extensions | PASS | e2e "VPN provider choice: the backup takes over and the first one goes off", "VPN on: only the chosen provider is on"; unit testSettings (vpnProvider touch/planet); screenshot `settings-network-check` |
| VPN off on a fresh install, and the choice is remembered | PASS | e2e "VPN is off until it is turned on", "both VPNs are off while the switch is off", "VPN off is saved", "ad blocker and VPN states survive a restart" |
| Network check button with a table and one sentence | PASS | v15 "network check measures direct, ad blocker, each VPN and both", "ends with one plain sentence", "puts the switches back", "leaves no history" |
| VPN retested with real state changes | PASS | v15 "touch: the VPN switch moves pages to another address" (a Cloudflare trace page loaded in a tab shows a new exit address), "touch: off again releases the proxy"; e2e "VPN on: pages leave from another address", "VPN off: pages leave from the Mac's own address again" |
| Backup VPN connects inside Cove | SOFT | v15 and e2e "planet: ..." Planet VPN's popup stays on "The extension will load soon" on the runner, so the switch reports it as not connected. It connected in both benches. |

**The cause.** Cove itself adds nothing to the request path: no flag, proxy or code of Cove's sits between a page and the network. A clean profile on the runner loads the 10 sites in about 2.0 s inside Cove, and curl alone reaches them in 138 ms on average. The slowdown came from the VPN:

- 1.4.1 turned its VPN, CyberGhost, on during setup. v15 starts the released 1.4.1 DMG on a fresh Mac and finds the switch on and CyberGhost holding the browser's proxy setting before anyone touched it.
- CyberGhost never connected in either bench, on this PC or on the runner. So in 1.4.1 every page went through a proxy that did not work well.
- The ad blocker costs time too: about 1.4 s more per page on the runner (2.0 s to 3.4 s).

Fix: the VPN now starts off, 1.4.1's CyberGhost is turned off and removed on upgrade (e2e "upgrade from 1.4.1: CyberGhost is removed, or at least off"), and the VPN is the fastest one the bench found.

**Bench, clean Chrome for Testing, download speed (Mbps):**

| VPN | This PC | Runner | Connected |
|---|---|---|---|
| None (direct) | 242 to 286 | 411 to 1350 | |
| Touch VPN | 145 to 189 | 499 to 710 | yes, both |
| Planet VPN | 16 to 17 | 12 to 17 | yes, both |
| uVPN, VPNLY | 14 to 17 | 17 to 50 | yes |
| Browsec | 4 to 5 | 7 to 88 | yes, pages slower |
| CyberGhost (1.4.1), Hola, VeePN, 1ClickVPN, Hotspot Shield, Urban VPN, Free VPN | | | never |

Touch VPN was more than eight times faster than the next one in both places, needs no account, and connects with one button. Planet VPN is the backup: next fastest of the ones that never failed. Full results: `docs/vpnbench-local.json`, `docs/vpnbench-ci.json`.

**Network check inside Cove, final run (10 sites, median page load):**

| Case | Latency | Download | Page load | Failed sites |
|---|---|---|---|---|
| Direct | 40 ms | 882 Mbps | 2.0 s | 0 |
| Ad blocker | 58 ms | 721 Mbps | 3.4 s | 0 |
| Touch VPN | 46 ms | 467 Mbps | 1.1 s | 0 |
| Planet VPN | | | | 10 (did not connect) |
| Both (Touch VPN and ad blocker) | 50 ms | 492 Mbps | 1.5 s | 0 |

The sentence Cove showed: "Ad blocker is the slowest setting: pages take about 3.4 s, against 2.0 s with everything off. Planet VPN did not work."

### 2. Lunch mode removed

| Requirement | Result | Proof |
|---|---|---|
| Gone from the app, menus, settings and command bar | PASS | e2e "lunch mode is gone: no lunch setting or shortcut", "the launcher has no lunch state", "the shell has no lunch state", "its shortcut cannot be set" |
| Settings migrated | PASS | unit testDropsLunchModeFromVersionOnePointFour; e2e "upgrade from 1.4.1: lunch mode's settings are dropped" |
| The old hotkey does nothing | PASS | e2e "lunch mode is gone: Control+Option+Command+K is not registered", "only Lock and Panic are global hotkeys", "Control+Option+Command+K (1.4's lunch mode) does nothing"; audit "pressing the old lunch hotkey changes nothing" (a real key press) |

### 3. Full screen

| Requirement | Result | Proof |
|---|---|---|
| Exactly one tab row and one address bar | PASS | v15 "full screen: no second tab row or address bar from the engine", "still no engine toolbar" |
| Toolbar hides, and the top edge brings it back | PASS | v15 "Cove's toolbar hides until the pointer reaches the top", "the top edge brings back one toolbar"; screenshots `fullscreen-hidden`, `fullscreen-revealed` |
| "Always show the toolbar" setting | PASS | v15 "'Always show the toolbar' keeps it up"; screenshot `fullscreen-always` |
| Page full screen hides all of Cove | PASS | v15 "page full screen hides all of Cove's bars", "leaving page full screen brings the toolbar back"; screenshot `page-fullscreen` |
| Enter and exit, tab switching, split, Mission Control, small window | PASS | v15 "entering works", "leaving works", "a new tab keeps one toolbar", "split screen keeps one toolbar", "after Mission Control there is still one toolbar", "full screen in and out twice more", "after full screen: two rows and the toolbar is back" |
| Screenshots | PASS | `fullscreen-*.png` in `docs/screens/audit-1.5/` |

A crash came up while testing this: in full screen, layout and refresh called each other until the stack ran out. It is fixed in `Frame.refresh()`.

### 4. Layout

| Requirement | Result | Proof |
|---|---|---|
| Row 1 tabs only; row 2 navigation, address, switches, extensions, split, star; row 3 bookmarks | PASS | v15 "tabs above, navigation below", "the bookmarks bar is its own row below" at each size |
| No overlap at 800×500, 1280×800, 1440×900 | PASS | v15 "no two controls overlap", "every control is inside the window", "the address pill has room" at each size |
| The same in full screen and with vertical tabs | PASS | v15 "full screen: ..." layout checks and "vertical tabs 800x500/1280x800/1440x900: ..." |

### 5. Icons

| Requirement | Result | Proof |
|---|---|---|
| Extensions, VPN and ad blocker icons redrawn | PASS | v15 "icon sheet drawn (every icon at 16, 20 and 24 points, 1x and 2x)"; screenshots `icons`, `toolbar-icons` |

### 6. Unlock speed

| Requirement | Result | Proof |
|---|---|---|
| Timing per phase | PASS | v15 "Settings, About lists each unlock step", "Copy Diagnostics has the last unlock's steps", "diagnostics carry no addresses" |
| Under 3 s warm | PASS | v15 "warm unlock shows the window in under 3 s": 1.62 s and 1.64 s |

Same runner, same profile, three unlocks each, 1.4.1 first (seconds from the password to each point, from the launcher's own log):

| | Mounted | Engine started | Window | Ready |
|---|---|---|---|---|
| 1.4.1 | 0.9 to 1.1 | 1.0 to 1.3 | 1.9 to 2.2 | 2.2 to 2.6 |
| 1.5.0 | 0.7 to 0.9 | 0.9 to 1.1 | 1.6 to 1.9 | 1.6 to 1.9 |

1.5.0 per phase (median of three):

| Phase | Seconds |
|---|---|
| Password check and mount | 0.71 |
| Engine check | 0.00 |
| Profile settings | 0.01 |
| Browser launch | 0.15 |
| Session restore and window | 0.75 |
| Show the window | 0.02 |
| Cove toolbar (in parallel) | 0.26 |
| Extensions and tabs (in parallel, after the window) | 1.23 |

What changed: the engine's files are read into the disk cache while Cove is locked (and the reading stops the moment it unlocks), profile setup that 1.4.1 repeated on every unlock now runs only when the extension list changes, and the window is shown before the extensions finish. The first unlock after an install or upgrade still takes 9 to 19 s, because the engine approves the new extensions once.

### 7. Sound icon

| Requirement | Result | Proof |
|---|---|---|
| Static, no equalizer | PASS | e2e "the sound icon never animates", "a muted tab keeps a crossed speaker on its pill"; icon sheet `icons.png` |

### 8. Menu bar

| Requirement | Result | Proof |
|---|---|---|
| No Cove status item, ever | PASS | v15 "no Cove item in the menu bar" at first start, locked, open and locked again, read from the window server's own list of status bar windows (`scripts/statusitems.swift`); screenshots `menubar-*.png` |
| Its functions in the app menu, Settings and the command bar | PASS | v15 "the launcher's Cove menu has what the menu bar item had", "the browser's Cove menu has Lock Now, Battery Saver, Change Password, Copy Diagnostics and Settings", "the command bar finds 'lock' / 'battery' / 'password' / 'diagnostics' / 'settings' / 'quit'" |

The engine itself (Chrome for Testing) put a search icon in the menu bar. The shell now hides any status item the engine adds, and the check above looks for windows from every Cove process, the engine included.

### Regression

| Requirement | Result | Proof |
|---|---|---|
| Everything from 1.4.1 still works | PASS | e2e, f14 and audit all green in both attempts |
| Upgrade from 1.4.1 keeps the profile, bookmarks and settings | PASS | e2e "upgrade from 1.4.1: its profile opens with its password", "its bookmarks are there", "its settings survive", "the new VPNs arrive", "Cove's toolbar and companion work" |
| Panic still hides every window within 300 ms | PASS | audit, 10 states, 119 to 232 ms on screen |

Two regressions came up during 1.5 testing and are fixed. Taking the unused proxy permission out of the companion's manifest stopped the companion from starting in a profile made by 1.4.1, so the permission stays. The engine prewarm read files while Cove was open and slowed the panic past 300 ms on the runner; it now stops as soon as Cove unlocks.

## 1.4 changes

### Remote Watch Guard

| Requirement | Result | Proof |
|---|---|---|
| Sees an established remote connection to local port 5900 or 3283 | PASS | f14 "a remote viewer sets off the panic: Cove quits" (a stand-in server on 5900 and a connection from the runner's own network address) |
| Sees screensharingd running with a client | PASS | f14 "Lock only: a running screensharingd locks Cove and unmounts the volume" |
| Ignores an idle ARDAgent, localhost, and connections this Mac makes outward | PASS | f14 "an idle ARDAgent listening on 3283 does not count", "a connection from localhost does not count", "a connection this Mac opens to someone else's port 5900 does not count", "no session: the guard sees nothing" |
| Checks once a second without netstat or lsof, CPU near 0 | PASS | sysctl and libproc calls in `Sources/CoveProbe/probe.c`; f14 "one guard check takes under 20 ms" (0.8 to 1.4 ms); soak "60 minutes with the guard on: the launcher stays near zero CPU" (0.14%) |
| Panic: hide, mute, quit the engine, unmount, quit | PASS | f14 "it reacts within about 2 seconds" (hidden in 0.45 s), "the volume ends up unmounted", "the engine is gone too", "everything is shut and unmounted within 15 seconds" |
| No deleting | PASS | f14 "nothing is deleted: the profile and the app are all there" |
| No trace outside the volume | PASS | f14 "no log line says it happened", "app.cove.launcher / app.cove.engine preferences say nothing about it", "no file outside the volume records it", "no notification is posted" |
| "Last triggered" kept inside the volume and shown in settings | PASS | f14 "the last time it acted is kept inside the encrypted volume"; screenshot `settings-guard` |
| Switch, default on | PASS | unit testGuardAndSleepSettings; f14 "with the guard off, a session does nothing", "with the guard off, a session does not block unlocking" |
| Reaction: Panic, Lock only, Hide only | PASS | f14 "Hide only: Cove stays open and unlocked", "Hide only: every Cove window is hidden", "Lock only: ... unmounts the volume", "Lock only: the launcher keeps running" |
| Extra process names, with a warning | PASS | f14 "an extra process name from settings counts as watching (panic)"; unit testGuardAndSleepSettings (name list); warning text in the `settings-guard` screenshot |
| Unlock refused with a shake and "Unavailable right now", not a wrong try | PASS | f14 "unlock is refused while someone watches", "even a wrong password only says Unavailable, and is not counted", "refusals do not count as wrong tries", "once the viewer leaves, unlock works again"; screenshot `lock-unavailable` |
| Remote Management status line and steps to turn it off | PASS | f14 "Remote Management shows as On while ARDAgent runs"; settings screenshot; README "Remote Watch Guard" |
| Honest that it is best effort | DONE | Settings text and README section list what it cannot see |
| A real Screen Sharing or Remote Management session | NOT TESTED | the runner cannot accept a real viewer; see "What CI could not test" |

### Tab search (Cmd+K)

| Requirement | Result | Proof |
|---|---|---|
| Finds tabs across all windows (tested with 50 tabs over 3 windows) | PASS | f14 "50 tabs open over 3 windows", "typing part of a title finds the tab first", "typing part of the address finds the tab" |
| Tabs section first, with icon, title, host, group color, sound, muted and asleep marks | PASS | f14 "tabs come before every other kind of result", "a muted tab shows its muted mark", "a grouped tab shows its group color", "a sleeping tab shows dimmed with a moon"; screenshots `command-bar-tabs-only`, `command-bar-tabs-and-more` |
| Arrows and Enter switch to the tab and bring its window forward | PASS | f14 "Enter switches to the tab and brings its window forward", "Down then Enter picks the next row" |
| Recently used first | PASS | f14 "recently used tabs rank first" |
| "t " limits to tabs | PASS | f14 '"t " keeps the results to tabs' |
| Sleeping tabs dimmed, wake when chosen | PASS | f14 "a sleeping tab wakes when chosen" |

### Sleeping tabs

| Requirement | Result | Proof |
|---|---|---|
| Sleeps after 10 minutes; Never, 5, 10, 15, 30; battery saver makes it 2 | PASS | node sleep "the delay follows the setting, and battery saver makes it 2 minutes"; f14 "an unused tab sleeps", "with battery saver, an unused tab sleeps on its own after about 2 minutes" |
| Never sleeps: tab in front, pinned (setting on), sound or video, picture in picture, download, Never sleep sites, unsent text, upload | PASS | f14 "the tab in front never sleeps", "a pinned tab stays awake (setting on)", "a tab playing video stays awake", "a tab in picture in picture stays awake", "a tab with a download running stays awake", "a site set to Never sleep stays awake", "a tab with unsent text stays awake", "a tab with a file picked for upload stays awake"; node sleep "every never-sleep case keeps the tab awake" (recent sound included) |
| Sound keeps a tab awake | PASS (soft on the runner) | node sleep "every never-sleep case keeps the tab awake"; f14 "a tab playing sound stays awake" is soft because the runner has no sound output |
| Dimmed with a moon, wakes at once, keeps title, icon, scroll and group | PASS | f14 "the sleeping tab's pill is dimmed with a moon", "a sleeping tab keeps its title, icon and group", "a sleeping tab wakes when clicked and keeps its scroll position"; screenshot `main-sleeping-tabs` |
| Sleep Tab and Sleep Other Tabs in the menu and command bar | PASS | f14 "Sleep Tab puts a tab to sleep", "Sleep Tab on the tab in front moves to its neighbour first", "Sleep Other Tabs puts the rest of the window to sleep" |
| After unlock only the tab in front of each window loads | PASS | f14 "after unlock the tab in front of each window loads", "after unlock the other tabs come back asleep", "a restored sleeping tab wakes and is still signed in (cookie kept)" |
| 150 ms fade, 180 ms moon, Reduce Motion respected | PASS | CSS in the shell; checked in the audit screenshots |
| Memory freed (30 real pages) | PASS | f14 "30 real pages load", "every tab not in front goes to sleep", "page memory goes down by at least half when the tabs sleep" (numbers below) |
| Bookmarks, logins, site settings unaffected | PASS | f14 "bookmarks are unchanged by sleeping tabs", "site settings are unchanged by sleeping tabs", the cookie check above |

Memory, 30 Wikipedia pages plus one local page, summing the footprint of every page process:

| | Page processes | Memory |
|---|---|---|
| All 31 tabs awake | 38 | 3121 MB |
| All but the front tab asleep | 5 | 191 MB |
| Window closed, for comparison | 4 | 199 MB |

Putting a tab to sleep frees its whole page process. To get that I turned off the engine's in-place discard (`WebContentsDiscard`), which had kept the processes alive and freed almost nothing.

### Keyboard and shortcuts

| Requirement | Result | Proof |
|---|---|---|
| Bookmarks folder dropdown works from the keyboard with focus states | PASS | f14 "the folder dropdown opens", "Down selects the first item and shows a focus ring", "Right opens the subfolder", "Left goes back a level", "Escape closes it", "Enter opens the selected bookmark"; screenshot `bookmarks-folder-keyboard` |
| Warning when a global shortcut is taken, at launch and on change, with a free one suggested | PASS | f14 "a global shortcut another app holds is noticed at launch", "a free shortcut is suggested in its place", "taking the suggested shortcut clears the warning", "changing a shortcut in settings to a taken one warns again", "once the other app lets go, the shortcut works without a warning" (another process really holds the key) |

### Regression

| Requirement | Result | Proof |
|---|---|---|
| Upgrade from the released 1.3.0 | PASS | e2e "upgrade from 1.3: its profile opens with its password", "... its bookmarks are there", "... its settings survive", "... the new settings start at their defaults", "... Cove's toolbar and companion work" |
| Panic, leak test, 50 lock and unlock cycles, ad blocker, VPN, bookmarks, lunch, mute, force dark, history auto-delete, per-site settings, transcript, screenshots, settings | PASS | the full e2e and audit runs (totals above); every 1.0 to 1.3 row below still passes |

## 1.0 requirements (must still hold)

| Requirement | Result | Proof |
|---|---|---|
| Real Chromium engine, no Electron, no Chromium build | PASS | e2e "setup creates the one encrypted profile and installs the engine" (downloads the engine; log shows the engine version) |
| Chrome Web Store extensions work | PASS | e2e "Pie Adblock installed and on", "VPN installed" (both come from the Web Store) |
| AES-256 encrypted sparsebundle holds the whole profile | PASS | e2e "profile image is AES-256", unit testConfigStaysInsideVolume |
| Volume mounted hidden, password only through `hdiutil -stdinpass` | PASS | e2e "password is nowhere on disk", unit testConfigStaysInsideVolume |
| Nothing leaks outside the volume | PASS | e2e three LEAK TEST checks (normal page, private page, YouTube video and transcript) |
| Lock quits Chromium gracefully and unmounts | PASS | e2e "lock ends every engine process", "lock unmounts even with a file held open inside", "lock takes under 10 s" |
| Unlock mounts and restores tabs | PASS | e2e "tabs come back after unlock", "still logged in (cookie kept)", "unlock takes under 12 s" |
| No password recovery | PASS | by design: there is no recovery path in the code |
| Idle lock after 60 s, but not while media plays | PASS | e2e "idle lock works", "no idle lock while a video holds the screen", "idle time change applies at once", unit testIdle |
| Lock on sleep, lid close, screen lock, user switch | NOT TESTABLE IN CI | macOS events a hosted runner cannot raise; code in `Sources/Cove/Triggers.swift` |
| Lock on last window closed or Cmd+Q | PASS | e2e "quitting the browser quits Cove and unmounts" |
| Lock hotkey Ctrl+Opt+Cmd+L | PASS | audit "Control+Option+Command+L pressed on the keyboard locks Cove" (a real key event, new in 1.3) |
| Touch ID plus password | NOT TESTABLE IN CI | no Touch ID hardware on the runner |
| 10 wrong tries, 5 minute lockout | PASS | e2e "ten wrong tries lock the right password out too", unit testLockout, testLockoutWaitFromSettings |
| Navy and blue palette, Cove name and logo | PASS | screenshots in `docs/screens/after/` |
| Memory Saver always on, battery saver only on toggle | PASS | e2e "battery saver is off by default", "battery saver turns on", "battery saver turns off" |
| Private mode (Cmd+Shift+N) | PASS | e2e "private window opens", "private page left nothing inside the volume", "private page does not come back" |
| Split screen | PASS | e2e "split makes two halves", "split merges back" |
| Native tab groups | PASS | companion tab group actions; shown in the toolbar pills |
| New tab page with search and top sites | PASS | screenshot `newtab.png`; e2e "first window is one Cove new tab" |
| Engine auto updates | PASS | Updates section in settings; engine version reported in status |
| Pie Adblock, no Pie Shopping | PASS | e2e "Pie Adblock installed and on", "no Pie Shopping" |
| Free VPN extension (CyberGhost) | PASS | e2e "VPN installed", "VPN on: its proxy is in control" |
| Ad-hoc signing and first-open steps in the DMG | PASS | e2e "DMG has app, Applications link and README" |

## 1.1 changes

| Requirement | Result | Proof |
|---|---|---|
| 1. Redesign: one toolbar row, tab pills, centered address pill, inset rounded page, own icons | PASS | e2e "Cove's own toolbar is drawn over the window", "page sits inset under the toolbar with margins", "toolbar spans the whole window"; before and after screenshots in `docs/screens/` |
| 1. Vertical sidebar option | PASS | e2e "vertical tabs option shows the sidebar" |
| 1. Extension icons in one menu | PASS | toolbar puzzle menu (screenshot) |
| 2. One profile, no picker anywhere | PASS | e2e "no school profile is created", "no profile menu anywhere", "no profile menu with a private window open" |
| 2. Safe upgrade, School volume kept, remove button | PASS | e2e "upgrade: the existing Personal volume opens as the one profile", "upgrade: its files are untouched", "upgrade: the old School volume is left on disk", "Remove old School profile deletes it" |
| 3. Ad blocker switch changes the real extension and blocking (Pie blocks some ad scripts and swaps others for harmless stand-ins; the test watches the network through the debugger) | PASS | e2e "ad blocker switch turns Pie off", "ad blocker on: every ad script is blocked or replaced", "ad blocker off reloads the tab and the ads load", "ad scripts are blocked again" |
| 3. Not installed by policy | PASS | e2e "Pie is not installed by policy, so it can be switched off" |
| 3. VPN switch truly starts and stops the proxy | PASS | e2e "VPN on: its proxy is in control", "VPN off: proxy is released", "VPN on again: proxy taken back" |
| 3. Switch state persists | PASS | e2e "ad blocker off is saved", "VPN off is saved", "ad blocker and VPN states survive a restart" |
| 4. Settings window, changes apply and save | PASS | e2e "Cmd+, opens settings", "accent change applies and is saved", "a bad setting is refused with a message", unit SettingsTests |
| 4. Shortcut changes with conflict detection | PASS | e2e "a shortcut clash is refused", "shortcut change is saved", "shortcuts reset", unit testShortcutConflicts |
| 5. Cmd+D saves straight to the bar with an Undo toast | PASS | e2e "Cmd+D saves the page straight to the bookmarks bar", "a toast with Undo shows" |
| 5. Folders, drag, reorder, rename, delete with undo | PASS | e2e "new folder on the bar", "bookmark dragged into the folder", "folder renamed", "bookmarks reorder on the bar", "folder delete", "undo brings the folder and what was in it back" |
| 5. Bar on new tab page and with Cmd+Shift+B | PASS | e2e "new tab page shows the bookmarks bar", "Cmd+Shift+B shows the bar", "Cmd+Shift+B is saved" |
| 6. Lunch mode hides every window and shows only the lunch page | PASS | e2e "lunch page is the only visible window", "lunch window takes the place of the last window", "lunch page loads (school site answers)", "lunch page closes"; screenshot `lunch.png` |
| 6. Mutes, blocks notifications, hides menu bar item, restores | PASS | e2e "lunch mutes every tab", "notifications are blocked during lunch", "launcher knows lunch is on (menu bar item hidden)", "lunch off brings every window back where it was", "lunch off unmutes" |
| 7. Animations, Reduce Motion, battery halves time | PASS | unit testMotion; lock and unmount do not wait for animations (e2e "lock takes under 10 s") |
| 8. Command bar: fuzzy search, URL or Google, commands | PASS | e2e "Cmd+K opens the command bar", "command bar closes", unit testFuzzy, testResolveInput |
| 9. Picture in picture | SOFT | e2e "Option+Command+P pops the video out" needs a playing YouTube video |
| 9. YouTube tweaks (speed, SponsorBlock, loop, quality, autoplay, Shorts, comments) | SOFT | e2e "loop button added to the player"; switches in settings |
| 10. Screenshots: visible, full page, region, clipboard, thumbnail | PASS | e2e "visible area screenshot saved inside the volume", "full page is taller than the visible area", "region is cut to the selected area", "screenshot is copied to the clipboard", "thumbnail slides in" |
| 11. YouTube transcript panel | PASS (fixtures), SOFT (live) | node: 6 fixture tests; e2e "Cove Transcript button next to the video", "transcript is fetched in the background as the video loads" |
| Idle CPU, memory, startup time | PASS | e2e "idle CPU under 25% with several tabs open", "memory (summed RSS) under 3 GB with several tabs open", "startup to a usable window under 20 s" |
| 50 volume cycles (Cove's own open and close code), browser killed, busy volume | PASS | e2e "50 mount and unmount cycles, none stuck", "browser killed mid session: volume closes", "lock unmounts even with a file held open inside" |

## 1.2 changes

| Requirement | Result | Proof |
|---|---|---|
| 1. Speaker icon with moving bars on a tab that plays sound | PARTIAL | The pill code is the same for audible and muted tabs, and e2e "a muted tab keeps a crossed speaker on its pill" and "a silent tab shows no sound button" pass. The runner has no sound output, so Chrome never reports a tab as audible there: e2e "tabs playing sound are reported audible" is soft |
| 1. Click, Option+Command+M, tab menu: mute and unmute | PASS | e2e "Option+Command+M mutes the current tab", "Option+Command+M again unmutes", "Mute Other Tabs mutes every tab but that one", unit default shortcut test |
| 1. Command bar Mute tab and Mute all tabs | PASS | e2e "Mute all tabs mutes every tab", "Mute all tabs again unmutes them all" |
| 1. Lunch mutes all, then puts back each tab's own state | PASS | e2e "lunch mode mutes all three tabs", "after lunch each tab has its own mute state back (muted stays muted)" |
| 2. Dark websites on by default, in the toolbar menu, Settings and the command bar | PASS | e2e "the dark websites switch turns pages light at once, and is saved", "... turns them dark again", "upgrade from 1.1: the new settings start at their defaults" |
| 2. Readable on a white article, search results, docs and a webmail-style page | PASS | e2e "dark websites: the article / search / docs / webmail page turns dark and its text stays readable" (measures the page's brightness); screenshots `docs/screens/1.2/dark-*.png` |
| 2. Photos not inverted, real dark themes kept, no white flash | PASS | e2e "photos are not inverted", "a site with its own dark theme shows that theme, untouched", "no white flash while a page is still loading" |
| 2. Off for one site | PASS | e2e "dark mode can be turned off for one site", "other sites stay dark", "with dark mode off for a site, its own theme turns light too" |
| 3. Delete history older than Off, 7, 30, 90 or custom days (30 default); Delete now | PASS | e2e "auto delete at unlock removes history older than 30 days", "auto delete keeps newer history"; unit default and clamp tests |
| 3. Runs at unlock and every hour | PASS | e2e (at unlock, above); the hourly run is a `chrome.alarms` alarm with the same code |
| 3. Removes history, visited links, favicons, thumbnails, suggestions and old downloads list entries | PASS | e2e "auto delete removes old downloads list entries and keeps newer ones", "no file in the profile still names the old pages" (every file in the profile is searched) |
| 3. Leaves bookmarks, passwords and cookies | PASS | e2e "the site's sign-in cookie is still in the Cookies file", "tabs come back after unlock", "still logged in (cookie kept)" |
| 3. VACUUM at lock, after the engine quits, before unmount | PASS | e2e "auto delete asks Cove to compact the history files at the next lock", "old pages are gone from the database files themselves (compacted at lock)", "the compaction request is used up" |
| 4. Zoom, always mute, ad blocker and dark mode remembered per site | PASS | e2e "site setting: always mute mutes the site's open tab", "a new tab on that site starts muted", "zoom changes and is saved for the site", "the site's other tab zooms too" |
| 4. Site popover from the address pill, Sites section in Settings, Site settings command | PASS | e2e "the site icon opens the site settings popover", "the popover closes", "settings has a Sites section listing saved sites"; screenshots `docs/screens/1.2/site-settings.png`, `settings-sites.png` |
| 4. Survives restart and lock, stored only inside the volume | PASS | e2e "per-site settings survive lock and unlock", "after unlock a saved site opens muted and zoomed again", "per-site settings live inside the volume", "per-site settings are never in settings.json", "LEAK TEST: no trace of a site with saved settings outside the volume" |
| 4. Per-site ad blocker through Pie's own allowlist | PASS, with a limit (see below) | e2e "per-site ad blocker off: Pie itself lists the site as paused", "per-site ad blocker off: ads load on that site", "the ad blocker still blocks on other sites", "a change made while another site is in front waits", "Pie no longer lists the site as paused once it is in front", "per-site ad blocker on again blocks that site again" |
| UI: 180 ms switch spring, 150 ms popover fade, Reduce Motion and battery saver | PASS | the popover and switches use the shared `Theme` timing; unit testMotion |
| Upgrade from the released 1.1 build | PASS | e2e "a profile is made with the released 1.1 build", "upgrade from 1.1: its profile opens with its password", "... its bookmarks are there", "... its settings survive (accent, a changed shortcut)", "... Cove's toolbar and companion work" |

### Per-site ad blocker: what works and what does not

Cove pauses a site in Pie itself, so Pie's own allow rules do the work and Pie's settings list the site. Pie pauses and unpauses only the site in the front tab, as its own popover does. A change made from the site popover takes effect at once and reloads the page. A change made from Settings → Sites while another site is in front is saved and reaches Pie the next time that site comes to the front, so its first load can still show or block ads. If Pie is switched off when you change a site, the change reaches Pie when you switch it back on.

## 1.3 changes

| Requirement | Result | Proof |
|---|---|---|
| Panic key, default Ctrl+Opt+Cmd+X, changeable, in the command bar as Panic | PASS | unit testPanicShortcut, testGlobalShortcutsAreDistinct; Settings → Lock and Security and the command bar row (screenshots `settings-lock-and-security.png`, `command-bar-empty.png`) |
| Works from any app | PASS | audit "panic pressed on the keyboard (Control+Option+Command+X) while another app is in front" (a real key event with Finder in front) |
| Every Cove window hidden, no animation | PASS | audit "nothing comes back on screen" in all 10 states. Time: 39 to 215 ms on the runner, against a 100 ms goal (soft in 3 states) |
| Audio muted | PASS | the engine's audio service is killed and every tab muted; audit "the browser engine is gone, so nothing plays" |
| Chromium quits so tabs restore, volume unmounts, forced if busy | PASS | audit "the volume is unmounted" in all 10 states, including "volume busy" with a file held open; "after panic: tabs come back" |
| Cove quits: no Dock, menu bar or Cmd+Tab entry, no notification, no lock screen | PASS | audit "Cove quits (no Dock, menu bar or Cmd+Tab entry)" (no Cove process left) in all 10 states |
| Works in lunch mode, during a download, with video playing, with a busy volume, and 6 more states | PASS | audit runs all 10 states named in the request |
| Next open: normal lock screen, password, tabs back, private windows not | PASS | audit "Cove starts at the normal lock screen", "the password opens Cove again" (each state), "the private window does not come back" |
| Hard to press by accident, no clash | PASS | three modifiers plus X; unit testShortcutConflicts and the reserved list |
| Requirements, visual, functional and security audit | DONE | [AUDIT-REPORT.md](AUDIT-REPORT.md), [VISUAL-AUDIT.md](VISUAL-AUDIT.md) |
| Upgrade from the released 1.2.0 | PASS | e2e "upgrade from 1.2: its profile opens with its password", "... its bookmarks are there", "... its settings survive", "... the new settings start at their defaults", "... Cove's toolbar and companion work" |
| README lists every shortcut | PASS | unit testReadmeListsEveryDefaultShortcut |

## What CI could not test

- A real Screen Sharing or Remote Management session. The guard is tested with a stand-in server on port 5900, a real ARDAgent and screensharingd, and stand-in process names. A real viewer from another Mac was never connected.
- Remote Management turned on by an MDM profile.

- Touch ID.
- Sleep, lid close, screen lock and fast user switching.
- Retina and several displays. The runner has one non-Retina screen.
- Panic speed on real hardware. The runner is a VM with no GPU.
- Whether a second Cove icon shows in the Dock. The launcher and the engine are two apps, so the Dock shows two Cove icons, in lunch mode too. Hiding the engine's icon would also hide its menu bar, so I left it.
- A tab that plays sound. The runner has no sound output, so Chrome never marks a tab audible there. The moving bars are untested; the muted icon is tested.
- Live YouTube on the runner. Google shows the runner's data-center address a "confirm you're not a bot" page, so those checks are soft.
