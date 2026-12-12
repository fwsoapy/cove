#!/usr/bin/env python3
"""Cove 1.5 on the real app: unlock time per phase (1.4.1 before, 1.5 after), nothing in the menu bar, the app menu,
the two row toolbar at three window sizes, full screen, page full screen, the icon sheet and the network check."""
import os, json, re, shutil, socketserver, subprocess, sys, threading, time
from pathlib import Path

sys.path.insert(0, os.path.dirname(__file__))
from e2e import (check, maybe, Cove, Web, settings, settings_file, install_from_dmg, timed_open, mounted, wait_for, shot, front,
                 browser_windows, run, ROOT, SHOTS, SUPPORT, IMAGE, PORT, SITE, PW, OLD_DMG)

SCRATCH = Path("/tmp/cove15")
SIZES = [(800, 500), (1280, 800), (1440, 900)]
CONTROLS = ["back", "reload", "address", "adblock", "vpn", "extensions", "split", "star"]
numbers = {}


def open_times(c, password, n=3):
    """Locks and opens n times; the warm opens' launcher log lines and 1.5's own phases."""
    out = []
    for _ in range(n):
        c("lock")
        wait_for(lambda: not mounted(), 30, 0.5)
        time.sleep(2)
        t = time.time()
        r = c("open", timeout=150, password=password)
        wall = round(time.time() - t, 2)
        wait_for(lambda: "windows" in (c.state()[0] or {}), 60, 1)
        time.sleep(2)
        log = (SUPPORT / "cove.log").read_text() if (SUPPORT / "cove.log").exists() else ""
        line = ([l for l in log.splitlines() if "seconds: " in l] or [""])[-1]
        steps = dict((k, float(v)) for k, v in re.findall(r"(mounted|configured|started|window|ready) ([\d.]+)", line))
        out.append({"ok": r.get("ok") is True, "wall": wall, "log": steps, "phases": c.state()[1].get("startup", [])})
    print("open times", json.dumps(out))
    return out


def status_items():
    exe = SCRATCH / "statusitems"
    if not exe.exists():
        SCRATCH.mkdir(exist_ok=True)
        subprocess.run(["swiftc", "-O", "-o", str(exe), str(Path(__file__).parent / "statusitems.swift")], check=True)
    return json.loads(subprocess.run([str(exe)], capture_output=True, text=True).stdout or "[]")


def cove_pids(c):
    own = {c.p.pid, c.state()[1].get("pid", 0)}
    return own | {int(p) for p in subprocess.run(["pgrep", "-f", "Cove.app/"], capture_output=True, text=True).stdout.split()}


def menu_bar(c, name):
    """No status item belongs to Cove or its engine; the menu bar strip is saved for the report."""
    items = status_items()
    mine = [i for i in items if i["pid"] in cove_pids(c) or i["owner"].lower().startswith("cove")]
    subprocess.run(["screencapture", "-x", "-R", "0,0,1920,40", str(SHOTS / f"menubar-{name}.png")])
    for i in mine:
        print("menu bar item from", subprocess.run(["ps", "-o", "command=", "-p", str(i["pid"])], capture_output=True, text=True).stdout[:300])
    check(f"no Cove item in the menu bar ({name})", not mine, (mine, [i["owner"] for i in items]))


def overlaps(a, b):
    return a and b and a[0] < b[0] + b[2] - 0.5 and b[0] < a[0] + a[2] - 0.5 and a[1] < b[1] + b[3] - 0.5 and b[1] < a[1] + a[3] - 0.5


def layout_check(c, label, rows):
    p = c.probe()
    f = (front(p) or [{}])[0]
    ctl = f.get("controls", {})
    boxes = {k: ctl.get(k) for k in CONTROLS}
    clash = [(a, b) for i, a in enumerate(CONTROLS) for b in CONTROLS[i + 1:] if overlaps(boxes[a], boxes[b])]
    bar = f.get("toolbar", [])
    inside = all(v and v[0] >= bar[0] - 0.5 and v[0] + v[2] <= bar[0] + bar[2] + 0.5 for v in boxes.values()) if bar else False
    check(f"{label}: {rows} toolbar row(s)", f.get("rows") == rows, f.get("rows"))
    check(f"{label}: no two controls overlap", not clash, (clash, boxes))
    check(f"{label}: every control is inside the window", inside, (bar, boxes))
    check(f"{label}: the address pill has room", (boxes.get("address") or [0, 0, 0])[2] >= 120, boxes.get("address"))
    if rows == 2 and bar:
        check(f"{label}: tabs above, navigation below", (boxes.get("back") or [0, 0])[1] >= bar[1] + 30, (bar, boxes.get("back")))
    marks = f.get("bookmarks", [])
    nav_bottom = max((v[1] + v[3] for v in boxes.values() if v), default=0)
    check(f"{label}: the bookmarks bar is its own row below", all(m and m[1] >= nav_bottom - 0.5 for m in marks), (nav_bottom, marks[:3]))
    return f


def fullscreen(c, on):
    c("shell", message={"type": "fullscreen", "on": on})
    return wait_for(lambda: (front(c.probe()) or [{}])[0].get("fullScreen") is on, 15, 0.5)


def extra_toolbar_windows(p):
    """The engine's own full screen toolbar and overlay windows: the second tab row and address bar of 1.4."""
    # macOS's own _NSFullScreenTransitionOverlayWindow only exists while the full screen animation plays.
    return [w for w in p.get("windows", []) if w["alpha"] > 0.05 and ("FullScreen" in w["class"] or "Overlay" in w["class"])
            and w["class"] != "_NSFullScreenTransitionOverlayWindow"]


def main():
    SHOTS.mkdir(exist_ok=True)
    threading.Thread(target=socketserver.ThreadingTCPServer(("127.0.0.1", PORT), Web).serve_forever, daemon=True).start()
    site = f"http://{SITE}.localhost:{PORT}"

    # ---------- before: 1.4.1's unlock ----------
    if OLD_DMG.exists():
        install_from_dmg(OLD_DMG, checks=False)
        settings(idleSeconds=3600)
        c = Cove()
        time.sleep(3)
        c("setup", timeout=420, password=PW)
        timed_open(c, PW)
        wait_for(lambda: "windows" in (c.state()[0] or {}), 60, 2)
        time.sleep(20)
        # 1.4.1 right after a fresh setup: was its VPN (CyberGhost) on without being asked, and did it hold the proxy?
        old = c.test("trace", seconds=25) or {}
        numbers["before_vpn"] = {"setting": settings_file().get("vpn"), "proxy": old.get("proxy"),
                                 "extensions": [(e.get("name", "")[:30], e.get("enabled")) for e in c.state()[0].get("extensions", [])]}
        print("1.4.1 after a fresh setup", numbers["before_vpn"])
        numbers["before"] = open_times(c, PW)
        c("lock")
        c.p.terminate()
        c.p.wait(20)
        shutil.rmtree(IMAGE, ignore_errors=True)
        for f in ("settings.json", "cove.log"):
            (SUPPORT / f).unlink(missing_ok=True)

    # ---------- 1.5 ----------
    install_from_dmg(checks=False)
    settings(idleSeconds=3600)
    c = Cove()
    time.sleep(3)
    menu_bar(c, "first-start")
    r = c("setup", timeout=420, password=PW)
    check("1.5 setup works", r.get("ok") is True, r)
    menu_bar(c, "locked")
    st = c.state()[1]
    want = ["Lock Now", "Battery Saver", "Change Password…", "Copy Diagnostics", "Quit Cove"]
    check("the launcher's Cove menu has what the menu bar item had", all(any(w.split("…")[0] in m for m in st.get("appMenu", [])) for w in want[1:]),
          st.get("appMenu"))
    timed_open(c)
    wait_for(lambda: "windows" in (c.state()[0] or {}), 60, 2)
    time.sleep(5)
    menu_bar(c, "open")
    p = c.probe()
    check("the browser's Cove menu has Lock Now, Battery Saver, Change Password, Copy Diagnostics and Settings",
          all(any(w in m for m in p.get("appMenu", [])) for w in ["Lock Now", "Battery Saver", "Change Password", "Copy Diagnostics", "Cove Settings"]),
          p.get("appMenu"))
    for q, title in (("lock", "Lock"), ("battery", "Battery"), ("password", "Change password"), ("diagnostics", "diagnostics"),
                     ("settings", "Settings"), ("quit", "Quit")):
        c.command("commandBar", wait=0.8)
        for _ in range(2):
            c("shell", message={"type": "commandQuery", "text": q})
            time.sleep(1)
            rows = [x["title"] for x in (c.probe().get("commandRows") or {}).get("rows", [])]
            if any(title.lower() in t.lower() for t in rows):
                break
        check(f"the command bar finds '{q}'", any(title.lower() in t.lower() for t in rows), rows)
        c("shell", message={"type": "commandKey", "key": "escape"})
        time.sleep(0.4)

    # ---------- unlock time ----------
    numbers["after"] = open_times(c, PW)
    last = numbers["after"][-1]["phases"]
    names = [x[0] for x in last]
    check("Settings, About lists each unlock step", {"Password check and mount", "Engine check", "Browser launch", "Show the window"} <= set(names), names)
    d = c("diagnostics").get("text", "")
    check("Copy Diagnostics has the last unlock's steps", "last unlock" in d and "Password check and mount" in d, d[-600:])
    check("diagnostics carry no addresses", "http" not in d and SITE not in d, d[-600:])
    warm = [max((x[2] for x in o["phases"] if x[0] == "Show the window"), default=99) for o in numbers["after"][1:]]
    print("warm unlock to window", warm)
    maybe("warm unlock shows the window in under 3 s", bool(warm) and min(warm) < 3, warm)

    # ---------- the two row toolbar at three sizes, then vertical tabs ----------
    c.act("open", url=site + "/sample/plain", wait=3)
    c.act("bookmark", title="Bar mark", url="https://example.com/bar", parent="1", wait=1)
    for w, h in SIZES:
        c.test("resize", width=w, height=h)
        time.sleep(1.5)
        layout_check(c, f"{w}x{h}", 2)
        shot(f"layout-{w}x{h}")
    c("set", key="verticalTabs", value=True)
    time.sleep(1.5)
    for w, h in SIZES:
        c.test("resize", width=w, height=h)
        time.sleep(1.5)
        layout_check(c, f"vertical tabs {w}x{h}", 1)
        shot(f"layout-vertical-{w}x{h}")
    c("set", key="verticalTabs", value=False)
    time.sleep(1)

    # ---------- macOS full screen ----------
    c.test("resize", width=1280, height=800)
    time.sleep(1)
    check("full screen: entering works", fullscreen(c, True))
    time.sleep(2)
    p = c.probe()
    f = (front(p) or [{}])[0]
    check("full screen: no second tab row or address bar from the engine", not extra_toolbar_windows(p), extra_toolbar_windows(p))
    check("full screen: Cove's toolbar hides until the pointer reaches the top", f.get("toolbarShown") is False, f)
    shot("fullscreen-hidden")
    c("shell", message={"type": "reveal", "on": True})
    time.sleep(0.8)
    p = c.probe()
    f = (front(p) or [{}])[0]
    check("full screen: the top edge brings back one toolbar", f.get("toolbarShown") is True and len([x for x in front(p) if x.get("toolbarShown")]) == 1, f)
    check("full screen: still no engine toolbar", not extra_toolbar_windows(p), extra_toolbar_windows(p))
    layout_check(c, "full screen", 2)
    shot("fullscreen-revealed")
    c.act("newTab", wait=1.5)
    c("shell", message={"type": "reveal", "on": True})
    time.sleep(0.8)
    p = c.probe()
    check("full screen: a new tab keeps one toolbar", not extra_toolbar_windows(p) and (front(p) or [{}])[0].get("tabs", 0) >= 2, front(p))
    shot("fullscreen-tabs")
    c.command("split", wait=2)
    p = c.probe()
    check("full screen: split screen keeps one toolbar", not extra_toolbar_windows(p), extra_toolbar_windows(p))
    shot("fullscreen-split")
    c.command("split", wait=1.5)
    c("set", key="fullscreenToolbar", value=True)
    time.sleep(1)
    c("shell", message={"type": "reveal", "on": False})
    time.sleep(1)
    check("full screen: 'Always show the toolbar' keeps it up", (front(c.probe()) or [{}])[0].get("toolbarShown") is True, front(c.probe()))
    shot("fullscreen-always")
    c("set", key="fullscreenToolbar", value=False)
    # Mission Control shows every Space; afterwards the full screen window is as it was.
    subprocess.run(["open", "-a", "Mission Control"])
    time.sleep(2)
    shot("fullscreen-mission-control")
    subprocess.run(["osascript", "-e", 'tell application "System Events" to key code 53'])
    time.sleep(2)
    p = c.probe()
    check("full screen: after Mission Control there is still one toolbar", not extra_toolbar_windows(p) and (front(p) or [{}])[0].get("fullScreen") is True, front(p))
    check("full screen: leaving works", fullscreen(c, False))
    time.sleep(2)
    p = c.probe()
    f = (front(p) or [{}])[0]
    check("after full screen: two rows and the toolbar is back", f.get("rows") == 2 and f.get("toolbarShown") is True and not extra_toolbar_windows(p), f)
    shot("fullscreen-left")
    # Twice more, quickly: entering and leaving must not leave a toolbar behind.
    for _ in range(2):
        fullscreen(c, True)
        time.sleep(1.5)
        fullscreen(c, False)
        time.sleep(1.5)
    p = c.probe()
    check("full screen in and out twice more: one toolbar, nothing left over", not extra_toolbar_windows(p) and len(front(p)) == 1, (front(p), extra_toolbar_windows(p)))

    # ---------- page full screen (a video's full screen button) ----------
    c.act("open", url=site + "/video", wait=3)
    c.test("eval", code="document.documentElement.requestFullscreen().then(()=>1)")
    ok = wait_for(lambda: (front(c.probe()) or [{}])[0].get("pageFullScreen") is True, 10, 0.5)
    time.sleep(1.5)
    f = (front(c.probe()) or [{}])[0]
    check("page full screen hides all of Cove's bars", ok and f.get("toolbarShown") is False and not f.get("bar") and not f.get("sidebar"), f)
    shot("page-fullscreen")
    c.test("eval", code="document.exitFullscreen().then(()=>1)")
    wait_for(lambda: (front(c.probe()) or [{}])[0].get("pageFullScreen") is False, 10, 0.5)
    time.sleep(2)
    f = (front(c.probe()) or [{}])[0]
    check("leaving page full screen brings the toolbar back", f.get("toolbarShown") is True and f.get("rows") == 2, f)

    # ---------- icons ----------
    sheet = SHOTS / "icons.png"
    c("shell", message={"type": "iconSheet", "path": str(sheet)})
    check("icon sheet drawn (every icon at 16, 20 and 24 points, 1x and 2x)", wait_for(sheet.exists, 10), sheet)
    shot("toolbar-icons")

    # ---------- network check ----------
    ext = {e["id"]: e for e in c.state()[0].get("extensions", [])}
    before = (settings_file().get("adblock", True), settings_file().get("vpn", False))
    r = c("ask", reply="netcheckResult", seconds=900, timeout=930, message={"type": "act", "do": "networkCheck", "full": True})
    a = r.get("answer") or {}
    rows = a.get("rows", [])
    print("network check", json.dumps(a, indent=1))
    numbers["netcheck"] = a
    names = [x.get("name") for x in rows]
    check("network check measures direct, ad blocker, each VPN and both", len(rows) >= 5 and names[:2] == ["Direct", "Ad blocker"], names)
    check("network check ends with one plain sentence", isinstance(a.get("summary"), str) and a["summary"].endswith("."), a.get("summary"))
    direct = rows[0] if rows else {}
    loaded = [x for x in direct.get("sites", []) if x.get("load") is not None]
    check("network check: the direct case loads the sites", len(loaded) >= 8, direct)
    protocols = {x.get("site"): x.get("protocol") for x in direct.get("sites", [])}
    maybe("QUIC (HTTP/3) is used where sites offer it", "h3" in protocols.values(), protocols)
    check("network check puts the switches back", (settings_file().get("adblock", True), settings_file().get("vpn", False)) == before, settings_file())
    check("network check leaves no history", not [u for u in (c.test("historyUrls") or []) if "wikipedia" in u or "nytimes" in u])
    c.command("settings", wait=1.5)
    shot("settings-network-check")
    c.command("settings", wait=0.3)
    # The same sites from outside the browser: what this Mac's connection gives with no browser at all.
    base = []
    for u in ["https://www.google.com/", "https://en.wikipedia.org/wiki/Main_Page", "https://www.amazon.com/", "https://www.youtube.com/",
              "https://www.reddit.com/", "https://www.bing.com/", "https://www.apple.com/", "https://github.com/", "https://www.nytimes.com/",
              "https://www.microsoft.com/"]:
        o = subprocess.run(["curl", "-s", "-o", "/dev/null", "-m", "20", "-w", "%{time_namelookup} %{time_starttransfer} %{time_total}", u],
                           capture_output=True, text=True).stdout.split()
        if len(o) == 3:
            base.append({"site": u, "dns": round(float(o[0]) * 1000), "ttfb": round(float(o[1]) * 1000), "total": round(float(o[2]) * 1000)})
    numbers["curl"] = base
    print("curl baseline", json.dumps(base))

    # ---------- the VPN switch moves pages to another address ----------
    def page_ip():
        c.act("open", url="https://www.cloudflare.com/cdn-cgi/trace?r=" + str(time.time()), wait=5)
        tab = next((t for w in c.state()[0].get("windows", []) for t in w["tabs"] if "cdn-cgi/trace" in (t["url"] or "")), None)
        text = (c.test("eval", tab=tab["id"], code="document.body.innerText") or "") if tab else ""
        if tab:
            c.act("close", tab=tab["id"], wait=1)
        return next((l[3:] for l in str(text).splitlines() if l.startswith("ip=")), "")
    for provider in ("touch", "planet"):
        c("set", key="vpnProvider", value=provider)
        time.sleep(2)
        direct_ip = page_ip()
        c.command("vpn", wait=1)
        wait_for(lambda: (c.test("trace", seconds=20) or {}).get("proxy") is True, 60, 2)
        time.sleep(5)
        via_ip = page_ip()
        info = c.test("trace", seconds=20) or {}
        print(provider, "connect rounds", info.get("connectLog"))
        numbers.setdefault("vpnSwitch", {})[provider] = {"changed": bool(via_ip) and via_ip != direct_ip, "proxy": info.get("proxy")}
        maybe(f"{provider}: the VPN switch moves pages to another address", bool(via_ip) and via_ip != direct_ip, (direct_ip == via_ip, info.get("loc")))
        shot(f"vpn-{provider}-on")
        c.command("vpn", wait=1)
        wait_for(lambda: (c.test("trace", seconds=20) or {}).get("proxy") is False, 30, 2)
        check(f"{provider}: off again releases the proxy", (c.test("trace", seconds=20) or {}).get("proxy") is False)
    c("set", key="vpnProvider", value="touch")

    (SHOTS / "numbers15.json").write_text(json.dumps(numbers, indent=1))
    c("lock")
    menu_bar(c, "locked-again")
    c.p.terminate()


def crash_reports(since):
    """The engine's crash reports since the test began: the exception and the crashed thread's frames, to find the cause."""
    for f in sorted(Path.home().glob("Library/Logs/DiagnosticReports/*.ips")):
        if f.stat().st_mtime < since:
            continue
        text = f.read_text(errors="replace")
        try:
            body = json.loads(text.split(chr(10), 1)[1])
        except Exception:
            print("crash report", f.name, text[:3000])
            continue
        images = body.get("usedImages", [])
        th = body.get("threads", [])[body.get("faultingThread", 0)] if body.get("threads") else {}
        print("CRASH", f.name, body.get("procName"), json.dumps(body.get("exception")), body.get("asi"))
        for fr in th.get("frames", [])[:40]:
            img = images[fr.get("imageIndex", 0)].get("name", "?") if images else "?"
            print("   ", img, fr.get("symbol", ""), fr.get("imageOffset"))


def guarded():
    since = time.time()
    try:
        main()
    finally:
        crash_reports(since)


if __name__ == "__main__":
    run(guarded, "results15")
