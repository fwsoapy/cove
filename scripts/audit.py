#!/usr/bin/env python3
"""Cove 1.4 audit on a Mac, from the built DMG: the panic key in every state it must work in, timed, and a picture
plus an automatic layout check of every screen and state Cove has, at three window sizes and with the macOS
accessibility display settings on."""
import json, os, re, shutil, signal, subprocess, sys, time
from pathlib import Path

sys.path.insert(0, os.path.dirname(__file__))
import e2e
from e2e import (APP, MOUNT, PORT, PW, ROOT, SUPPORT, SITE, PRIVATE, Cove, Web, all_tabs, check, engine_processes, front,
                 install_from_dmg, maybe, mounted, run, settings, socketserver, tab_of, threading, timed_open, urls, wait_for)

OUT = ROOT / "shots/audit"
e2e.SHOTS = OUT
ONSCREEN, PRESSKEY = "/tmp/onscreen", "/tmp/presskey"
SIZES = [(800, 500), (1280, 800), (1440, 900)]
SECTIONS = ["General", "Appearance", "Tabs", "Lock and Security", "Extensions", "Bookmarks", "Shortcuts", "Video and YouTube",
            "Screenshots", "Battery", "Updates", "Privacy", "Sites", "About"]
site = f"http://{SITE}.localhost:{PORT}"
found = {}      # picture name -> layout issues the app reported for it
panics = []     # one entry per panic state


def shot(name, audit=None, web=False):
    """A picture of the whole screen, and the shell's own check of the windows on it (and of the new tab page)."""
    time.sleep(0.6)
    e2e.shot(name)
    if audit is not None:
        a = audit("audit", seconds=8).get("answer") or {}
        issues = a.get("issues", []) if isinstance(a, dict) else []
        if web:
            w = audit.test("layout") or {}
            issues += [dict(i, web=True) for i in (w.get("issues") or [])]
            if w.get("sideScroll"):
                issues.append({"kind": "sideScroll", "web": True})
        found[name] = issues


def lock_screen_pictures(c):
    """The lock screen in each state it has, drawn by the launcher."""
    c("lockScreen", password="", message="")
    shot("lock-empty")
    c("lockScreen", password="typing a password", message="")
    shot("lock-typing")
    c("lockScreen", password="", message="Wrong password", wrong=True)
    e2e.shot("lock-wrong-shake")
    time.sleep(0.8)
    shot("lock-wrong")
    c("lockScreen", password="", message="Too many tries. Wait 5 min.")
    shot("lock-lockout")
    # 1.4: what the lock screen says while someone watches through Screen Sharing.
    c("lockScreen", password="", message="Unavailable right now", wrong=True)
    time.sleep(0.8)
    shot("lock-unavailable")
    c("lockScreen", password="", message="")


def tabs_open(c, n, path="/page"):
    have = len(all_tabs(c))
    for i in range(have, n):
        c.act("open", url=f"{site}{path}{i}", wait=0.4)
    wait_for(lambda: len(all_tabs(c)) >= n, 20, 1)


def main_window_pictures(c, w, h):
    tag = f"{w}x{h}"
    c.test("resize", width=w, height=h)
    time.sleep(1)
    keep = [t["id"] for t in all_tabs(c)]
    shot(f"main-1tab-{tag}", c, web=True)
    tabs_open(c, 5)
    shot(f"main-5tabs-{tag}", c)
    c.act("open", url=site + "/long", wait=2)
    shot(f"main-long-titles-{tag}", c)
    tabs_open(c, 30)
    shot(f"main-30tabs-{tag}", c)
    # Sound and mute icons.
    c.act("open", url=site + "/video", wait=2)
    v = tab_of(c, "/video")
    if v:
        c.test("eval", tab=v["id"], code="window.play ? window.play() : 'not yet'")
    c.act("open", url=site + "/sound", wait=1.5)
    s = tab_of(c, "/sound")
    if s:
        c.act("mute", tab=s["id"], on=True, wait=1)
    shot(f"main-sound-and-mute-{tag}", c)
    # 1.4: sleeping tabs, dimmed with a moon.
    for t in [t for t in all_tabs(c) if not t["active"] and "/page" in (t.get("url") or "")][:3]:
        c.act("sleep", tab=t["id"], wait=0.3)
    time.sleep(1.2)
    shot(f"main-sleeping-tabs-{tag}", c)
    c.command("group", wait=1.5)
    shot(f"main-tab-group-{tag}", c)
    c.command("split", wait=2)
    shot(f"main-split-{tag}", c)
    c.command("split", wait=1.5)
    c("set", key="verticalTabs", value=True)
    time.sleep(1.5)
    shot(f"main-sidebar-{tag}", c)
    c("set", key="sidebarCollapsed", value=True)
    time.sleep(1)
    shot(f"main-sidebar-folded-{tag}", c)
    c("set", key="sidebarCollapsed", value=False)
    c("set", key="verticalTabs", value=False)
    time.sleep(1)
    # The address pill.
    c.act("open", url=site + "/a/very/long/path/that/keeps/going/" + "segment/" * 12 + "?query=" + "x" * 60, wait=2)
    shot(f"address-long-url-{tag}", c)
    c.command("address", wait=0.8)
    shot(f"address-focused-{tag}", c)
    c.command("address", wait=0.3)
    c.command("bookmark", wait=1.2)
    shot(f"address-starred-and-toast-{tag}", c)
    c.command("siteSettings", wait=1)
    shot(f"site-popover-{tag}", c)
    c.command("siteSettings", wait=0.6)
    c.command("adblock", wait=1)
    c.command("vpn", wait=1)
    shot(f"toolbar-switches-off-{tag}", c)
    c.command("adblock", wait=1)
    c.command("vpn", wait=1)
    shot(f"toolbar-switches-on-{tag}", c)
    # Back to the one tab the size started with.
    for t in all_tabs(c):
        if t["id"] not in keep:
            c.act("close", tab=t["id"], wait=0.05)
    time.sleep(1.5)


def other_pictures(c):
    c.test("resize", width=1280, height=800)
    # Bookmarks bar with a folder that has many items with long names, and its dropdown open.
    c("set", key="bookmarksBar", value=True)
    c.act("newFolder", parent="1", title="Reading list with a rather long folder name", wait=1.5)
    folder = next((n for n in (e2e.bar_marks(c).get("children") or []) if not n.get("url")), None)
    if folder:
        for i in range(24):
            c.act("bookmark", title=f"A bookmark with a long descriptive title number {i} that goes on", url=f"{site}/mark{i}", parent=folder["id"], wait=0.05)
    for i in range(8):
        c.act("bookmark", title=f"Site {i}", url=f"{site}/bar{i}", parent="1", wait=0.05)
    time.sleep(2)
    c.act("open", url="chrome://newtab/", wait=2)
    shot("bookmarks-bar", c, web=True)
    c("shell", message={"type": "openFolder"})
    shot("bookmarks-folder-open", c)
    # 1.4: moved through with the keyboard, the selection has a focus ring.
    for k in ("down", "down", "down"):
        c("shell", message={"type": "folderKey", "key": k})
    shot("bookmarks-folder-keyboard", c)
    c("shell", message={"type": "folderKey", "key": "escape"})
    c.command("bookmarksBar", wait=0.2)
    c.command("bookmarksBar", wait=1)

    # Every part of settings.
    for name in SECTIONS:
        c("shell", message={"type": "settingsSection", "name": name})
        shot("settings-" + name.lower().replace(" ", "-"), c)
        if name == "Lock and Security":
            # Remote Watch Guard sits below the fold.
            c("shell", message={"type": "settingsSection", "name": name, "end": True})
            shot("settings-guard", c)
    c("shell", message={"type": "settingsSection", "name": ""})

    # Command bar: tab results (one asleep, one muted, two in a group), empty, many results, none, very long text.
    tabs_open(c, 8)
    pages = [t for t in all_tabs(c) if "/page" in (t.get("url") or "")]
    if len(pages) >= 4:
        c.act("sleep", tab=pages[0]["id"], wait=0.5)
        c.act("mute", tab=pages[1]["id"], on=True, wait=0.3)
        c.test("group", tabs=[pages[2]["id"], pages[3]["id"]], color="green")
    c.command("commandBar", wait=0.6)
    shot("command-bar-empty", c)
    for name, text in (("tabs-only", "t "), ("tabs-and-more", "page"), ("many", "e"), ("none", "zqxjvwq"), ("long", "a search that someone typed which is far longer than the field is wide " * 2)):
        c("shell", message={"type": "commandQuery", "text": text})
        shot("command-bar-" + name, c)
    c.command("commandBar", wait=0.5)

    # Screenshot overlay and the thumbnail after a shot.
    c.act("open", url=site + "/tall", wait=2)
    c.command("shotRegion", wait=0.8)
    shot("screenshot-overlay", c)
    c("shell", message={"type": "selectRegion", "rect": [40, 40, 300, 200]})
    time.sleep(1.5)
    c.command("shotVisible", wait=1.5)
    shot("screenshot-thumbnail", c)

    # Notices: an engine update ready, on the new tab page and in settings.
    c("notice", text="Update 199.0.0.1 is ready and starts at the next unlock")
    c.act("open", url="chrome://newtab/", wait=2)
    shot("notice-update-newtab", c, web=True)
    c("shell", message={"type": "settingsSection", "name": "Updates"})
    shot("notice-update-settings", c)
    c("shell", message={"type": "settingsSection", "name": ""})
    c("notice", text="")


def accessibility_pictures():
    """macOS display settings: Reduce Motion, Reduce Transparency, Increase Contrast, then dark system appearance."""
    keys = ("reduceMotion", "reduceTransparency", "increaseContrast")
    for k in keys:
        subprocess.run(["defaults", "write", "com.apple.universalaccess", k, "-bool", "true"], capture_output=True)
    on = [k for k in keys if subprocess.run(["defaults", "read", "com.apple.universalaccess", k], capture_output=True, text=True).stdout.strip() == "1"]
    maybe("Reduce Motion, Reduce Transparency and Increase Contrast can be turned on on this runner", len(on) == 3, on)
    for variant, apply, undo in (
            ("accessibility", None, lambda: [subprocess.run(["defaults", "delete", "com.apple.universalaccess", k], capture_output=True) for k in keys]),
            ("system-dark", ["defaults", "write", "-g", "AppleInterfaceStyle", "Dark"], lambda: subprocess.run(["defaults", "delete", "-g", "AppleInterfaceStyle"], capture_output=True))):
        if apply:
            subprocess.run(apply)
        c = Cove()
        time.sleep(3)
        shot(f"{variant}-lock")
        r = timed_open(c)
        if r.get("ok"):
            time.sleep(4)
            shot(f"{variant}-main", c, web=True)
            c("shell", message={"type": "settingsSection", "name": "Appearance"})
            shot(f"{variant}-settings", c)
            c("shell", message={"type": "settingsSection", "name": ""})
            c.command("commandBar", wait=0.6)
            c("shell", message={"type": "commandQuery", "text": "e"})
            shot(f"{variant}-command-bar", c)
            c.command("commandBar", wait=0.4)
            c("lock")
        c.p.terminate()
        c.p.wait(20)
        undo()


# ---------- panic ----------

def log_text():
    f = SUPPORT / "cove.log"
    return f.read_text() if f.exists() else ""


def press(code, *mods):
    return subprocess.run([PRESSKEY, str(code), *mods], capture_output=True, text=True).stdout.strip()


def panic(c, state, keyboard=False):
    """Presses panic and measures what a person would notice. With keyboard, as real key presses while another app is
    in front; macOS may refuse synthetic keys on the runner, and then the driver makes the same call the hotkey does."""
    st = c("status")["status"]
    pids = [c.p.pid] + ([st["pid"]] if st.get("pid") else [])
    if keyboard:
        subprocess.run(["open", "-a", "Finder"])
        time.sleep(1)
    watch = subprocess.Popen([ONSCREEN, *map(str, pids)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    shown = int(watch.stdout.readline().split()[1])
    mark = len(log_text())
    t = time.time()
    watch.stdin.write("go\n")
    watch.stdin.flush()
    # Timed from the key press, or from when Cove got the command, to the last window leaving the screen.
    if keyboard:
        trusted = press(7, "ctrl", "opt", "cmd")
        by_key = wait_for(lambda: c.p.poll() is not None, 3, 0.05)
        maybe("panic pressed on the keyboard (Control+Option+Command+X) while another app is in front", by_key, trusted)
        if not by_key:
            watch.kill()
            return panic(c, state)
        at = int(trusted.split()[-1]) if trusted.split()[-1].isdigit() else 0
    else:
        at = int(c("panic", timeout=10).get("at") or 0)
    out = watch.stdout.readline().split()
    gone, back = (int(out[1]), int(out[3])) if len(out) == 6 else (99999, 99)
    if len(out) == 6 and at:
        gone = max(0, (int(out[5]) - at) // 1_000_000)
    quit_ok = wait_for(lambda: c.p.poll() is not None, 20, 0.05)
    unmounted = wait_for(lambda: not mounted(), 60, 0.1)
    unmount_s = round(time.time() - t, 2)
    engine_gone = wait_for(lambda: not engine_processes(), 20, 0.2)
    left = subprocess.run(["pgrep", "-fl", "Cove.app/Contents"], capture_output=True, text=True).stdout.strip()
    line = next((l for l in log_text()[mark:].splitlines() if "panic:" in l), "")
    # Cove logs when it got the key. Time before that is the system delivering the key press, which on the runner's
    # VM is synthetic and sometimes slow; it is reported apart from Cove's own time.
    began = re.search(r"began at (\d+)", line)
    delivery = None
    if began and len(out) == 6:
        delivery = max(0, (int(began.group(1)) - at) // 1_000_000) if at else None
        gone = max(0, (int(out[5]) - int(began.group(1))) // 1_000_000)
    r = {"state": state, "windowsBefore": shown, "hiddenMs": gone, "keyDeliveryMs": delivery, "cameBack": back, "unmountedS": unmount_s,
         "log": line.split("panic:")[-1].split(", began at")[0].strip()}
    panics.append(r)
    print("panic", json.dumps(r))
    # The goal is 100 ms. The hosted runner is a shared VM with no GPU, so a slower time there is reported, not failed;
    # past 300 ms something is wrong in Cove.
    maybe(f"panic ({state}): every Cove window hidden within 100 ms", shown > 0 and gone <= 100, r)
    check(f"panic ({state}): every Cove window hidden within 300 ms, even on the runner", shown > 0 and gone <= 300, r)
    check(f"panic ({state}): nothing comes back on screen", back == 0, r)
    check(f"panic ({state}): Cove quits (no Dock, menu bar or Cmd+Tab entry)", quit_ok and not left, left)
    check(f"panic ({state}): the browser engine is gone, so nothing plays", engine_gone)
    check(f"panic ({state}): the volume is unmounted", unmounted, r)
    return r


def fresh_open(c, why):
    s = c("status")["status"]
    check(f"after panic ({why}): Cove starts at the normal lock screen", s.get("phase") == "locked" and s.get("lockScreen") is True, s)
    r = timed_open(c)
    check(f"after panic ({why}): the password opens Cove again", r.get("ok") is True, r)
    wait_for(lambda: "windows" in (c.state()[0] or {}), 30, 1)


def panic_states():
    c = Cove()
    time.sleep(3)
    fresh_open(c, "first start")

    # The lock hotkey pressed on the keyboard, if the runner lets synthetic keys through.
    trusted = press(37, "ctrl", "opt", "cmd")
    locked = wait_for(lambda: c("status")["status"].get("phase") == "locked", 20, 0.5)
    maybe("Control+Option+Command+L pressed on the keyboard locks Cove", locked, trusted)
    if locked:
        fresh_open(c, "keyboard lock")
    elif wait_for(lambda: c("status")["status"].get("phase") != "open", 3, 0.5):
        # A lock that landed late on a slow runner: open again so the states below start from an open browser.
        wait_for(lambda: c("status")["status"].get("phase") == "locked", 30, 1)
        fresh_open(c, "late keyboard lock")
    # Cove 1.4's lunch mode key, pressed the same way: 1.5 has no lunch mode, so nothing may change.
    if locked:
        before = len([w for w in c.probe().get("windows", []) if w["alpha"] > 0.05])
        press(40, "ctrl", "opt", "cmd")
        time.sleep(2)
        after = len([w for w in c.probe().get("windows", []) if w["alpha"] > 0.05])
        check("Control+Option+Command+K (1.4's lunch mode) does nothing", c("status")["status"].get("phase") == "open" and after == before, (before, after))

    # 1. Normal browsing, with a private window that must not come back.
    c.act("open", url=site + "/normal", wait=2)
    c.act("newWindow", incognito=True, wait=2)
    pw = next((w for w in c.state()[0].get("windows", []) if w["incognito"]), None)
    if pw:
        c.act("go", tab=pw["tabs"][0]["id"], url=f"http://{PRIVATE}.localhost:{PORT}/", wait=3)
    check("a private window is open before panic", pw is not None)
    panic(c, "normal browsing", keyboard=True)
    c = Cove()
    time.sleep(3)
    fresh_open(c, "normal browsing")
    u = urls(c.state()[0])
    check("after panic: tabs come back", any("/normal" in x for x in u), u)
    check("after panic: the private window does not come back", not any(PRIVATE in x for x in u), u)

    def video():
        c.act("open", url=site + "/video", wait=2)
        v = tab_of(c, "/video")
        print("play", wait_for(lambda: c.test("eval", tab=v["id"], code="window.play ? window.play() : 'not yet'") == "running", 10, 1))
        return v

    # 2. Video playing.
    video()
    maybe("video is audible before panic", wait_for(lambda: c("status")["status"].get("audible") is True, 8, 0.5))
    panic(c, "video playing")
    c = Cove()
    time.sleep(3)
    fresh_open(c, "video playing")

    # 3. Picture in picture.
    v = video()
    c.command("pip", wait=2)
    maybe("picture in picture is open before panic", c.test("eval", tab=v["id"], code="!!document.pictureInPictureElement") is True)
    panic(c, "picture in picture")
    c = Cove()
    time.sleep(3)
    fresh_open(c, "picture in picture")

    # 4-6. Command bar, settings, screenshot overlay.
    for state, cmd, key in (("command bar open", "commandBar", "commandBar"), ("settings open", "settings", "settings"),
                            ("screenshot overlay open", "shotRegion", "region")):
        c.command(cmd, wait=1)
        check(f"{state} before panic", c.probe().get(key) is True)
        panic(c, state)
        c = Cove()
        time.sleep(3)
        fresh_open(c, state)

    # 8. Download running.
    c.act("open", url=site + "/bigfile", wait=3)
    check("a download is running before panic", any(d.get("state") == "in_progress" for d in (c.test("downloads") or [])), c.test("downloads"))
    panic(c, "download running")
    c = Cove()
    time.sleep(3)
    fresh_open(c, "download running")

    # 9. Volume busy: another process works inside it.
    busy = subprocess.Popen(["/bin/sleep", "600"], cwd=str(MOUNT))
    held = open(MOUNT / "held-open.txt", "w")
    held.write("busy")
    held.flush()
    panic(c, "volume busy")
    busy.kill()
    held.close()
    c = Cove()
    time.sleep(3)
    fresh_open(c, "volume busy")

    # 10. Lock screen showing.
    c("lock")
    check("lock screen is showing before panic", c("status")["status"].get("lockScreen") is True)
    panic(c, "lock screen showing")
    c = Cove()
    time.sleep(3)
    s = c("status")["status"]
    check("after panic (lock screen): Cove starts at the normal lock screen", s.get("phase") == "locked" and s.get("lockScreen") is True, s)
    c.p.terminate()
    c.p.wait(20)


def answer_microphone_prompt():
    """A test page that plays sound makes macOS on the runner ask whether Cove may use the microphone, and that prompt
    would cover every later picture. Answer "no" ahead of time; best effort, since the runner may not allow it."""
    db = Path.home() / "Library/Application Support/com.apple.TCC/TCC.db"
    for app in ("app.cove.engine", "app.cove.launcher"):
        r = subprocess.run(["sqlite3", str(db), "INSERT OR REPLACE INTO access (service, client, client_type, auth_value, auth_reason, "
                            f"auth_version, flags, last_modified) VALUES ('kTCCServiceMicrophone', '{app}', 0, 0, 4, 1, 0, {int(time.time())})"],
                           capture_output=True, text=True)
        print("microphone answered for", app, r.returncode, r.stderr.strip())


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    answer_microphone_prompt()
    threading.Thread(target=socketserver.ThreadingTCPServer(("127.0.0.1", PORT), Web).serve_forever, daemon=True).start()
    for name, out in (("onscreen", ONSCREEN), ("presskey", PRESSKEY)):
        subprocess.run(["swiftc", "-O", str(ROOT / f"scripts/{name}.swift"), "-o", out], check=True)
    install_from_dmg()
    settings(idleSeconds=3600)

    # A fresh install: the first launch wizard.
    c = Cove()
    time.sleep(4)
    shot("first-launch-wizard")
    r = c("setup", timeout=420, password=PW)
    check("fresh install: the first launch wizard sets up the profile", r.get("ok") is True, r)
    lock_screen_pictures(c)
    r = timed_open(c)
    check("the new profile opens", r.get("ok") is True, r)
    wait_for(lambda: "windows" in (c.state()[0] or {}), 30, 1)
    time.sleep(4)
    shot("newtab-no-top-sites", c, web=True)
    for w, h in SIZES:
        main_window_pictures(c, w, h)
    other_pictures(c)
    # Top sites fill in once pages have been visited a few times.
    for i in range(8):
        for _ in range(3):
            c.act("open", url=f"http://top{i}{SITE}.localhost:{PORT}/", wait=0.3)
    time.sleep(3)
    c.act("open", url="chrome://newtab/", wait=3)
    shot("newtab-many-top-sites", c, web=True)
    c("lock")
    c.p.terminate()
    c.p.wait(20)

    accessibility_pictures()
    panic_states()

    (OUT / "layout.json").write_text(json.dumps(found, indent=1))
    (OUT / "panic.json").write_text(json.dumps(panics, indent=1))
    worst = {k: v for k, v in found.items() if v}
    print("layout issues:", json.dumps(worst, indent=1)[:20000])
    check("layout: no clipped, overflowing or overlapping text, low contrast or unlabeled control on any screen",
          not any(i["kind"] in ("clipped", "overflow", "overlap", "contrast", "unlabeled", "sideScroll") for v in found.values() for i in v), worst)
    hidden = [p["hiddenMs"] for p in panics]
    print("panic hidden ms:", hidden, "unmounted s:", [p["unmountedS"] for p in panics])


if __name__ == "__main__":
    run(main, "audit-results")
