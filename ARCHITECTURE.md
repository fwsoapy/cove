# Cove architecture

Cove has four parts.

| Part | What it is | Where |
|---|---|---|
| Launcher | Native Swift app. Owns the lock screen, encryption, idle detection, global hotkeys, settings, the menu bar menu and updates. | `Sources/Cove` |
| Engine | Chrome for Testing, stable channel, x86_64. The build puts Google's zip inside Cove.app (checked against Google's MD5), so setup works offline. The launcher unpacks and rebrands it on the Mac. | `~/Library/Application Support/Cove/Engine/<version>/Cove.app` |
| Shell | Cove's own window design, drawn natively inside the engine process: toolbar, tab pills, address pill, bookmarks bar, sidebar, command bar, settings, toasts, screenshots, lunch mode. | `Sources/CoveShell`, `Sources/ShellHooks`, `Sources/shell-loader` |
| Companion | One Manifest V3 extension: feeds the shell with tabs and bookmarks and does the browser work it asks for (switches, screenshots, picture in picture, split screen, battery saver, YouTube tools and transcripts), plus the new tab page and theme. | `extension/` |

## Why Chrome for Testing

- It is published the same day as Chrome stable, so Cove can follow security fixes without lag.
- Chrome Web Store installs, H.264, Widevine and the password manager are all there.
- It still accepts `--load-extension`, which regular Chrome no longer does.
- The engine is not in the DMG. Google's binary is fetched from Google, so nothing of theirs is redistributed.
- It needs macOS 13, so Cove does too.

Helium was ruled out because it disables saved passwords. ungoogled-chromium was ruled out because it was two releases behind.

## The shell

Chrome for Testing draws its own tab strip and toolbar, and no extension can change those. Cove does not build Chromium, so it changes the window from inside instead:

1. `engine-stub` (the engine's main executable) starts the real browser with `DYLD_INSERT_LIBRARIES` set to `libCoveLoader.dylib`. The loader is plain C. It waits until Chromium's framework has loaded, then opens `libCoveShell.dylib` on the main thread and clears both variables, so child processes start clean.
2. `ShellHooks` swizzles a few methods of Chromium's window classes. The browser view moves down and in by the shell's insets, and its own tab strip and toolbar sit above the visible area. Clicks and hit tests are shifted to match, so pages, menus, select popups and drag and drop work as before.
3. `CoveShell` adds native views on top: a blurred navy backdrop, the toolbar row with tab pills and a centered address pill, the page clipped to 12 pt rounded corners with a shadow, and the bookmarks bar or vertical sidebar. Every icon is drawn in code (`Theme.swift`).

Chromium is never modified on disk, and its code signature stays valid. Chrome Web Store installs and extension popups still work. Extension popups open in a small popup window from the toolbar's extensions menu.

Shortcuts that work while Cove is in front are a local key monitor in the shell. Lock, lunch mode and panic are global Carbon hotkeys in the launcher. All of them come from `settings.json` and can be changed in Settings.

## Encryption

There is one profile, Personal. It is an AES-256 sparsebundle (`hdiutil`, APFS, 40 GB maximum, grows on demand). It mounts at `~/Library/Application Support/Cove/.mnt` with `-nobrowse`. The user data folder, disk cache, temporary files, downloads and extensions are all inside it. Passwords reach `hdiutil` through stdin only.

A profile counts as closed only when its image is detached (`DiskImages.swift`). An image that is unmounted but still attached stays decrypted, and macOS mounts it again without checking the password. Unlocking therefore detaches any leftover first.

Chromium runs with `--use-mock-keychain`, so it never asks for the Mac's Keychain. Its saved passwords are protected by the volume.

Upgrading from 1.0 keeps `personal.sparsebundle` as it is. The old `school.sparsebundle` is never touched automatically; Settings offers to delete it after a confirmation.

Touch ID: the password is encrypted to a Secure Enclave key that needs a current fingerprint (`TouchID.swift`). This works for an ad-hoc signed app, and the hardware enforces it.

## Lock and unlock

Lock: cover the screens, ask the engine to quit (5 seconds, then kill), remove traces, detach the volume (forced if needed). The lock function returns only when all of that is done, because macOS waits for it before sleeping.

Unlock: mount, write preferences, start the engine with session restore, wait for its first window and the companion, hide the lock screen.

First opening of a profile: Chromium keeps extensions added from outside switched off until someone approves them. `Engine.approveExtensions` runs the engine once without a window and approves Pie and the VPN, then leaves one new tab for the real start. It takes about 15 seconds.

Two safety nets:

- `cove-host` runs under the engine. If the launcher dies, it ends the engine and detaches the volume.
- The engine's main executable is a stub that only starts the browser when the launcher asks. A click on a pinned engine icon opens the lock screen instead of an unprotected browser.

## Traces outside the volume

| Source | Handling |
|---|---|
| Download addresses in the macOS quarantine database | Rows made by the engine are deleted at every lock |
| Notification Center, Screen Time | Those Chromium features are switched off |
| Handoff | Activity types removed from the engine's Info.plist |
| Saved window state, caches, temporary folders, preference plist | Window restore off, and the engine's entries are deleted at every lock |
| Crash reports | Switched off |

`scripts/leak_test.py` searches for a planted site name. CI runs it on every build.

## Messages

The companion talks to `cove-host` through native messaging, and `cove-host` passes the bytes to the launcher over a local socket. The shell connects to the same socket. Each side names itself in its first message. Messages addressed to the other side pass through the launcher in memory and are never stored or logged; that is how tab titles and addresses reach the toolbar.

The launcher owns `settings.json`. A change from Settings, the command bar or the driver is checked (`Settings.swift`), saved, and sent to both the shell and the companion, so it applies at once.

`--allowlisted-extension-id` gives the companion, and no other extension, access to Chromium's settings. That is how Energy Saver switches instantly.

## Ad blocker and VPN switches

Pie Adblock, Touch VPN and Planet VPN are installed as external extensions, not by policy, so they can be switched off. The companion calls `chrome.management.setEnabled`. Switching Pie reloads the current tab.

The VPN switch drives one provider, picked in Settings, Extensions, VPN provider (Touch VPN by default, Planet VPN as the backup). Only that one is ever on, so two VPNs never fight over the proxy. Turning it on enables the extension, opens its popup in a hidden helper tab and presses its connect button through the debugger (`vpn-click.js`, the same code `scripts/vpnbench.mjs` uses), then confirms the proxy through `chrome.proxy.settings`. Turning it off disables the extension, which releases the proxy. The VPN starts off on a new profile, and the switch position is saved.

`scripts/vpnbench.mjs` picked the two: each free, no-login VPN runs alone in a fresh profile and is measured for latency, download speed and page loads against Cloudflare and popular sites. Settings, Extensions, Network check runs the same kind of measurement inside Cove (direct, ad blocker, each VPN, both) and names the slowest setting; only the test pages and downloads leave the Mac, and their history is deleted afterwards.

Cove 1.4's VPN (CyberGhost) loses its External Extensions file on upgrade, so the engine removes it.

## Tab sound

The companion reports each tab's `audible` and `mutedInfo`. A tab pill shows animated bars while its tab plays sound and a crossed speaker while it is muted. Clicking either toggles the mute. Option+Command+M, the tab menu, and the command bar's Mute tab, Mute other tabs and Mute all tabs commands use the same companion actions. Lunch mode stores the IDs of the tabs it muted and unmutes only those, so tabs the user muted stay muted.

## Dark websites

When Dark websites is on at launch, the engine starts with `--force-dark-mode` and Chromium's auto dark mode (`WebContentsForceDark`, CIELAB inversion, selective image handling). Pages are darkened while they render, so a page never flashes white. Photos are left alone, and a site that has its own dark theme gets it through `prefers-color-scheme: dark`, which Chromium honors over auto dark mode. When a tab must differ from how the engine started (a site set to light, or the switch changed since launch), the companion holds a debugger session on that tab and sets `Emulation.setAutoDarkModeOverride` and `prefers-color-scheme` there. `--silent-debugger-extension-api` keeps the debugger banner away.

## History auto delete

At every unlock and every hour, the companion deletes history older than the limit in Settings (30 days by default) with `chrome.history.deleteRange`, and erases old downloads list entries. The engine removes the matching visits, favicons, thumbnails, visited links and address bar suggestions with them. Bookmarks, passwords and cookies are not touched. When anything was deleted, the companion asks the launcher to compact the files: the launcher leaves a marker inside the volume and, at the next lock, after the engine has quit and before the unmount, runs `sqlite3 VACUUM` on History, Favicons, Shortcuts, Top Sites and Network Action Predictor. Deleted rows otherwise stay readable in a database file until it is rewritten.

## Per-site settings

Zoom, always mute, ad blocker and dark mode are saved per hostname in the companion's `chrome.storage.local`, which is in the profile inside the volume. `settings.json` never names a site. The site icon in the address pill opens the site popover. Settings has a Sites section, and the command bar has Site settings. Zoom uses the engine's per-origin zoom. A site with the ad blocker off is paused in Pie itself: Cove opens Pie's own popover page in a hidden tab and sends the same messages Pie's popover sends (`adblock:action:setSettings` to pause, `adblock:action:unpauseDomain` to unpause). Pie then adds its own allow rules for that site only. A change made while Pie is switched off is applied once it is on again.

## Panic

Ctrl+Opt+Cmd+X (changeable in Settings). The launcher's `panic()` in `Sources/Cove/Controller.swift` runs these steps in order, with no animation:

1. Hide. The launcher orders out its own windows (lock screen, Touch ID prompt, setup) and removes its menu bar item. It switches to the `.prohibited` activation policy, so it leaves the Dock and Cmd+Tab. It hides the engine app. It also tells the shell, which sets every engine window to alpha 0 and orders it out: browser and private windows, lunch, settings, command bar, screenshot overlay and picture in picture. `CATransaction.flush()` sends this to the window server at once.
2. Silence. The engine's audio service process is killed and the companion mutes every tab.
3. Lock. The engine gets SIGTERM, Chromium's own quit. It saves the session and shows no "leave site" or download prompts. Then Cove clears traces and detaches the volume. If the volume is busy, Cove forces the detach. If that still fails, a detached `/bin/sh` loop keeps forcing Cove's own images closed for up to ten minutes.
4. Quit. `exit(0)`, with no notification and no lock screen.

The next start is a normal one: lock screen, password or Touch ID, tabs restored. Private windows are not saved, so they do not come back. `cove.log` records the timings of each step.

## Remote Watch Guard

`Sources/Cove/Guard.swift` checks once a second while Cove is open, on a main-queue timer with 200 ms leeway. Each check reads the kernel's TCP table through the `net.inet.tcp.pcblist64` sysctl. It looks for an established connection on local port 5900 (Screen Sharing) or 3283 (Remote Management) whose other end is not this Mac. It also lists processes with `proc_listallpids` and looks for `screensharingd` or a name from Settings. Both are plain C in `Sources/CoveProbe`, and neither starts another program. One check takes under 1 ms. An idle `ARDAgent` and a listening port do not count. Neither does a connection this Mac makes to someone else's port 5900.

When a check finds a session, the reaction depends on Settings:

- Panic runs `panic(silent: true)`: the same steps as the panic key, with no log line.
- Lock only locks quietly.
- Hide only hides every Cove window, mutes every tab, and hides them again on every check while the session lasts.

`open()` refuses with "Unavailable right now" while a session is active. It refuses before the lockout counter or the volume is touched, so a refusal never counts as a wrong try. The time of the last reaction is written only to `.guard-last` inside the volume. Settings shows it, along with whether Remote Management looks on: `ARDAgent` running, or its launchd file says it is enabled. The guard is best effort. It reacts in about a second, and an administrator or MDM can see everything anyway.

## Sleeping tabs

`extension/core/sleep-core.js` decides which tabs may sleep. The Node tests in `Tests/sleep.test.js` cover it. A tab never sleeps if it is:

- in front;
- not a web page;
- playing sound, or played sound in the last 5 minutes;
- pinned (a setting);
- on a site set to Never sleep;
- downloading.

The companion then runs `pageBusy` in the page. It keeps a tab awake that is playing media, in picture in picture, has changed form fields, a picked file, or text typed into an editor. A page that does not answer within 3 s stays awake until the next sweep. A `sleep` alarm sweeps every minute.

The engine runs with `WebContentsDiscard` off. The in-place discard left every page process running, while the classic discard ends them: 30 Wikipedia pages went from 2.6 GB to 0.2 GB. A sleeping tab gets a new id, so `onReplaced` moves what the companion knew about it. Before discarding, the companion saves the scroll position in `storage.session` and restores it when the tab has loaded again. A tab wakes as soon as it is shown.

After an unlock, `restoreAsleep` runs once per engine start. It discards every restored tab that is not in front, including tabs that arrive in the first 20 seconds, so only the front tab of each window loads. A tab the engine briefly put in front while rebuilding a window is checked with `pageBusy` first.

## Lunch mode

The shell orders every browser window out, private ones included, and keeps them out of the Window menu, Mission Control and the Dock (minimized windows are restored first, so no thumbnail is left). The shell shows the lunch menu in a plain native window at the last window's place and size. That window uses WebKit with memory-only storage, so the page loads straight from the school, outside the engine and its VPN (the school site refuses VPN addresses), and nothing is written to disk. The companion mutes every tab and blocks notifications and the download bubble. The launcher hides its menu bar item. The same shortcut brings everything back. Lock, sleep and Quit work as usual; a lock during lunch is tidied up at the next unlock.

## YouTube

`yt.js` and `yt-main.js` run on YouTube pages. The transcript comes from YouTube's own transcript endpoint with the page's session, or from the caption track the player loads, and is cached in the extension's storage inside the volume. SponsorBlock is asked with the first four characters of the video ID's SHA-256 only.

## Updates

Every unlock checks Google's stable version list. A newer engine downloads in the background, is checked, rebranded and re-signed, and is used from the next unlock. Pie Adblock and the VPN update themselves from the Chrome Web Store.

Rebranding edits Info.plist files, the text packs of every language, and the logo images (matched by hash, see `BrandedImages.swift`).

## Build

`scripts/build.sh` needs a Mac; GitHub Actions runs it. Change the logo by putting another file name from `logos/` in `logo.txt`.

Tests: `swift test` (settings, shortcuts, search, tab search, address parsing, tab layout, animation timing, lockout, engine feed) and `node --test Tests/transcript.test.js Tests/sleep.test.js` run on Linux. `scripts/e2e14.py` covers the 1.4 features and `scripts/soak.py` keeps Cove open for an hour with the guard on. `scripts/e2e.py` installs Cove from the DMG on a macOS runner and drives the real app through `--drive`. `TEST-REPORT.md` maps every requirement to its test.
