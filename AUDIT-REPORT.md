# Cove 1.3 audit report

This audit covers four things: the panic key, every requirement from 1.0 to 1.3, a visual pass over every screen, and a code-level security review. Test totals and per-requirement proof are in [TEST-REPORT.md](TEST-REPORT.md). The visual pass is in [VISUAL-AUDIT.md](VISUAL-AUDIT.md).

## Summary

| Area | Result |
|---|---|
| Requirements from 1.0, 1.1, 1.2 and 1.3 | All pass or are marked as not testable on CI, in [TEST-REPORT.md](TEST-REPORT.md) |
| Tests | 28 unit, 6 transcript fixture, 199 end-to-end, 97 audit checks. 0 failures. 6 soft checks: 3 panic times over 100 ms, and 3 that need outside services or hardware the runner lacks. |
| Panic key | Works from the keyboard with another app in front, and in all 10 states. See below. |
| Visual audit | 86 screenshots and 5 contact sheets. About 2,000 findings in the first pass, 0 in the last. See [VISUAL-AUDIT.md](VISUAL-AUDIT.md). |
| Security review | 1 real fix: engine downloads must carry Google's checksum. 1 rollback added. No leaks found. |
| Telemetry | None. |

## Panic key

Default Ctrl+Opt+Cmd+X. Measured on the GitHub runner, a shared Intel VM with no GPU. Times run from the moment Cove gets the key (or the test command) to the last Cove window leaving the screen. The runner took another 55 ms to deliver the synthetic key press to Cove; in earlier runs this delay reached 740 ms, which is the VM, not Cove.

| State | Windows hidden | Unmounted |
|---|---|---|
| Normal browsing (real key press, Finder in front) | 78 ms | 3.4 s |
| Video playing | 43 ms | 3.1 s |
| Picture in picture | 39 ms | 3.1 s |
| Lunch mode | 102 ms | 3.2 s |
| Command bar open | 60 ms | 3.1 s |
| Settings open | 48 ms | 3.1 s |
| Screenshot overlay open | 215 ms | 3.3 s |
| Download running | 58 ms | 3.1 s |
| Volume busy (file held open) | 104 ms | 3.1 s |
| Lock screen showing | 88 ms | 3.1 s |

- Cove's own log puts the hiding at 24 to 90 ms after the key. The rest is the engine redrawing on a slow VM.
- 7 of 10 states met the 100 ms goal on the runner, and all were under 220 ms. Earlier runs varied by about 100 ms per state. A Mac with a GPU should be faster, but I could not measure one.
- The "Unmounted" column counts from the key to the test seeing the volume gone, and includes its own polling. Cove's log shows the volume detached 0.1 to 0.9 s after the key, and 1.8 s when a file held it busy.
- In every state: nothing came back on screen, Cove and the engine quit, and no Dock, menu bar or Cmd+Tab entry stayed.
- The next start showed the normal lock screen, and the password opened it. Tabs came back. The private window did not.
- Picture in picture could not be opened by a script on the runner (Chrome wants a real click), so that run had a playing video without the pop-out window.

What changed to get here:
- The shell reads the launcher's messages off the engine's busy main thread, and runs panic ahead of queued work.
- Hidden windows go to the window server at once.

## Functional checks

All passed on the last run:

- 50 lock and unlock cycles, none stuck.
- Lockout after 10 wrong tries.
- The leak test (6 checks).
- The browser killed mid-session: Cove locks and the volume closes.
- Crashed engine: same path as above.
- Busy volume: forced closed.
- Upgrade from the released 1.2.0: profile, password, bookmarks and settings survive.
- Fresh install through the wizard.

Killing the launcher while mounted also passed. The engine notices and quits, and the volume closes by itself. The next start opens with the password (e2e "volume closes by itself if the launcher dies", "profile opens after the launcher died"). If anything is still attached at start, `cleanUpAfterCrash` closes it.

Measured: idle CPU 2.8% with several tabs, 1.70 GB memory summed over engine processes, 3.2 s from password to a usable window, 3.6 s to lock.

Not testable on the runner: sleep and wake, Touch ID, several displays, Retina.

## Problems found

Fixed:
1. VoiceOver could not reach any of Cove's own controls.
2. Settings row text ran under the controls on 4 rows.
3. Toasts cut short messages, and glass panels showed a faint square edge.
4. Long bookmark folders did not scroll.
5. Engine downloads without Google's checksum were installed unchecked.
6. A new engine that failed to start left Cove unusable. Old engines were deleted before the new one had started once.
7. Lock with a download running could show Chrome's "quit anyway?" prompt during panic. Panic now uses the engine's own SIGTERM quit.
8. The README was the 1.1 text and missed 8 shortcuts.
9. 19 macOS shortcuts were missing from the "can't use this key" list.
10. The launcher's own preference files were left outside the volume after lock.
11. Four unclear sentences in Settings.

Still open:
1. Panic is over 100 ms in 3 of 10 states on the CI VM (lunch 102 ms, busy volume 104 ms, screenshot overlay 215 ms).
2. No warning if another app owns one of Cove's global keys.
3. Opt+Cmd+M is also macOS "Minimize all" (kept, as asked in 1.2).
4. The bookmark folder dropdown has no keyboard navigation.
5. Normal lock (not panic) still asks the engine to quit politely, so a running download can still show Chrome's prompt there.

## Hotkeys

I checked every default shortcut in `Sources/CoveCore/Settings.swift` against the Settings window, `packaging/README.txt` and the DMG text. Unit tests now hold them together:

- `testReadmeListsEveryDefaultShortcut` fails if the README misses one.
- `testGlobalShortcutsAreDistinct` and `testShortcutConflicts` fail on duplicates.

| Shortcut | Action | Works from | Clash found |
|---|---|---|---|
| Ctrl+Opt+Cmd+L | Lock now | any app | none |
| Ctrl+Opt+Cmd+K | Lunch mode | any app | none |
| Ctrl+Opt+Cmd+X | Panic | any app | none |
| Cmd+K | Command bar | Cove | none |
| Cmd+, | Settings | Cove | standard |
| Cmd+L | Address field | Cove | same as Chrome |
| Cmd+D | Bookmark this page | Cove | same as Chrome |
| Shift+Cmd+B | Bookmarks bar | Cove | same as Chrome |
| Shift+Cmd+N | Private window | Cove | same as Chrome |
| Shift+Cmd+S | Screenshot | Cove | none in Chrome |
| Opt+Cmd+A | Ad blocker | Cove | none |
| Opt+Cmd+V | VPN | Cove | none in Cove (Finder uses it to move files) |
| Opt+Cmd+P | Pop out video | Cove | none |
| Opt+Cmd+T | Video transcript | Cove | none |
| Opt+Cmd+S | Tabs in sidebar | Cove | none |
| Opt+Cmd+M | Mute tab | Cove | macOS uses it for "Minimize all". The 1.2 request asked for this key, so it stays. |
| Ctrl+Shift+S | Split screen | Cove | none |
| Ctrl+Shift+G | Group tabs | Cove | none |
| Ctrl+Shift+E | Collapse tab group | Cove | none |
| [ and ] | Slower and faster video | YouTube pages | none |

Changes made in this audit:

- The list of keys people cannot take over now also has these macOS shortcuts:
  - Log out, show Dock, switch windows.
  - Input sources, emoji, Finder search.
  - Mission Control, app windows, Spaces.
  - Help, look up, show hidden files, invert colours, zoom.
- The README said "COVE 1.1" and missed eight shortcuts. It now lists all of them, split into "from any app" and "while Cove is in front".

Still open: if another app already owns Ctrl+Opt+Cmd+L, K or X, macOS gives the key to that app and Cove does not warn you.

## Security review

I read each part of the code below.

| Area | What the code does | Result |
|---|---|---|
| Password | Goes to `hdiutil` on stdin only (`-stdinpass`). Never in arguments, files, logs or the keychain. | pass |
| Every `hdiutil` call | create, attach, detach, chpass, compact. Each passes the image path as one argument with no shell. The forced-detach retry loop after panic finds Cove's own images by path and touches nothing else. | pass |
| Touch ID | Data file is mode 0600 and sealed with a Secure Enclave key. Nothing is in the keychain. | pass |
| Logs | `cove.log` holds event names, versions and timings. No URLs, page titles, passwords or file names. | pass |
| Temp files | Engine downloads go to a fresh folder and are deleted after install. Screenshots stay inside the volume. | pass |
| File permissions | The support folder is 0700. The control socket is 0600, and Cove checks the caller's user id with `getpeereid`. | pass |
| Native messaging | The `cove-host` manifest allows only Cove's own extension id. | pass |
| Extension permissions | The companion has 21 permissions and access to all sites. Each one backs a feature: tabs and groups, bookmarks, top sites, history and browsing data (auto delete), proxy (VPN switch), management (ad blocker switch), debugger (ad check), content settings (per-site settings, lunch notifications), downloads, scripting (dark websites, YouTube). | pass, broad by need |
| Engine updates | Cove fetches the feed and the download from Google over HTTPS and checks the MD5 that Google sends in its `x-goog-hash` header. **New:** a download without that header is refused; before, Cove skipped the check. **New:** if a new engine fails to start, Cove deletes it and starts the previous one. Chrome for Testing has no Developer ID signature, so there is no Apple signature to check. | fixed |
| Cove's own updates | None. You install a new DMG yourself. | n/a |

Still open:

- MD5 over HTTPS proves the file arrived intact from Google's server. It is not a signature, because Google does not sign Chrome for Testing.
- The companion's debugger permission is broad. Cove uses it only to watch network requests while it checks the ad blocker.

## Network connections

| Host | Why | When |
|---|---|---|
| googlechromelabs.github.io | Engine version feed | at setup and at each unlock |
| storage.googleapis.com | Engine download | at setup and when a new engine is out |
| chromewebstore.google.com, clients2.google.com | Install and update the three extensions | at setup, then by the engine |
| sponsor.ajay.app | SponsorBlock segments | YouTube videos, if turned on |
| www.youtube.com | Transcripts, through the page's own requests | when you open a transcript |
| www.google.com | Search and suggestions | when you search |
| the lunch page you set | Lunch mode | when you turn lunch mode on |
| Pie and CyberGhost servers | Their own extension traffic | while those extensions are on |

`www.cloudflare.com/cdn-cgi/trace` is only called by a test hook.

Telemetry: none. Cove sends nothing about you. The engine starts with crash reporting, Breakpad, domain reliability and Google sign-in sync turned off.

## Uninstall

1. Quit Cove. Lock or panic both work.
2. Drag Cove from Applications to the Bin.
3. Delete `~/Library/Application Support/Cove`. That folder holds the encrypted profile, the engine and the settings. Deleting it deletes your browsing data for good.

The README in the DMG has the same three steps.
