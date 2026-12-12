COVE 1.5

Install
1. Drag Cove onto the Applications folder in this window.
2. In Applications, right-click Cove, choose Open, then Open again.
   If macOS still refuses, go to System Settings, Privacy & Security,
   scroll down and click Open Anyway.
3. Choose your password.

If it still will not open, paste this into Terminal and try again:
xattr -cr /Applications/Cove.app

Cove needs macOS 13 or newer. The browser engine comes inside Cove,
so the first launch works without internet. Cove looks for engine
updates online at each unlock.

Upgrading
Install over the old Cove. Your profile, bookmarks, settings and
password carry over from 1.0 through 1.4. A 1.0 School profile stays
on disk, unused, until you remove it in Settings, Lock and Security.

Passwords
- There is no password recovery. Forget the password and the profile
  is gone.
- Ten wrong tries lock you out for 5 minutes. That only slows someone
  down at the lock screen. The password itself protects you, so use
  12 or more characters.

Shortcuts (change any of them in Settings, Shortcuts)
These two work from any app:
Control+Option+Command+L   Lock now
Control+Option+Command+X   Panic: hide everything, lock and quit

These work while Cove is in front:
Command+K                  Command bar
Command+,                  Settings
Command+L                  Address field
Command+D                  Bookmark this page
Command+Shift+B            Bookmarks bar
Command+Shift+N            Private window
Command+Shift+S            Screenshot
Option+Command+A           Ad blocker on or off
Option+Command+V           VPN on or off
Option+Command+M           Mute or unmute the tab
Option+Command+S           Tabs in a sidebar
Option+Command+P           Pop out the video
Option+Command+T           YouTube transcript
Control+Shift+S            Split screen
Control+Shift+G            Group tabs
Control+Shift+E            Fold or unfold a tab group
[ and ]                    Slower or faster YouTube video

Panic
Panic hides every Cove window at once, with no animation, and stops
all sound. Then Cove locks, closes the encrypted volume and quits, so
no icon stays in the Dock or the menu bar. Next time you open Cove it
asks for your password and your tabs come back. Private windows do
not come back.

Remote Watch Guard
If someone starts watching or controlling this Mac through Screen
Sharing or Remote Management, Cove does what the panic key does: it
hides, goes silent, locks and quits. Nothing is deleted. While the
session lasts, Cove will not unlock and only says "Unavailable right
now". A refused try does not count as a wrong password. You can turn
the guard off, or choose Lock only or Hide only, in Settings, Lock
and Security.
The guard is best effort. It reacts in about 1 to 2 seconds, so a
watcher may see Cove for a moment. It cannot hide anything from
someone with full administrator or MDM control of the Mac.
To turn off Remote Management: System Settings, General, Sharing,
Remote Management. If that switch is locked, an organization manages
your Mac.

Tabs
- Command+K finds any open tab by its title or address, in every
  window. Type "t " first to see only tabs.
- Tabs you have not used for 10 minutes go to sleep to free memory.
  A sleeping tab is dimmed with a small moon and wakes when you click
  it. Change the time, or turn it off, in Settings, Tabs.
- After an unlock only the tab in front of each window loads. The
  others load when you click them.

Good to know
- Downloads and screenshots are saved inside the encrypted profile.
  Copies you move elsewhere are not protected.
- The VPN (Touch VPN, free, no login) covers pages in Cove, not
  other apps on the Mac. It starts off; its switch sits next to the
  ad blocker's in the toolbar. Planet VPN is the backup: pick it in
  Settings, Extensions, VPN provider.
- Settings, Extensions, Network check measures page loads with
  each setting and names the slowest one.
- Press Esc on the lock screen to use other apps. Cove stays locked.
- If another app already uses one of the two global shortcuts,
  Cove says so and suggests a free one in Settings, Shortcuts.

Uninstall
1. Quit Cove.
2. Drag Cove from Applications to the Trash.
3. Delete the folder Library/Application Support/Cove in your home
   folder. This deletes your profile for good.
That is everything Cove keeps on the Mac.
