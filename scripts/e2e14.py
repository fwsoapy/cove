#!/usr/bin/env python3
"""Cove 1.4 on the real app: tab search, sleeping tabs, the bookmarks folder keys, taken global shortcuts and
Remote Watch Guard (simulated: CI cannot run a real Screen Sharing or Remote Desktop session)."""
import os, json, shutil, socket, subprocess, sys, threading, time, socketserver
from pathlib import Path

sys.path.insert(0, os.path.dirname(__file__))
import e2e
from e2e import (check, maybe, Cove, Web, settings, settings_file, install_from_dmg, timed_open, mounted, wait_for, shot, processes_usage,
                 engine_processes, bar_marks, rnd, run, ROOT, SHOTS, SUPPORT, IMAGE, PORT, SITE, PW, APP)

SCRATCH = Path("/tmp/cove14")
WIKI = ["Moon", "Sun", "Mars", "Venus", "Jupiter", "Saturn", "Earth", "Ocean", "River", "Mountain", "Forest", "Desert", "Volcano",
        "Glacier", "Island", "Lake", "Cloud", "Rain", "Snow", "Wind", "Tiger", "Lion", "Eagle", "Whale", "Dolphin", "Elephant",
        "Horse", "Owl", "Honey_bee", "Ant"]
results = {}


def tabs(c):
    t = c.test("tabs")
    return t if isinstance(t, list) else []


def window(c, urls):
    """A new window with these tabs. Many tabs take a while, so wait long enough that the test hook is never asked twice."""
    return c.test("window", seconds=90, urls=urls)


def tab(c, part):
    return next((t for t in tabs(c) if part in (t.get("url") or "")), None)


def rows(c):
    return (c.probe().get("commandRows") or {}).get("rows", [])


def query(c, text, wait=0.8):
    c("shell", message={"type": "commandQuery", "text": text})
    time.sleep(wait)
    return rows(c)


def key(c, name, wait=0.4):
    c("shell", message={"type": "commandKey", "key": name})
    time.sleep(wait)


def fake_process(name, *args):
    """A harmless program running under the given process name."""
    SCRATCH.mkdir(exist_ok=True)
    exe = SCRATCH / name
    shutil.copy("/bin/sleep", exe)
    return subprocess.Popen([str(exe), *(args or ["600"])])


def own_ip():
    for iface in ("en0", "en1"):
        ip = subprocess.run(["ipconfig", "getifaddr", iface], capture_output=True, text=True).stdout.strip()
        if ip:
            return ip
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.connect(("192.0.2.1", 9))
    return s.getsockname()[0]


class Listener:
    """A stand-in Screen Sharing server: takes connections on 5900 and holds them open."""
    def __init__(self, port=5900):
        self.held = []
        self.sock = socket.socket()
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.sock.bind(("0.0.0.0", port))
        self.sock.listen(16)
        threading.Thread(target=self.serve, daemon=True).start()

    def serve(self):
        while True:
            try:
                conn, _ = self.sock.accept()
                self.held.append(conn)
            except OSError:
                return

    def drop(self):
        for conn in self.held:
            conn.close()
        self.held = []


def guard_now(c, extra=None):
    return c("guard", extra=extra or [])


def launcher_gone(c, seconds):
    return wait_for(lambda: c.p.poll() is not None, seconds, 0.05)


def main():
    SHOTS.mkdir(exist_ok=True)
    threading.Thread(target=socketserver.ThreadingTCPServer(("127.0.0.1", PORT), Web).serve_forever, daemon=True).start()
    install_from_dmg(checks=False)
    settings(idleSeconds=3600)
    site = f"http://{SITE}.localhost:{PORT}"

    # ---------- a global shortcut another app already holds ----------
    hog_src = Path(__file__).parent / "hotkeyhog.swift"
    SCRATCH.mkdir(exist_ok=True)
    subprocess.run(["swiftc", "-O", "-o", str(SCRATCH / "hotkeyhog"), str(hog_src)], check=True)
    hog = subprocess.Popen([str(SCRATCH / "hotkeyhog"), "37"], stdout=subprocess.PIPE, text=True)  # 37: L, with Control, Option, Command
    print("hotkey hog", hog.stdout.readline().strip())
    # The engine ships inside Cove.app: setup must work with Google's engine servers out of reach.
    blocked = ["googlechromelabs.github.io", "storage.googleapis.com"]
    hosts = Path("/etc/hosts").read_text()
    def dns(): subprocess.run("sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder", shell=True)
    subprocess.run(["sudo", "tee", "-a", "/etc/hosts"], input="".join(f"0.0.0.0 {h}\n:: {h}\n" for h in blocked), text=True,
                   stdout=subprocess.DEVNULL, check=True)
    dns()
    reachable = subprocess.run(["curl", "-s", "-m", "5", "-o", "/dev/null", "https://googlechromelabs.github.io/"]).returncode == 0
    c = Cove()
    time.sleep(3)
    r = c("setup", timeout=420, password=PW)
    subprocess.run(["sudo", "tee", "/etc/hosts"], input=hosts, text=True, stdout=subprocess.DEVNULL, check=True)
    dns()
    check("1.4 setup works", r.get("ok") is True, r)
    log_text = (SUPPORT / "cove.log").read_text() if (SUPPORT / "cove.log").exists() else ""
    check("setup works with Google's engine servers blocked: the engine comes from inside Cove.app",
          not reachable and r.get("ok") is True and "engine from the app" in log_text and "engine download" not in log_text, (reachable, r))
    st = r.get("status", {})
    taken = st.get("hotkeyConflicts", {})
    check("a global shortcut another app holds is noticed at launch", "lock" in taken and "panic" not in taken, taken)
    check("a free shortcut is suggested in its place", taken.get("lock", "").startswith("ctrl+opt+cmd+") and taken.get("lock") != "ctrl+opt+cmd+l", taken)
    r = timed_open(c)
    check("unlock works with a taken shortcut", r.get("status", {}).get("phase") == "open", r)
    wait_for(lambda: "windows" in c.state()[0], 60, 2)
    time.sleep(3)
    c("shell", message={"type": "settingsSection", "name": "Shortcuts"})
    time.sleep(1.5)
    shot("shortcut-taken")
    c("shell", message={"type": "settingsSection", "name": ""})
    r = c("set", key="shortcuts.lock", value=taken.get("lock") or "ctrl+opt+cmd+j")
    check("taking the suggested shortcut clears the warning", r.get("status", {}).get("hotkeyConflicts") == {}, r)
    r = c("set", key="shortcuts.lock", value="ctrl+opt+cmd+l")
    check("changing a shortcut in settings to a taken one warns again", "lock" in r.get("status", {}).get("hotkeyConflicts", {}), r)
    hog.terminate()
    hog.wait(5)
    r = c("set", key="shortcuts.lock", value="ctrl+opt+cmd+l")
    check("once the other app lets go, the shortcut works without a warning", r.get("status", {}).get("hotkeyConflicts") == {}, r)

    # ---------- tab search: 50 tabs over 3 windows ----------
    names = [f"topic{i}" for i in range(50)]
    windows = []
    for part in (names[:17], names[17:34], names[34:]):
        windows.append(window(c, urls=[f"{site}/sample/{n}" for n in part]))
    wait_for(lambda: sum(1 for t in tabs(c) if t["title"].startswith("topic")) >= 50, 90, 2)
    all50 = [t for t in tabs(c) if t["title"].startswith("topic")]
    check("50 tabs open over 3 windows", len(all50) == 50 and len({t["title"] for t in all50}) == 50 and len({t["windowId"] for t in all50}) == 3, len(all50))
    by = {t["title"]: t for t in all50}
    # A group, a muted tab and a sleeping one, for the row details.
    c.test("group", tabs=[by["topic20"]["id"], by["topic21"]["id"]], color="green")
    c.act("mute", tab=by["topic22"]["id"], on=True, wait=0.5)
    c.act("sleep", tab=by["topic3"]["id"], wait=1.5)
    # Recently used first: topic5 then topic6 were the last two in front.
    c.act("activate", tab=by["topic5"]["id"], wait=1)
    c.act("activate", tab=by["topic6"]["id"], wait=1.5)
    c.command("commandBar", wait=0.8)
    found = query(c, "topic42")
    check("typing part of a title finds the tab first", bool(found) and found[0]["kind"] == "tab" and found[0]["title"] == "topic42", found[:3])
    found = query(c, "sample/topic17")
    check("typing part of the address finds the tab", any(r["kind"] == "tab" and r["title"] == "topic17" for r in found[:3]), found[:3])
    found = query(c, "topic4")
    check("tabs come before every other kind of result", [r["kind"] for r in found][:1] == ["tab"]
          and all(r["kind"] == "tab" for r in found[:sum(1 for r in found if r["kind"] == "tab")]), [r["kind"] for r in found])
    found = query(c, "t topic")
    check('"t " keeps the results to tabs', len(found) >= 10 and all(r["kind"] == "tab" for r in found), [r["kind"] for r in found])
    check("recently used tabs rank first", [r["title"] for r in found[:2]] == ["topic6", "topic5"], [r["title"] for r in found[:4]])
    shot("command-bar-tabs")
    found = query(c, "t topic3")
    row3 = next((r for r in found if r["title"] == "topic3"), {})
    check("a sleeping tab shows dimmed with a moon", row3.get("dim") is True and "moon" in row3.get("marks", []), row3)
    row22 = next((r for r in query(c, "t topic22") if r["title"] == "topic22"), {})
    check("a muted tab shows its muted mark", "speakerMuted" in row22.get("marks", []), row22)
    row20 = next((r for r in query(c, "t topic20") if r["title"] == "topic20"), {})
    check("a grouped tab shows its group color", row20.get("group") is True, row20)
    # Arrows and Enter: the second row of "t topic4" is a tab in another window.
    found = query(c, "t topic45")
    key(c, "enter", wait=2)
    t45 = tab(c, "/sample/topic45")
    st = c.state()[0]
    focused = next((w for w in st.get("windows", []) if w.get("focused")), {})
    check("Enter switches to the tab and brings its window forward", bool(t45) and t45["active"] and focused.get("id") == t45["windowId"], (t45, focused.get("id")))
    c.command("commandBar", wait=0.8)
    found = query(c, "t topic")
    target = found[1]["title"] if len(found) > 1 else ""
    key(c, "down")
    key(c, "enter", wait=2)
    t = tab(c, f"/sample/{target}")
    check("Down then Enter picks the next row", bool(t) and t["active"], (target, t))
    c.command("commandBar", wait=0.8)
    found = query(c, "t topic3")
    for _ in range(next((i for i, r in enumerate(found) if r["title"] == "topic3"), 0)):
        key(c, "down", wait=0.2)
    key(c, "enter", wait=3)
    t3 = tab(c, "/sample/topic3")
    check("a sleeping tab wakes when chosen", bool(t3) and t3["active"] and not t3["asleep"], t3)
    for w in windows:
        c.test("closeWindow", window=w)
    time.sleep(2)

    # ---------- bookmarks folder dropdown with the keyboard ----------
    c("set", key="bookmarksBar", value=True)
    c.act("newFolder", parent="1", title="Keys", wait=1.5)
    folder = next((m for m in bar_marks(c)["children"] if m.get("title") == "Keys"), {})
    c.act("newFolder", parent=folder.get("id"), title="Inner", wait=1)
    inner = next((m for m in bar_marks(c)["children"] if m.get("title") == "Keys"), {}).get("children", [{}])[0]
    c.act("bookmark", parent=inner.get("id"), title="Deep link", url=f"{site}/sample/deep", wait=0.5)
    c.act("bookmark", parent=folder.get("id"), title="Top link", url=f"{site}/sample/toplink", wait=1.5)
    c.act("open", url=f"{site}/sample/start", wait=2)
    c("shell", message={"type": "openFolder"})
    time.sleep(1)
    d = c.probe().get("dropdown", {})
    check("the folder dropdown opens", d.get("open") is True and d.get("rows") == ["Inner", "Top link"], d)
    fk = lambda k: (c("shell", message={"type": "folderKey", "key": k}), time.sleep(0.5))
    fk("down")
    d = c.probe().get("dropdown", {})
    check("Down selects the first item and shows a focus ring", d.get("selected") == 0 and d.get("focus") is True, d)
    shot("dropdown-focus")
    fk("right")
    d = c.probe().get("dropdown", {})
    check("Right opens the subfolder", d.get("depth") == 2 and "Deep link" in d.get("rows", []) and d.get("selected") == 1, d)
    fk("left")
    d = c.probe().get("dropdown", {})
    check("Left goes back a level", d.get("depth") == 1 and d.get("open") is True, d)
    fk("escape")
    check("Escape closes it", c.probe().get("dropdown", {}).get("open") is False)
    c("shell", message={"type": "openFolder"})
    time.sleep(1)
    fk("down"); fk("down"); fk("up"); fk("down")
    fk("enter")
    time.sleep(2)
    check("Enter opens the selected bookmark", tab(c, "/sample/toplink") is not None and c.probe().get("dropdown", {}).get("open") is False)

    # ---------- sleeping tabs: memory with 30 real pages ----------
    # Only the main window stays open, so the engine is far from its page-process limit and each site gets its own processes.
    main_window = (tab(c, "/sample/toplink") or {}).get("windowId")
    for w in {t["windowId"] for t in tabs(c)} - {main_window}:
        c.test("closeWindow", window=w)
    time.sleep(3)
    print("tabs open before the memory test:", len(tabs(c)))
    # The window's front tab is a local page, so all 30 real pages can sleep and their page processes can end.
    wiki = window(c, urls=[f"{site}/sample/wikifront"] + [f"https://en.wikipedia.org/wiki/{n}" for n in WIKI])
    wiki_tabs = lambda: [t for t in tabs(c) if t["windowId"] == wiki]
    wait_for(lambda: sum(1 for t in wiki_tabs() if "wikipedia" in t["title"].lower()) >= 28, 120, 3)
    time.sleep(20)
    loaded = sum(1 for t in wiki_tabs() if "wikipedia" in t["title"].lower())
    def memory():
        """The memory macOS charges to the engine's page processes (their footprint, as Activity Monitor shows it), in MB,
        and how many there are. Resident size would still count memory a page already gave back."""
        out = subprocess.run(["ps", "-axo", "pid=,rss=,command="], capture_output=True, text=True).stdout.splitlines()
        engine = [l.split(None, 2) for l in out if "Cove.app" in l or "Cove/Engine" in l]
        pids = [f[0] for f in engine if "--type=renderer" in f[2]]
        print("engine processes:", sorted(((int(f[1]) // 1024, f[2].split("--type=")[1].split()[0] if "--type=" in f[2] else "main") for f in engine), reverse=True)[:12])
        top = subprocess.run(["top", "-l", "1", "-stats", "pid,mem"], capture_output=True, text=True).stdout.splitlines()
        unit = {"K": 1 / 1024, "M": 1, "G": 1024, "B": 1 / 1048576}
        mb = 0.0
        for l in top:
            f = l.split()
            if len(f) == 2 and f[0] in pids:
                v = f[1].rstrip("+-")
                mb += float(v[:-1]) * unit.get(v[-1], 1)
        print("renderer footprints MB:", sorted((round(float(l.split()[1].rstrip("+-")[:-1]) * unit.get(l.split()[1].rstrip("+-")[-1], 1)) for l in top
                                                 if len(l.split()) == 2 and l.split()[0] in pids), reverse=True)[:12])
        return round(mb), len(pids)
    before, procs_before = memory()
    report = c.test("sleepSweep", seconds=60, wait=0)
    # Cove sweeps every minute; a page too busy to answer the first time is checked again on the next sweep.
    for _ in range(2):
        if not isinstance(report, dict) or "no answer" not in report.values():
            break
        time.sleep(5)
        again = c.test("sleepSweep", seconds=60, wait=0)
        if isinstance(again, dict):
            report = {k: (again.get(k, v) if v == "no answer" else v) for k, v in report.items()}
    time.sleep(60)
    after, procs_after = memory()
    asleep = sum(1 for t in wiki_tabs() if t["asleep"] and "wikipedia.org" in (t["url"] or ""))
    results["memory"] = {"what": "page (renderer) process footprint", "processesBefore": procs_before, "processesAfter": procs_after, "pages": loaded, "asleep": asleep, "beforeMB": before, "afterMB": after, "savedMB": before - after}
    print("sleeping tabs memory", results["memory"])
    check("30 real pages load", loaded >= 28, loaded)
    awake = {k: v for k, v in report.items() if v not in ("asleep now", "asleep", "in front", "not a web page")}
    # A page still busy loading may not answer the check in time, and is kept awake to be safe; allow a few.
    check("every tab not in front goes to sleep (within two sweeps)", isinstance(report, dict) and not awake, (asleep, awake))
    check("page memory goes down by at least half when the tabs sleep", after < before * 0.5, results["memory"])
    c.test("closeWindow", window=wiki)
    time.sleep(60)
    closed, procs_closed = memory()
    results["memory"].update({"afterClosingWindowMB": closed, "processesAfterClosing": procs_closed})
    print("for comparison, the same window closed:", results["memory"])

    # ---------- the never-sleep cases ----------
    host = lambda n: f"http://{n}{rnd()[:5]}.localhost:{PORT}"
    cases = {"plain": host("plain") + "/sample/plain", "pinned": host("pin") + "/sample/pinned", "sound": host("snd") + "/sound",
             "video": host("vid") + "/video", "site": host("awake") + "/sample/awake", "form": host("form") + "/sample/form",
             "upload": host("upl") + "/sample/upload", "download": host("dl") + "/sample/dl", "front": host("front") + "/sample/front"}
    win = window(c, urls=list(cases.values()))
    time.sleep(6)
    ids = {k: (tab(c, u) or {}).get("id") for k, u in cases.items()}
    # Sound needs the page in front to start, as it would for someone who pressed play.
    c.test("focus", window=win)
    c.act("activate", tab=ids["sound"], wait=1)
    playing = wait_for(lambda: c.test("eval", tab=ids["sound"], code="window.play ? window.play() : 'not yet'") == "running", 10, 1)
    audible = bool(wait_for(lambda: (tab(c, "/sound") or {}).get("audible"), 10, 1))
    print("sound tab playing", playing, "audible", audible)
    c.act("activate", tab=ids["front"], wait=1)
    c.act("pin", tab=ids["pinned"], on=True, wait=0.5)
    c.test("eval", tab=ids["video"], code="document.getElementById('v').muted=true; document.getElementById('v').play().then(()=>'ok')")
    c.act("site", host=(cases["site"].split("//")[1].split(":")[0]), key="awake", value=True, wait=1)
    c.test("eval", tab=ids["form"], code="document.body.insertAdjacentHTML('beforeend','<textarea id=t></textarea>'); document.getElementById('t').value='half a message'; 1")
    c.test("eval", tab=ids["upload"], code="document.body.insertAdjacentHTML('beforeend','<input type=file id=f>'); const d=new DataTransfer();"
                                          " d.items.add(new File(['x'],'a.txt')); document.getElementById('f').files=d.files; 1")
    c.test("eval", tab=ids["download"], code="setTimeout(() => location.href = '/bigfile', 100); 1")
    # A busy runner can take a while to start the download: sweep only once it is running.
    dl_host = cases["download"].split("//")[1].split("/")[0]
    started = wait_for(lambda: any(d.get("state") == "in_progress" and dl_host in d.get("url", "")
                                   for d in (c.test("downloads") or [])), 30, 1)
    print("download started", bool(started))
    time.sleep(2)
    report = c.test("sleepSweep", seconds=60, wait=0) or {}
    why = {k: report.get(str(v), "?") for k, v in ids.items()}
    print("why awake", why)
    check("an unused tab sleeps", why["plain"] == "asleep now", why)
    check("the tab in front never sleeps", why["front"] == "in front", why)
    check("a pinned tab stays awake (setting on)", why["pinned"] == "pinned", why)
    if audible:
        check("a tab playing sound stays awake", why["sound"] in ("sound", "recent sound", "playing"), why)
    else:
        # The runner has no sound output, so the engine never marks the tab as playing sound. Tests/sleep.test.js covers the rule.
        maybe("a tab playing sound stays awake (the runner has no sound output, so the engine never reports sound)", False, why["sound"])
    check("a tab playing video stays awake", why["video"] in ("playing", "sound", "recent sound"), why)
    check("a site set to Never sleep stays awake", why["site"] == "site never sleeps", why)
    check("a tab with unsent text stays awake", why["form"] == "unsent text", why)
    check("a tab with a file picked for upload stays awake", why["upload"] == "upload", why)
    check("a tab with a download running stays awake", why["download"] == "download", why)
    shot("sleeping-pills")
    p = c.probe()
    dim = {d["tab"]: d["dimmed"] for d in p.get("asleep", [])}
    plain = (tab(c, "/sample/plain") or {}).get("id")  # a new id now that it sleeps
    check("the sleeping tab's pill is dimmed with a moon", dim.get(plain) is True and dim.get(ids["front"]) is False, dim)
    pip = c.test("eval", tab=ids["video"], code="Promise.race([document.getElementById('v').requestPictureInPicture().then(() => 'pip', e => String(e)),"
                                               " new Promise(r => setTimeout(() => r('timed out'), 4000))])")
    if pip == "pip":
        r = c.test("sleepSweep", seconds=60, wait=0) or {}
        check("a tab in picture in picture stays awake", r.get(str(ids["video"])) in ("picture in picture", "playing"), r)
    else:
        maybe("a tab in picture in picture stays awake (picture in picture could not open on the runner)", False, pip)
    c.act("pin", tab=ids["pinned"], on=False, wait=0.5)
    c.test("closeWindow", window=win)

    # ---------- waking, keeping place, the menu actions, the real timer ----------
    u = {n: f"{site}/{n}" for n in ("tall", "a", "b")}
    win = window(c, urls=[u["tall"], f"{site}/sample/keepA", f"{site}/sample/keepB", f"{site}/sample/keepC"])
    time.sleep(5)
    # A tab that goes to sleep gets a new id from the engine, so tabs are found again by address each time.
    T = lambda part: tab(c, part) or {}
    # Loaded: every page shows its own title, not its address.
    wait_for(lambda: all(T(p).get("title") and "localhost" not in T(p)["title"] for p in ("/tall", "/sample/keepA", "/sample/keepB", "/sample/keepC")), 30, 1)
    c.act("activate", tab=T("/tall")["id"], wait=1)
    c.test("eval", tab=T("/tall")["id"], code="scrollTo(0, 1500); scrollY")
    c.test("group", tabs=[T("/sample/keepB")["id"]], color="purple")
    keep = lambda t: (t.get("title"), t.get("groupId") != -1, t.get("icon"))
    before = {p: keep(T(p)) for p in ("/tall", "/sample/keepB")}
    c.act("activate", tab=T("/sample/keepA")["id"], wait=1)
    c.act("sleep", tab=T("/tall")["id"], wait=1)
    c.act("sleep", tab=T("/sample/keepB")["id"], wait=1.5)
    check("Sleep Tab puts a tab to sleep", T("/tall").get("asleep") and T("/sample/keepB").get("asleep"), (T("/tall"), T("/sample/keepB")))
    check("a sleeping tab keeps its title, icon and group", all(keep(T(p)) == before[p] for p in before), (before, {p: keep(T(p)) for p in before}))
    c.act("activate", tab=T("/tall")["id"], wait=4)
    t = T("/tall")
    y = c.test("eval", tab=t["id"], code="new Promise(r => setTimeout(() => r(scrollY), 800))")
    check("a sleeping tab wakes when clicked and keeps its scroll position", not t["asleep"] and isinstance(y, (int, float)) and abs(y - 1500) < 120, (t, y))
    c.act("sleep", tab=t["id"], wait=2)
    check("Sleep Tab on the tab in front moves to its neighbour first", T("/tall").get("asleep") and any(x["active"] for x in tabs(c) if x["windowId"] == win), T("/tall"))
    c.act("sleepOthers", tab=T("/sample/keepC")["id"], wait=2)
    others = [x for x in tabs(c) if x["windowId"] == win and "/sample/keepC" not in x["url"] and not x["active"]]
    check("Sleep Other Tabs puts the rest of the window to sleep", others and all(x["asleep"] for x in others), others)
    c.act("activate", tab=T("/sample/keepA")["id"], wait=3)
    # The real timer: battery saver sleeps unused tabs after 2 minutes.
    c("set", key="batterySaver", value=True)
    c.act("activate", tab=T("/sample/keepC")["id"], wait=1)
    c.act("activate", tab=T("/sample/keepA")["id"], wait=1)
    slept = wait_for(lambda: (tab(c, "/sample/keepC") or {}).get("asleep"), 240, 10)
    check("with battery saver, an unused tab sleeps on its own after about 2 minutes", slept, tab(c, "/sample/keepC"))
    c("set", key="batterySaver", value=False)

    # ---------- after an unlock only the tab in front loads ----------
    marks_before = bar_marks(c)
    sites_before = (c.test("sites") or {}).get("stored")
    c.act("go", tab=T("/sample/keepA")["id"], url=f"{site}/cookie", wait=3)
    c.act("open", url=f"{site}/sample/w1b", wait=1)
    c("lock")
    t = time.time()
    r = timed_open(c)
    results["unlockSeconds"] = round(time.time() - t, 1)
    wait_for(lambda: len(tabs(c)) >= 4, 60, 2)
    time.sleep(8)
    # Windows can keep arriving for a while after a big restore; each tab is put to sleep as it arrives.
    wait_for(lambda: all(x["asleep"] or x["active"] for x in tabs(c) if (x["url"] or "").startswith("http")), 25, 2)
    restored = [x for x in tabs(c) if (x["url"] or "").startswith("http")]
    front = [x for x in restored if x["active"]]
    back = [x for x in restored if not x["active"]]
    check("after unlock the tab in front of each window loads", front and all(not x["asleep"] for x in front), front)
    check("after unlock the other tabs come back asleep", back and all(x["asleep"] for x in back), [x["url"] for x in back if not x["asleep"]])
    c.act("activate", tab=next(x for x in back if "/cookie" in x["url"])["id"], wait=4)
    cookie = c.test("eval", tab=tab(c, "/cookie")["id"], code="document.cookie")
    check("a restored sleeping tab wakes and is still signed in (cookie kept)", "id=" in str(cookie), cookie)
    check("bookmarks are unchanged by sleeping tabs", bar_marks(c) == marks_before)
    check("site settings are unchanged by sleeping tabs", (c.test("sites") or {}).get("stored") == sites_before)
    c("lock")
    c.p.terminate()
    c.p.wait(20)

    guard(site)
    (SHOTS / "results14-numbers.json").write_text(json.dumps(results, indent=1))


def guard(site):
    """Remote Watch Guard against a stand-in Screen Sharing session."""
    ip = own_ip()
    print("this Mac's address", ip)
    try:
        server = Listener()
    except OSError as e:
        server = None
        print("port 5900 is taken on this runner:", e)
    check("a stand-in Screen Sharing server listens on 5900", server is not None)
    c = Cove()
    time.sleep(3)
    g = guard_now(c)
    check("no session: the guard sees nothing", g.get("active") is False, g)
    results["guardCheckMicros"] = [guard_now(c).get("micros") for _ in range(20)]
    print("one guard check, microseconds:", results["guardCheckMicros"])
    check("one guard check takes under 20 ms", max(results["guardCheckMicros"]) < 20000, results["guardCheckMicros"])

    # Not a remote session: from this Mac itself, and one this Mac makes outward.
    local = socket.create_connection(("127.0.0.1", 5900))
    time.sleep(0.5)
    check("a connection from localhost does not count", guard_now(c).get("active") is False)
    local.close()
    try:
        out = socket.create_connection(("portquiz.net", 5900), timeout=8)
        time.sleep(0.5)
        check("a connection this Mac opens to someone else's port 5900 does not count", guard_now(c).get("active") is False)
        out.close()
    except OSError as e:
        maybe("a connection this Mac opens to someone else's port 5900 does not count (no outside host answered)", False, e)
    ard = fake_process("ARDAgent")
    idle = socket.socket()
    idle.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    idle.bind(("0.0.0.0", 3283))
    idle.listen(4)
    time.sleep(0.5)
    g = guard_now(c)
    check("an idle ARDAgent listening on 3283 does not count", g.get("active") is False, g)
    check("Remote Management shows as On while ARDAgent runs", g.get("remoteManagement") == "on", g)
    ard.kill()

    # A remote viewer connects while Cove is open: the full panic, then gone.
    r = timed_open(c)
    check("guard test: unlocked", r.get("status", {}).get("phase") == "open", r)
    wait_for(lambda: "windows" in c.state()[0], 60, 2)
    time.sleep(3)
    files_before = sorted(p.name for p in SUPPORT.iterdir())
    image_size = sum(f.stat().st_size for f in IMAGE.rglob("*") if f.is_file())
    log_before = (SUPPORT / "cove.log").read_text()
    marker = time.time()
    # Timed the way someone watching would see it: until no Cove window is on screen (scripts/onscreen.swift).
    subprocess.run(["swiftc", "-O", str(ROOT / "scripts/onscreen.swift"), "-o", "/tmp/onscreen"], check=True)
    st = c("status")["status"]
    watch = subprocess.Popen(["/tmp/onscreen", str(c.p.pid), *([str(st["pid"])] if st.get("pid") else [])], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    watch.stdout.readline()
    t0 = time.time()
    watch.stdin.write("go\n")
    watch.stdin.flush()
    viewer = socket.create_connection((ip, 5900), source_address=(ip, 0))
    out = watch.stdout.readline().split()
    hidden = int(out[1]) / 1000 if len(out) == 6 else 99
    gone = launcher_gone(c, 30)
    t_gone = time.time() - t0
    unmounted = wait_for(lambda: not mounted(), 30, 0.1)
    t_unmounted = time.time() - t0
    results["guardPanic"] = {"hiddenSeconds": round(hidden, 2), "launcherGoneSeconds": round(t_gone, 2), "unmountedSeconds": round(t_unmounted, 2)}
    print("guard panic", results["guardPanic"])
    check("a remote viewer sets off the panic: Cove quits", gone, t_gone)
    check("the volume ends up unmounted", unmounted and not mounted())
    check("the engine is gone too", wait_for(lambda: not engine_processes(), 20, 0.5), engine_processes())
    check("it reacts within about 2 seconds: every Cove window is off the screen", hidden < 2.5, results["guardPanic"])
    check("everything is shut and unmounted within 15 seconds", gone and t_unmounted < 15, results["guardPanic"])
    check("nothing is deleted: the profile and the app are all there",
          sorted(p.name for p in SUPPORT.iterdir()) == files_before and APP.exists()
          and sum(f.stat().st_size for f in IMAGE.rglob("*") if f.is_file()) >= image_size * 0.9, (files_before, sorted(p.name for p in SUPPORT.iterdir())))
    new_log = (SUPPORT / "cove.log").read_text()[len(log_before):]
    check("no log line says it happened", not any(w in new_log.lower() for w in ("guard", "panic", "remote", "watch", "lock:")), new_log)
    changed = subprocess.run(["find", str(Path.home() / "Library"), "-newermt", time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(marker)),
                              "-type", "f", "(", "-iname", "*guard*", "-o", "-iname", "*cove*", ")", "-not", "-path", f"{SUPPORT}/*"],
                             capture_output=True, text=True).stdout.split("\n")
    # The launcher's own preferences file holds the engine's window settings; it may be rewritten, but must not mention the guard.
    # Cove's two preference files (window and engine settings) are rewritten on every quit; they must not mention it.
    changed = [x for x in changed if x and "Caches/" not in x and not x.endswith(("app.cove.launcher.plist", "app.cove.engine.plist"))]
    for domain in ("app.cove.launcher", "app.cove.engine"):
        plist = subprocess.run(["defaults", "read", domain], capture_output=True, text=True).stdout.lower()
        check(f"{domain} preferences say nothing about it", not any(w in plist for w in ("guard", "remote", "watch", "panic")), plist[:300])
    check("no file outside the volume records it", not changed, changed)
    notes = subprocess.run(["log", "show", "--last", "2m", "--predicate", 'subsystem == "com.apple.usernoted" AND eventMessage CONTAINS "cove"'],
                           capture_output=True, text=True).stdout
    check("no notification is posted", "app.cove" not in notes.lower(), notes[-500:])

    # While the viewer is still connected, Cove refuses to open, quietly, and it costs no password try.
    lockout_before = (SUPPORT / "lockout.json").read_text() if (SUPPORT / "lockout.json").exists() else ""
    c = Cove()
    time.sleep(3)
    r = c("open", password=PW)
    check("unlock is refused while someone watches", r.get("error") == "Unavailable right now" and not mounted(), r)
    r = c("open", password="wrong wrong")
    check("even a wrong password only says Unavailable, and is not counted", r.get("error") == "Unavailable right now", r)
    check("refusals do not count as wrong tries", ((SUPPORT / "lockout.json").read_text() if (SUPPORT / "lockout.json").exists() else "") == lockout_before)
    c("lockScreen", message="Unavailable right now", wrong=True)
    time.sleep(1)
    shot("lock-unavailable")
    viewer.close()
    server.drop()
    time.sleep(2)
    r = timed_open(c)
    check("once the viewer leaves, unlock works again", r.get("status", {}).get("phase") == "open", r)
    wait_for(lambda: "windows" in c.state()[0], 60, 2)
    time.sleep(3)
    last = SUPPORT / ".mnt" / ".guard-last"
    check("the last time it acted is kept inside the encrypted volume", last.exists() and last.read_text().startswith(time.strftime("%Y")), last)
    c("shell", message={"type": "settingsSection", "name": "Lock and Security"})
    time.sleep(1.5)
    shot("settings-guard")
    c("shell", message={"type": "settingsSection", "name": ""})

    # The other reactions, with a stand-in screensharingd.
    c("set", key="guardReaction", value="hide")
    ssd = fake_process("screensharingd")
    time.sleep(3)
    st = c.state()[1]
    check("Hide only: Cove stays open and unlocked", st.get("phase") == "open" and mounted(), st)
    p = c.probe()
    # The menu bar icon stays (Panic removes it with everything else); every window with content must be gone.
    shown = [f for f in p.get("frames", []) if f.get("visible")] + [w for w in p.get("windows", []) if w.get("alpha", 0) > 0.05 and w.get("class") != "NSStatusBarWindow"]
    check("Hide only: every Cove window is hidden", "frames" in p and not shown, shown)
    ssd.kill()
    time.sleep(2)
    c("set", key="guardReaction", value="lock")
    ssd = fake_process("screensharingd")
    locked = wait_for(lambda: not mounted(), 15, 0.2)
    check("Lock only: a running screensharingd locks Cove and unmounts the volume", locked)
    check("Lock only: the launcher keeps running", c.p.poll() is None)
    ssd.kill()
    time.sleep(2)
    c("set", key="guard", value=False)
    ssd = fake_process("screensharingd")
    r = timed_open(c)
    check("with the guard off, a session does not block unlocking", r.get("status", {}).get("phase") == "open", r)
    time.sleep(3)
    check("with the guard off, a session does nothing", mounted() and c.state()[1].get("phase") == "open")
    ssd.kill()
    c("set", key="guard", value=True)
    c("set", key="guardReaction", value="panic")
    c("set", key="guardNames", value="fakewatcher")
    w = fake_process("fakewatcher")
    gone = launcher_gone(c, 10)
    check("an extra process name from settings counts as watching (panic)", gone and wait_for(lambda: not mounted(), 30, 0.2))
    w.kill()
    settings(guardNames="", guardReaction="panic")


if __name__ == "__main__":
    run(main, "results14")
