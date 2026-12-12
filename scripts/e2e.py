#!/usr/bin/env python3
"""Drives the real Cove.app from the built DMG on a Mac: setup, unlock, the shell, every 1.1 to 1.3 feature, lock, leak test. 1.4 is in e2e14.py."""
import base64, http.server, json, os, queue, random, re, shutil, signal, socketserver, sqlite3, string, struct, subprocess, sys, tempfile, threading, time, zlib
from pathlib import Path

sys.path.insert(0, os.path.dirname(__file__))
from leak_test import scan

ROOT = Path(__file__).resolve().parent.parent
SHOTS = ROOT / "shots"
HOME = Path.home()
SUPPORT = HOME / "Library/Application Support/Cove"
MOUNT = SUPPORT / ".mnt"
IMAGE = SUPPORT / "personal.sparsebundle"
APP = Path("/Applications/Cove.app")
PORT = 8123
rnd = lambda: "".join(random.choices(string.ascii_lowercase, k=14))
SITE, PRIVATE = "covesite" + rnd(), "covepriv" + rnd()
PW = "personal pass " + rnd()
PIE = "jpkfgepcmmchgfbjblnodjhldacghenp"
# The VPNs Cove comes with, default first; Cove 1.4 had CyberGhost.
VPNS = {"touch": "bihmplhobchoageeokmgbdihknkjbknd", "planet": "hipncndjamdcmphkgngojegjblibadbe"}
VPN, OLD_VPN = list(VPNS.values())[0], "ffbkglfijbcbgblgflchnbphjdllaogb"
ADS = ["https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js", "https://securepubads.g.doubleclick.net/tag/js/gpt.js",
       "https://static.doubleclick.net/instream/ad_status.js", "https://www.googletagservices.com/tag/js/gpt.js"]
YT = ["jNQXAC9IVRw", "aqz-KE-bpKQ"]
BROWSER_WINDOW = "BrowserNativeWidgetWindow"
# 1.2: a host with saved site settings, and hosts for history that is old enough to delete and history that is not.
SITEHOST, OLDHOST, NEWHOST = "covesitepref" + rnd(), "coveold" + rnd(), "covenew" + rnd()
OLD_DMG = ROOT / "old/Cove.dmg"
OLD = "1.4.1"
OLD_PW = "one point three " + rnd()


def make_png(w, h, pixel):
    raw = b"".join(b"\0" + bytes(v for x in range(w) for v in pixel(x, y)) for y in range(h))
    chunk = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")


# A bright, busy picture that dark mode must leave alone, as it should any photo.
_r = random.Random(7)
PHOTO = make_png(320, 200, lambda x, y: (min(255, 150 + x // 4 + _r.randrange(40)), min(255, 170 + y // 3 + _r.randrange(40)), min(255, 120 + (x + y) // 6 + _r.randrange(60))))
LOREM = "Cove keeps one profile inside an encrypted volume and locks it when you step away. " * 4
SAMPLES = {
    "article": "<article style='max-width:720px;margin:30px auto;font:18px/1.6 Georgia,serif;color:#222'><h1>Harbor news</h1>"
               + f"<p>{LOREM}</p>" * 2 + "<img id=photo src='/photo.png' width=320 height=200>" + f"<p>{LOREM}</p>" * 2 + "</article>",
    "search": "<div style='font:14px Arial;margin:20px 120px;color:#222'><input value='harbor' style='width:500px;padding:10px;border:1px solid #ddd;border-radius:20px'>"
              + "".join(f"<div style='margin:22px 0'><div style='color:#006621'>https://example{i}.com/page</div><a href='#' style='color:#1a0dab;font-size:20px'>"
                        f"Harbor result number {i}</a><div style='color:#4d5156'>{LOREM[:160]}</div></div>" for i in range(6)) + "</div>",
    "docs": "<div style='display:flex;font:15px -apple-system,sans-serif'><nav style='width:220px;background:#f6f8fa;padding:20px;min-height:900px'>"
            + "".join(f"<div style='padding:6px;color:#0969da'>Section {i}</div>" for i in range(12))
            + f"</nav><main style='padding:30px;max-width:760px;color:#1f2328'><h1>API reference</h1><p>{LOREM}</p>"
            "<pre style='background:#f6f8fa;padding:16px;border-radius:6px'>let cove = Cove()\ncove.lock()</pre>"
            f"<p>{LOREM}</p><table border=1 style='border-collapse:collapse'><tr><th>Name</th><th>Type</th></tr><tr><td>idle</td><td>Number</td></tr></table></main></div>",
    "webmail": "<div style='font:14px Arial;color:#202124'><div style='background:#f2f6fc;padding:14px 20px;font-size:20px'>Mail</div>"
               + "".join(f"<div style='display:flex;gap:20px;padding:10px 20px;border-bottom:1px solid #eee;{'font-weight:bold' if i % 3 == 0 else ''}'>"
                         f"<span style='width:160px'>Sender {i}</span><span>Subject line {i}: {LOREM[:70]}</span></div>" for i in range(14)) + "</div>",
    "realdark": "<meta name=color-scheme content='light dark'><style>body{background:#fff;color:#111}"
                "@media (prefers-color-scheme: dark){body{background:#121212;color:#ddd}}</style>"
                "<div style='font:16px Arial;margin:40px'><h1>A site with its own dark theme</h1>" + f"<p>{LOREM}</p>" * 4 + "</div>",
}
failures, passes, cookies, soft = [], [], [], []


def check(name, ok, detail=""):
    print(("PASS " if ok else "FAIL ") + name + (f"  [{str(detail)[:1500]}]" if detail and not ok else ""), flush=True)
    (passes if ok else failures).append(name)


def maybe(name, ok, detail=""):
    """Depends on outside services (YouTube, the VPN's servers) that CI machines do not always reach."""
    print(("PASS " if ok else "SOFT ") + name + (f"  [{str(detail)[:600]}]" if detail and not ok else ""), flush=True)
    (passes if ok else soft).append(name)


class Web(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass

    def do_GET(self):
        mark = PRIVATE if PRIVATE in self.headers.get("Host", "") else SITE
        cookies.append(self.headers.get("Cookie", ""))
        self.send_response(200)
        if self.path == "/photo.png":
            self.send_header("Content-Type", "image/png")
            body = PHOTO
        elif self.path == "/slow":
            # Arrives in two parts, five seconds apart: dark mode has to cover the page while it loads.
            self.send_header("Content-Type", "text/html")
            self.end_headers()
            self.wfile.write(b"<!doctype html><title>slow</title><body><p>Loading</p>" + b" " * 2048)
            self.wfile.flush()
            time.sleep(5)
            self.wfile.write(f"<p>{LOREM}</p></body>".encode())
            return
        elif self.path.startswith("/sample/"):
            name = self.path.split("/")[2].split("?")[0]
            self.send_header("Content-Type", "text/html")
            style = "margin:0" if name == "realdark" else "margin:0;background:#fff"
            body = f"<!doctype html><title>{name}</title><body style='{style}'>{SAMPLES.get(name, '')}</body>".encode()
        elif self.path.startswith("/sound"):
            # play() is called through the debugger, with the user gesture sound needs.
            self.send_header("Content-Type", "text/html")
            body = (b"<title>sound</title><body style='background:#fff'><h1>sound</h1><script>window.play=()=>{const a=new AudioContext();"
                    b"const o=a.createOscillator(),g=a.createGain();g.gain.value=0.05;o.connect(g).connect(a.destination);o.start();"
                    b"return a.resume().then(()=>a.state)}</script>")
        elif self.path.startswith("/video"):
            # A moving picture with sound, made in the page: picture in picture and "playing" need no outside site.
            self.send_header("Content-Type", "text/html")
            body = (b"<title>video</title><body style='margin:0;background:#000'><canvas id=c width=640 height=360 hidden></canvas>"
                    b"<video id=v width=640 height=360 muted playsinline></video><script>const c=document.getElementById('c'),x=c.getContext('2d');"
                    b"let n=0;setInterval(()=>{x.fillStyle=`hsl(${n++%360},70%,45%)`;x.fillRect(0,0,640,360);x.fillStyle='#fff';x.font='48px Arial';"
                    b"x.fillText('Cove '+n,40,200)},40);const v=document.getElementById('v');v.srcObject=c.captureStream(25);"
                    b"window.play=()=>{const a=new AudioContext();const o=a.createOscillator(),g=a.createGain();g.gain.value=0.05;"
                    b"o.connect(g).connect(a.destination);o.start();return Promise.all([a.resume(),v.play()]).then(()=>a.state)}</script>")
        elif self.path.startswith("/bigfile"):
            # A download that keeps going for minutes.
            self.send_header("Content-Disposition", 'attachment; filename="big.bin"')
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(64 * 1024 * 600))
            self.end_headers()
            try:
                for _ in range(600):
                    self.wfile.write(b"x" * 64 * 1024)
                    self.wfile.flush()
                    time.sleep(0.5)
            except OSError:
                pass
            return
        elif self.path.startswith("/long"):
            self.send_header("Content-Type", "text/html")
            body = ("<title>" + "A very long page title that keeps going so the tab has to cut it off somewhere sensible " * 3
                    + "</title><body style='margin:0;background:#fff'><h1>long</h1>").encode()
        elif self.path.startswith("/file"):
            self.send_header("Content-Disposition", f'attachment; filename="{mark}.txt"')
            self.send_header("Content-Type", "application/octet-stream")
            body = mark.encode()
        else:
            self.send_header("Content-Type", "text/html")
            self.send_header("Set-Cookie", f"id={mark}; Max-Age=864000; Path=/")
            extra = ""
            if self.path == "/wake":
                extra = "navigator.wakeLock.request('screen').catch(()=>{})"
            tall = "<div style='height:4000px;background:linear-gradient(#3B82F6,#0B1220)'></div>" if self.path == "/tall" else ""
            body = (f"<title>{mark} title</title><body style='margin:0;background:#fff'><h1>{mark}</h1>{tall}<script>localStorage.x='{mark}';"
                    f"document.title='{mark} title';{extra}</script>").encode()
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


class App:
    """Cove started by macOS, as from the Dock. As a child of this script it would inherit the CI runner's low
    disk priority, and so would the volume, which makes every unlock about 10 seconds slower."""
    def __init__(self):
        d = Path(tempfile.mkdtemp(prefix="drive", dir="/tmp"))
        os.mkfifo(d / "in")
        os.mkfifo(d / "out")
        subprocess.Popen(["open", "-n", "--stdin", str(d / "in"), "--stdout", str(d / "out"), str(APP), "--args", "--drive"])
        # Read and write, so that neither side waits for the other to open its end.
        self.stdin = os.fdopen(os.open(d / "in", os.O_RDWR), "w")
        self.stdout = os.fdopen(os.open(d / "out", os.O_RDWR), "r")
        self.pid = 0
        def find():
            o = subprocess.run(["pgrep", "-f", "/Applications/Cove.app/Contents/MacOS/Cove --drive"], capture_output=True, text=True).stdout.split()
            self.pid = int(o[0]) if o else 0
            return self.pid
        if not wait_for(find, 20):
            raise RuntimeError("Cove did not start")

    def poll(self):
        try:
            os.kill(self.pid, 0)
        except ProcessLookupError:
            return 0

    def signal(self, s):
        try:
            os.kill(self.pid, s)
        except ProcessLookupError:
            pass

    def kill(self): self.signal(signal.SIGKILL)
    def terminate(self): self.signal(signal.SIGTERM)

    def wait(self, seconds):
        if not wait_for(lambda: self.poll() is not None, seconds):
            raise RuntimeError("Cove did not quit")


class Cove:
    def __init__(self):
        self.p = App()
        self.q = queue.Queue()
        threading.Thread(target=lambda: [self.q.put(l) for l in self.p.stdout], daemon=True).start()

    def __call__(self, cmd, timeout=60, **kw):
        self.n = getattr(self, "n", 0) + 1
        self.p.stdin.write(json.dumps({"cmd": cmd, "id": self.n, **kw}) + "\n")
        self.p.stdin.flush()
        # A busy runner can hold an answer past the timeout: wait once more, and skip answers that belong to earlier commands.
        for attempt in range(2):
            end = time.time() + timeout
            try:
                while True:
                    r = json.loads(self.q.get(timeout=max(0.1, end - time.time())))
                    # Builds before 1.4 echo no id.
                    if r.get("id", self.n) == self.n:
                        if attempt:
                            print(f"late answer to {cmd}")
                        return r
            except queue.Empty:
                print(subprocess.run(["sample", str(self.p.pid), "1"], capture_output=True, text=True).stdout[:5000])
        raise RuntimeError(f"no answer to {cmd}")

    def state(self):
        r = self("state")
        return r.get("state", {}), r.get("status", {})

    def act(self, what, wait=1.5, **args):
        """A browser action, as the shell asks the companion for it."""
        self("send", message={"type": "act", "do": what, **args})
        time.sleep(wait)

    def test(self, what, seconds=15, **args):
        for _ in range(2):
            r = self("ask", reply="test", seconds=seconds, timeout=seconds + 10, message={"type": "act", "do": "test", "what": what, **args})
            a = r.get("answer")
            # The launcher answers {"error": "no answer"} when the companion's reply never came; ask once more.
            if a != {"error": "no answer"}:
                break
        return a.get("answer") if isinstance(a, dict) else None

    def command(self, id, wait=1.0):
        """What a shortcut, a toolbar button or the command bar runs inside the shell."""
        self("shell", message={"type": "command", "id": id})
        time.sleep(wait)

    def probe(self):
        for _ in range(3):
            a = self("probe", seconds=8).get("answer")
            if isinstance(a, dict) and "windows" in a:
                return a
        # The shell lives in the engine's main process: show what its main thread is doing.
        pid = self.state()[1].get("pid")
        if pid:
            out = subprocess.run(["sample", str(pid), "2"], capture_output=True, text=True).stdout
            i = out.find("Call graph:")
            print("shell did not answer; engine main thread:", out[i:i + 6000])
        return {}


def shot(name):
    subprocess.run(["screencapture", "-x", str(SHOTS / f"{name}.png")])


def engine_processes():
    return subprocess.run(["pgrep", "-f", "Cove/Engine/"], capture_output=True, text=True).stdout.split()


def mounted():
    """Mounted, or only attached: an attached image is still decrypted."""
    out = subprocess.run(["hdiutil", "info"], capture_output=True, text=True).stdout
    return "/Cove/.mnt" in subprocess.run(["mount"], capture_output=True, text=True).stdout or "Application Support/Cove/" in out


def wait_for(f, seconds, step=0.5):
    end = time.time() + seconds
    while time.time() < end:
        if f():
            return True
        time.sleep(step)
    return False


def settings_file():
    f = SUPPORT / "settings.json"
    return json.loads(f.read_text()) if f.exists() else {}


def settings(**kw):
    SUPPORT.mkdir(parents=True, exist_ok=True)
    (SUPPORT / "settings.json").write_text(json.dumps({**settings_file(), **kw}))


def urls(state):
    return [t["url"] or "" for w in state.get("windows", []) for t in w["tabs"]]


def tab_titles(c):
    return [t["title"] or "" for w in c.state()[0].get("windows", []) for t in w["tabs"]]


def timed_open(c, password=None):
    t = time.time()
    r = c("open", timeout=150, password=password or PW)
    print("open took", round(time.time() - t, 1), "s")
    return r


def refuses_wrong(c, name):
    r = c("open", password="wrong wrong")
    check(f"wrong password refused {name}", r.get("error") == "wrong password" and not mounted(), r)


def install_from_dmg(dmg=ROOT / "dist/Cove.dmg", checks=True):
    subprocess.run(["hdiutil", "attach", str(dmg), "-noautoopen"], check=True, stdout=subprocess.DEVNULL)
    if checks:
        check("DMG has app, Applications link and README",
              all(os.path.lexists(f"/Volumes/Cove/{n}") for n in ("Cove.app", "Applications", "README.txt")))
        subprocess.run(["open", "/Volumes/Cove"])
        time.sleep(3)
        shot("dmg")
    shutil.rmtree(APP, ignore_errors=True)
    subprocess.run(["ditto", "/Volumes/Cove/Cove.app", str(APP)], check=True)
    subprocess.run(["osascript", "-e", 'tell application "Finder" to close windows'])
    subprocess.run(["hdiutil", "detach", "/Volumes/Cove", "-force"], stdout=subprocess.DEVNULL)


def leaks(text, since):
    hits, n = scan(text, [str(HOME), "/private/var/folders"], since, [str(ROOT), str(HOME / "actions-runner")])
    print(f"  searched {n} changed files")
    return hits


def front(p):
    """The visible browser windows, from the shell's own report."""
    return [f for f in p.get("frames", []) if f.get("visible")]


def browser_windows(p, shown=False):
    return [w for w in p.get("windows", []) if BROWSER_WINDOW in w["class"] and (not shown or w["alpha"] > 0.05)]


def bar_marks(c):
    marks = c.test("marks")
    if not marks:
        print("no bookmarks answer, asking again; status:", c("status").get("status"))
        marks = c.test("marks")
    marks = marks or {"children": []}
    return next((n for n in marks["children"] if n["id"] == "1"), {"children": []})


def ext_state(c):
    return c.test("ext") or {}


def all_tabs(c):
    """The companion's tab list; asks again when one answer goes missing."""
    for _ in range(4):
        r = c.test("tabs")
        if r is not None:
            return r
        time.sleep(1)
    return []


def tab_of(c, part):
    return next((t for t in all_tabs(c) if part in (t.get("url") or "")), None)


def tab_image(c, tab):
    """What the tab shows, as a picture: (width, height, pixel(x, y) -> (r, g, b)). macOS sips makes a small BMP to read."""
    for _ in range(5):
        # Chrome allows two captures a second; a refused one comes back empty.
        data = c.test("shotTab", tab=tab) or ""
        if data.startswith("data:image"):
            break
        print("tab capture refused", str(data)[:200])
        time.sleep(1)
    else:
        return None
    src, out = SHOTS / "_tab.jpg", SHOTS / "_tab.bmp"
    src.write_bytes(base64.b64decode(data.split(",", 1)[1]))
    subprocess.run(["sips", "-s", "format", "bmp", "-Z", "600", str(src), "--out", str(out)], capture_output=True)
    b = out.read_bytes()
    off = struct.unpack_from("<I", b, 10)[0]
    w, h = struct.unpack_from("<ii", b, 18)
    bpp = struct.unpack_from("<H", b, 28)[0] // 8
    stride = (w * bpp + 3) & ~3

    def px(x, y):
        row = (abs(h) - 1 - y) if h > 0 else y
        i = off + row * stride + x * bpp
        return b[i + 2], b[i + 1], b[i]
    return w, abs(h), px


def luma(rgb):
    return (0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2]) / 255


def light_stats(img, box=(0, 0, 1, 1)):
    """Median and 99th percentile brightness in a part of the picture given as fractions (left, top, right, bottom)."""
    if not img:
        return (float("nan"), float("nan"))
    w, h, px = img
    vals = sorted(luma(px(x, y)) for y in range(int(box[1] * h), max(int(box[3] * h), int(box[1] * h) + 1), 2)
                  for x in range(int(box[0] * w), max(int(box[2] * w), int(box[0] * w) + 1), 2))
    return round(vals[len(vals) // 2], 3), round(vals[int(len(vals) * 0.99)], 3)


def processes_usage():
    out = subprocess.run("ps -Ao %cpu=,rss=,command= | grep -E 'Cove.app|Cove/Engine' | grep -v grep", shell=True, capture_output=True, text=True).stdout
    rows = [l.split() for l in out.splitlines() if l.strip()]
    return sum(float(r[0]) for r in rows), sum(int(r[1]) for r in rows) / 1024


def png_size(f):
    out = subprocess.run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", str(f)], capture_output=True, text=True).stdout.split()
    return int(out[-3]), int(out[-1])


def old_build_profile():
    """A profile made by the released Cove before this one, which the new build has to open at the end."""
    if not OLD_DMG.exists():
        print(f"no {OLD} DMG; the upgrade test cannot run")
        check(f"the released {OLD} DMG is there for the upgrade test", False)
        return False
    install_from_dmg(OLD_DMG, checks=False)
    settings(idleSeconds=3600)
    c = Cove()
    time.sleep(3)
    r = c("setup", timeout=420, password=OLD_PW)
    print(f"{OLD} setup", r)
    r = timed_open(c, OLD_PW)
    ok = r.get("ok") is True and wait_for(lambda: "windows" in c.state()[0], 60, 2)
    c.act("bookmark", title=f"From {OLD}", url="https://example.com/from-old", parent="1", wait=2)
    c("set", key="accent", value="green")
    # 1.4 had lunch mode: a changed lunch shortcut and page, which 1.5 has to drop.
    c("set", key="shortcuts.lunch", value="ctrl+opt+cmd+j")
    c("set", key="lunchURL", value="https://example.com/lunch")
    c("set", key="shortcuts.lock", value="ctrl+opt+cmd+o")
    ok = ok and any(b.get("title") == f"From {OLD}" for b in bar_marks(c)["children"])
    c("lock")
    c.p.terminate()
    c.p.wait(20)
    shutil.move(str(IMAGE), str(SUPPORT / "v11.sparsebundle"))
    shutil.move(str(SUPPORT / "settings.json"), str(SUPPORT / "v11-settings.json"))
    check(f"a profile is made with the released {OLD} build", ok, r)
    return ok


def main():
    SHOTS.mkdir(exist_ok=True)
    start = time.time() - 1
    threading.Thread(target=socketserver.ThreadingTCPServer(("127.0.0.1", PORT), Web).serve_forever, daemon=True).start()
    v11 = old_build_profile()
    install_from_dmg()
    # A CI machine has no keyboard activity, so idle locking would fire at once.
    settings(idleSeconds=3600)
    site = f"http://{SITE}.localhost:{PORT}"

    # ---------- setup: one profile, one password ----------
    c = Cove()
    time.sleep(3)
    shot("setup")
    t = time.time()
    r = c("setup", timeout=420, password=PW)
    print("setup", r, round(time.time() - t), "s")
    check("setup creates the one encrypted profile and installs the engine", r.get("ok") is True, r)
    head = (IMAGE / "token").read_bytes()[:28]
    check("profile image is AES-256", head[:8] == b"encrcdsa" and struct.unpack(">I", head[24:28])[0] == 256, head)
    check("no school profile is created", not (SUPPORT / "school.sparsebundle").exists())

    check("wrong password is refused", c("open", password="nope nope").get("error") == "wrong password")
    r = timed_open(c)
    check("unlock opens the browser", r.get("status", {}).get("phase") == "open" and mounted(), r)
    time.sleep(6)
    shot("newtab")
    s, st = c.state()
    check("companion is connected", "windows" in s, s)
    tabs = [(t["url"], t["title"]) for w in s.get("windows", []) for t in w["tabs"]]
    check("first window is one Cove new tab", tabs == [("chrome://newtab/", "New tab")], tabs)
    check("companion allowed in private windows", s.get("incognitoAllowed") is True)

    # ---------- the shell ----------
    p = c.probe()
    print("probe", json.dumps(p)[:2500])
    f = (front(p) or [{}])[0]
    check("no profile menu anywhere", "Profiles" not in p.get("menus", ["Profiles"]), p.get("menus"))
    check("Cove's own toolbar is drawn over the window", len(f.get("toolbar", [])) == 4 and f["toolbar"][3] >= 36, p)
    w = browser_windows(p, True)
    page = f.get("page", [])
    check("page sits inset under the toolbar with margins", len(page) == 4 and bool(w) and page[0] - w[0]["frame"][0] >= 6, (page, w))
    check("ad blocker and VPN switches in the toolbar", "adblock" in f and "vpn" in f, f)

    # ---------- ad blocker and VPN ----------
    ext = lambda: {e["id"]: e for e in c.state()[0].get("extensions", [])}
    wait_for(lambda: {PIE, VPN} <= set(ext()), 90, 2)
    e = ext()
    print("extensions", e)
    check("Pie Adblock installed and on", e.get(PIE, {}).get("enabled") is True, e.get(PIE))
    check("Pie is not installed by policy, so it can be switched off", e.get(PIE, {}).get("install") != "admin", e.get(PIE))
    check("VPN installed", VPN in e, list(e))
    check("the backup VPN is installed too", all(v in e for v in VPNS.values()), list(e))
    check("Cove 1.4's VPN (CyberGhost) is not installed", OLD_VPN not in e, list(e))
    check("VPN is off until it is turned on", settings_file().get("vpn") is False and ext_state(c).get("vpn") is False, (settings_file().get("vpn"), ext_state(c)))
    check("both VPNs are off while the switch is off", not any(e.get(v, {}).get("enabled") for v in VPNS.values()), {v: e.get(v, {}).get("enabled") for v in VPNS.values()})
    check("no Pie Shopping", not any("shopping" in x["name"].lower() for x in e.values()), [x["name"] for x in e.values()])

    # Ad scripts load from a public page, the way real sites load them. The debugger watches the network and
    # gives one letter per script: b blocked, r replaced by Pie's harmless stand-in, l the real ad script loaded.
    c.act("open", url="https://example.com/", wait=4)
    pub = lambda: next((t for w in c.state()[0]["windows"] for t in w["tabs"] if "example.com" in (t["url"] or "")), None)
    probe_ads = ("Promise.all(" + json.dumps(ADS) + ".map(u=>new Promise(r=>{const s=document.createElement('script');"
                 "s.src=u+(u.includes('?')?'&':'?')+'cove='+Math.random();s.onload=()=>r('l');s.onerror=()=>r('b');"
                 "document.head.append(s)}))).then(x=>x.join(''))")
    def ads(tab=None):
        out = ads_once(tab)
        # A probe that saw none of the ad requests at all says nothing about blocking; it is run again.
        return ads_once(tab) if out == "????" else out
    def ads_once(tab=None):
        seen = c.test("adprobe", tab=tab or (pub() or {}).get("id"), code=probe_ads) or []
        if not isinstance(seen, list):
            print("ad probe answer", str(seen)[:500])
            seen = []
        out = ""
        for u in ADS:
            mine = [r for r in seen if (r.get("url") or "").startswith(u)]
            final = (mine[-1].get("final") or "") if mine else ""
            out += "?" if not mine else "l" if final.startswith(u) else "r" if final else "b"
        return out
    first = ads()
    check("ad blocker on: every ad script is blocked or replaced", len(first) == 4 and set(first) <= set("br"), first)
    if not set(first) <= set("br"):
        print("pie rules:", json.dumps(c.test("pie"))[:3000])
    c.test("eval", tab=(pub() or {}).get("id"), code="window.coveMark=1")
    c.command("adblock", wait=4)
    x = ext_state(c)
    check("ad blocker switch turns Pie off", x.get("adblock") is False and ext().get(PIE, {}).get("enabled") is False, x)
    check("ad blocker off is saved", settings_file().get("adblock") is False, settings_file())
    check("switch shows off in the toolbar", (front(c.probe()) or [{}])[0].get("adblock") is False)
    time.sleep(2)
    reloaded = c.test("eval", tab=(pub() or {}).get("id"), code="typeof window.coveMark") == "undefined"
    off = ads()
    check("ad blocker off reloads the tab and the ads load", reloaded and off == "llll", (reloaded, off))
    shot("adblock-off")
    c.command("adblock", wait=4)
    check("ad blocker switch turns Pie back on", ext_state(c).get("adblock") is True)
    again = ads()
    check("ad scripts are blocked again", len(again) == 4 and set(again) <= set("br"), again)

    def trace():
        """Where pages leave from: Cloudflare's trace, fetched by a page the way sites see it, plus the proxy state."""
        c.act("open", url="https://www.cloudflare.com/cdn-cgi/trace?r=" + rnd(), wait=5)
        t, tab = "", tab_of(c, "cdn-cgi/trace")
        if tab:
            t = c.test("eval", tab=tab["id"], code="document.body.innerText") or ""
            c.act("close", tab=tab["id"], wait=1)
        ip = next((l[3:] for l in str(t).splitlines() if l.startswith("ip=")), "")
        loc = next((l[4:] for l in str(t).splitlines() if l.startswith("loc=")), "")
        return {"ip": ip, "loc": loc, **({"proxy": (c.test("trace", seconds=20) or {}).get("proxy")})}
    direct = trace()
    print("trace without VPN", direct)
    if not ext_state(c).get("vpn"):
        c.command("vpn", wait=1)
    wait_for(lambda: ext_state(c).get("proxy") is True, 25, 2)
    x = ext_state(c)
    check("VPN switch on: extension on", x.get("vpn") is True, x)
    maybe("VPN on: its proxy is in control", x.get("proxy") is True, x)
    via = trace()
    print("trace with VPN", via)
    maybe("VPN on: pages leave from another address", bool(via.get("ip")) and via.get("ip") != direct.get("ip"), (direct, via))
    on = {e["id"]: e for e in c.state()[0].get("extensions", [])}
    check("VPN on: only the chosen provider is on", on.get(VPN, {}).get("enabled") is True and
          not any(on.get(v, {}).get("enabled") for v in VPNS.values() if v != VPN), {v: on.get(v, {}).get("enabled") for v in VPNS.values()})
    # Settings, Extensions, VPN provider: the switch moves to the other one at once.
    backup = list(VPNS)[1]
    c("set", key="vpnProvider", value=backup)
    wait_for(lambda: {e["id"]: e["enabled"] for e in c.state()[0].get("extensions", [])}.get(VPNS[backup]) is True, 30, 1)
    wait_for(lambda: ext_state(c).get("proxy") is True, 60, 2)
    on = {e["id"]: e["enabled"] for e in c.state()[0].get("extensions", [])}
    check("VPN provider choice: the backup takes over and the first one goes off", on.get(VPNS[backup]) is True and on.get(VPN) is False, on)
    maybe("VPN provider choice: the backup connects", ext_state(c).get("proxy") is True, ext_state(c))
    backup_via = trace()
    print("trace with the backup VPN", backup_via)
    maybe("VPN provider choice: pages leave from the backup's address", bool(backup_via.get("ip")) and backup_via.get("ip") != direct.get("ip"), backup_via)
    shot("vpn-backup")
    c("set", key="vpnProvider", value=list(VPNS)[0])
    wait_for(lambda: {e["id"]: e["enabled"] for e in c.state()[0].get("extensions", [])}.get(VPN) is True, 30, 1)
    wait_for(lambda: ext_state(c).get("proxy") is True, 60, 2)
    shot("vpn-on")
    c.command("vpn", wait=1)
    wait_for(lambda: ext_state(c).get("vpn") is False, 15, 1)
    x = ext_state(c)
    check("VPN switch off: extension off", x.get("vpn") is False, x)
    check("VPN off: proxy is released", x.get("proxy") is False, x)
    back = trace()
    check("VPN off: pages leave from the Mac's own address again", bool(back.get("ip")) and back.get("ip") == direct.get("ip"), (back, direct))
    check("VPN off is saved", settings_file().get("vpn") is False, settings_file())
    c.command("vpn", wait=1)
    wait_for(lambda: ext_state(c).get("proxy") is True, 25, 2)
    x = ext_state(c)
    check("VPN switch on again: extension on", x.get("vpn") is True, x)
    maybe("VPN on again: proxy taken back", x.get("proxy") is True, x)

    c.act("open", url=site + "/file?early", wait=3)
    early = MOUNT / f"Downloads/{SITE}.txt"
    check("download lands inside the volume", wait_for(early.exists, 10), c.test("downloads"))
    if early.exists():
        early.unlink()

    # ---------- bookmarks ----------
    c.act("open", url=site + "/", wait=3)
    c.command("bookmark", wait=1)
    p = c.probe()
    bar = bar_marks(c)
    check("Cmd+D saves the page straight to the bookmarks bar", any(SITE in (b.get("url") or "") for b in bar["children"]), bar)
    check("a toast with Undo shows", p.get("toasts", 0) >= 1, p)
    shot("bookmark-toast")
    c.act("newFolder", parent="1", title="Reading")
    c.act("bookmark", title="Second", url=site + "/second", parent="1")
    bar = bar_marks(c)
    folder = next((b for b in bar["children"] if b.get("title") == "Reading" and "children" in b), None)
    mine = next((b for b in bar["children"] if SITE in (b.get("url") or "")), None)
    check("new folder on the bar", folder is not None and mine is not None, bar)
    if folder and mine:
        c.act("moveMark", id=mine["id"], parent=folder["id"], index=0)
        c.act("renameMark", id=folder["id"], title="Read later")
        bar = bar_marks(c)
        folder = next((b for b in bar["children"] if b.get("id") == folder["id"]), {})
        check("bookmark dragged into the folder", any(SITE in (b.get("url") or "") for b in folder.get("children", [])), folder)
        check("folder renamed", folder.get("title") == "Read later", folder)
        second = next(b for b in bar["children"] if b.get("title") == "Second")
        c.act("moveMark", id=second["id"], parent="1", index=0)
        bar = bar_marks(c)
        check("bookmarks reorder on the bar", bar["children"][0]["title"] == "Second", bar)
        c.act("removeMark", id=folder["id"])
        bar = bar_marks(c)
        check("folder delete", not any(b.get("title") == "Read later" for b in bar["children"]), bar)
        r = c("ask", reply="actError", seconds=3, timeout=10, message={"type": "act", "do": "restoreMark", "tree": folder, "parent": "1", "index": 1})
        print("restore", r.get("answer"))
        time.sleep(1)
        back = next((b for b in bar_marks(c)["children"] if b.get("title") == "Read later"), {})
        check("undo brings the folder and what was in it back", any(SITE in (b.get("url") or "") for b in back.get("children", [])), back)
    time.sleep(1)
    f = (front(c.probe()) or [{}])[0]
    check("bookmarks bar hides on a web page", f.get("bar") is False, f)
    c.act("newTab", wait=2)
    f = (front(c.probe()) or [{}])[0]
    check("new tab page shows the bookmarks bar", f.get("bar") is True and len(f.get("bookmarks", [])) >= 2, f)
    shot("newtab-bookmarks")
    print("toolbar", f)
    check("toolbar spans the whole window", bool(f.get("toolbar")) and f["toolbar"][2] > 1000 and f.get("tabs", 0) >= 2, f)
    c.command("bookmarksBar", wait=1.5)
    f = (front(c.probe()) or [{}])[0]
    check("Cmd+Shift+B shows the bar", f.get("bar") is True and len(f.get("bookmarks", [])) >= 2, f)
    check("Cmd+Shift+B is saved", settings_file().get("bookmarksBar") is True)
    shot("bookmarks-bar")
    c.command("bookmarksBar", wait=1)

    # ---------- command bar and settings ----------
    c.command("commandBar", wait=0.6)
    p = c.probe()
    check("Cmd+K opens the command bar", p.get("commandBar") is True, p)
    shot("command-bar")
    c.command("commandBar", wait=0.5)
    check("command bar closes", c.probe().get("commandBar") is False)
    c.command("settings", wait=1)
    check("Cmd+, opens settings", wait_for(lambda: c.probe().get("settings") is True, 5))
    shot("settings")
    r = c("set", key="accent", value="violet")
    check("accent change applies and is saved", r.get("ok") is True and settings_file().get("accent") == "violet", r)
    time.sleep(1)
    shot("settings-violet")
    check("a bad setting is refused with a message", "error" in c("set", key="accent", value="plaid"))
    check("a shortcut clash is refused", "Already used" in c("set", key="shortcuts.vpn", value="opt+cmd+a").get("error", ""))
    r = c("set", key="shortcuts.screenshot", value="ctrl+shift+cmd+s")
    check("shortcut change is saved", r.get("ok") is True and settings_file().get("shortcuts", {}).get("screenshot") == "ctrl+shift+cmd+s", r)
    c("set", key="shortcuts", value="reset")
    check("shortcuts reset", settings_file().get("shortcuts", {}).get("screenshot") == "shift+cmd+s", settings_file().get("shortcuts"))
    c.command("settings", wait=0.5)
    c("set", key="verticalTabs", value=True)
    time.sleep(1.5)
    f = (front(c.probe()) or [{}])[0]
    check("vertical tabs option shows the sidebar", f.get("sidebar") is True, f)
    shot("vertical-tabs")
    c("set", key="verticalTabs", value=False)
    c("set", key="accent", value="blue")

    # ---------- 1.2: tab sound ----------
    def new_window(*paths):
        """A normal window with one tab per path, so every tab has its pill."""
        before = {w["id"] for w in c.state()[0]["windows"]}
        c.act("newWindow", wait=2)
        win = next(w for w in c.state()[0]["windows"] if w["id"] not in before)
        tabs = [win["tabs"][0]["id"]]
        c.act("go", tab=tabs[0], url=paths[0], wait=1)
        for u in paths[1:]:
            c.act("newTab", window=win["id"], wait=1)
            t = next(t for w in c.state()[0]["windows"] if w["id"] == win["id"] for t in w["tabs"] if t["id"] not in tabs)
            c.act("go", tab=t["id"], url=u, wait=1)
            tabs.append(t["id"])
        time.sleep(1.5)
        return win["id"], tabs
    def close_window(tabs):
        for t in tabs:
            c.act("close", tab=t, wait=0.3)
        time.sleep(1)
    muted = lambda: {t["id"]: t["muted"] for t in all_tabs(c)}
    wid, (A, B, C) = new_window(site + "/sound?a", site + "/quiet", site + "/sound?c")
    for t in (A, C):
        print("play", wait_for(lambda: c.test("eval", tab=t, code="window.play ? window.play() : 'not yet'") == "running", 10, 1))
    loud = wait_for(lambda: all(x["audible"] for x in all_tabs(c) if x["id"] in (A, C)), 10, 1)
    maybe("tabs playing sound are reported audible", loud, c.test("tabs"))
    pill = lambda: {x["tab"]: x["muted"] for f in c.probe().get("frames", []) if f.get("id") == wid for x in f.get("sound", [])}
    if loud:
        maybe("an audible tab shows a speaker on its pill", {A, C} <= set(pill()), pill())
    moving = [x for f in c.probe().get("frames", []) for x in f.get("sound", []) if x.get("animated")]
    check("the sound icon never animates", not moving, moving)
    check("a silent tab shows no sound button", B not in pill(), pill())
    c.act("activate", tab=A, wait=0.5)
    c.command("muteTab", wait=1.5)
    check("Option+Command+M mutes the current tab", muted().get(A) is True and muted().get(C) is False, muted())
    check("a muted tab keeps a crossed speaker on its pill", pill().get(A) is True, pill())
    shot("mute-tabs")
    c.act("muteOthers", tab=B, wait=1.5)
    m = muted()
    check("Mute Other Tabs mutes every tab but that one", m.get(B) is False and m.get(A) is True and m.get(C) is True, m)
    c.command("muteAll", wait=1.5)
    check("Mute all tabs mutes every tab", all(muted().values()), muted())
    c.command("muteAll", wait=1.5)
    check("Mute all tabs again unmutes them all", not any(muted().values()), muted())
    c.act("activate", tab=A, wait=0.5)
    c.command("muteTab", wait=1.5)
    first = muted().get(A)
    c.command("muteTab", wait=1.5)
    check("Option+Command+M again unmutes", first is True and muted().get(A) is False, (first, A, muted()))
    check("Option+Command+M is the default and can be changed in settings", settings_file().get("shortcuts", {}).get("muteTab") == "opt+cmd+m",
          settings_file().get("shortcuts"))
    close_window([A, B, C])

    # ---------- 1.2: dark websites ----------
    pref = f"http://{SITEHOST}.localhost:{PORT}"
    H = f"{SITEHOST}.localhost"
    wid, (T,) = new_window(site + "/sample/article")
    for name in ("article", "search", "docs", "webmail"):
        c.act("go", tab=T, url=site + f"/sample/{name}", wait=2.5)
        st = light_stats(tab_image(c, T))
        check(f"dark websites: the {name} page turns dark and its text stays readable", st[0] < 0.3 and st[1] > 0.4, st)
        shot(f"dark-{name}")
    c.act("go", tab=T, url=site + "/sample/article", wait=2.5)
    rect = c.test("eval", tab=T, code="(()=>{const e=document.getElementById('photo');e.scrollIntoView({block:'center'});const r=e.getBoundingClientRect();"
                                      "return [r.left/innerWidth,r.top/innerHeight,r.right/innerWidth,r.bottom/innerHeight]})()")
    time.sleep(1)
    if isinstance(rect, list):
        inset = [rect[0] + 0.01, rect[1] + 0.01, rect[2] - 0.01, rect[3] - 0.01]
        st = light_stats(tab_image(c, T), inset)
        check("dark websites: photos are not inverted", st[0] > 0.6, (st, rect))
        shot("dark-photo")
    else:
        check("dark websites: photos are not inverted", False, rect)
    c.act("go", tab=T, url=site + "/sample/realdark", wait=2.5)
    img = tab_image(c, T)
    corner = img[2](int(img[0] * 0.97), int(img[1] * 0.95)) if img else None
    check("dark websites: a site with its own dark theme shows that theme, untouched", corner is not None and all(abs(v - 0x12) <= 8 for v in corner), corner)
    shot("dark-own-theme")
    c("send", message={"type": "act", "do": "go", "tab": T, "url": site + "/slow"})
    time.sleep(2)
    st = light_stats(tab_image(c, T))
    check("dark websites: no white flash while a page is still loading", st[0] < 0.3, st)
    time.sleep(4)
    # Per site
    c.act("go", tab=T, url=pref + "/sample/article", wait=2.5)
    check("dark websites: the site starts dark", light_stats(tab_image(c, T))[0] < 0.3)
    c.act("site", host=H, key="dark", value=False, wait=2)
    st = light_stats(tab_image(c, T))
    check("dark mode can be turned off for one site", st[0] > 0.75, st)
    shot("dark-off-for-one-site")
    c.act("go", tab=T, url=site + "/sample/article", wait=2.5)
    check("other sites stay dark", light_stats(tab_image(c, T))[0] < 0.3)
    c.act("go", tab=T, url=pref + "/sample/realdark", wait=2.5)
    img = tab_image(c, T)
    corner = img[2](int(img[0] * 0.97), int(img[1] * 0.95)) if img else None
    check("with dark mode off for a site, its own theme turns light too", corner is not None and min(corner) > 240, corner)
    r = c("set", key="darkPages", value=False)
    c.act("go", tab=T, url=site + "/sample/docs", wait=2.5)
    st = light_stats(tab_image(c, T))
    check("the dark websites switch turns pages light at once, and is saved", r.get("ok") is True and st[0] > 0.75 and settings_file().get("darkPages") is False, (r, st))
    shot("dark-switch-off")
    c("set", key="darkPages", value=True)
    c.act("reload", tab=T, wait=2.5)
    check("the dark websites switch turns them dark again", light_stats(tab_image(c, T))[0] < 0.3)
    close_window([T])

    # ---------- 1.2: per-site settings ----------
    wid, (S1,) = new_window(pref + "/sound?s")
    c.act("site", host=H, key="mute", value=True, wait=1.5)
    check("site setting: always mute mutes the site's open tab", muted().get(S1) is True, muted())
    c.act("newTab", window=wid, wait=1)
    S2 = next(t["id"] for t in all_tabs(c) if t["windowId"] == wid and t["id"] != S1)
    c.act("go", tab=S2, url=pref + "/quiet", wait=2)
    check("site setting: a new tab on that site starts muted", muted().get(S2) is True, muted())
    c.act("siteZoom", tab=S1, step=1, wait=1.5)
    z = c.test("zoom", tab=S1)
    st = (c.test("sites") or {}).get("stored", {}).get(H, {})
    check("site setting: zoom changes and is saved for the site", abs((z or 0) - 1.1) < 0.01 and st.get("zoom") == 1.1, (z, st))
    check("site setting: the site's other tab zooms too", abs((c.test("zoom", tab=S2) or 0) - 1.1) < 0.01)
    c.act("activate", tab=S1, wait=0.5)
    c.command("siteSettings", wait=1)
    p = c.probe()
    check("the site icon opens the site settings popover", p.get("sitePopover") == H, p.get("sitePopover"))
    shot("site-settings")
    c.command("siteSettings", wait=0.5)
    check("the popover closes", c.probe().get("sitePopover") == "")
    for section in ("Sites", "Privacy", "Appearance"):
        c("shell", message={"type": "settingsSection", "name": section})
        time.sleep(1.2)
        shot(f"settings-{section.lower()}")
    check("settings has a Sites section listing saved sites", c.probe().get("settings") is True)
    c("shell", message={"type": "settingsSection", "name": ""})
    stored = (c.test("sites") or {}).get("stored", {})
    check("per-site settings are saved inside the profile", stored.get(H, {}).get("mute") is True and stored.get(H, {}).get("dark") is False, stored)
    check("per-site settings are never in settings.json", SITEHOST not in (SUPPORT / "settings.json").read_text())
    close_window([S1, S2])

    # Per-site ad blocker: Pie's own pause for one site, made from the site's own tab as the site popover does.
    paused = lambda: "example.com" in ((c.test("pieSettings", seconds=30) or {}).get("pausedDomains") or {})
    c.act("open", url="https://example.com/", wait=4)
    com = next((t["id"] for t in all_tabs(c) if "example.com" in (t.get("url") or "") and t["active"]), None)
    c.act("site", host="example.com", key="adblock", value=False, wait=8)
    ps = c.test("pieSettings", seconds=30) or {}
    print("pie settings", json.dumps(ps)[:800], "last error:", (c.test("sites") or {}).get("lastPieError"))
    check("per-site ad blocker off: Pie itself lists the site as paused", "example.com" in (ps.get("pausedDomains") or {}), ps)
    off = ads(com)
    check("per-site ad blocker off: ads load on that site", off == "llll", off)
    shot("adblock-off-for-one-site")
    c.act("open", url="https://example.org/", wait=4)
    org = tab_of(c, "example.org")
    other = ads((org or {}).get("id"))
    check("the ad blocker still blocks on other sites", len(other) == 4 and set(other) <= set("br"), other)
    # Changed from elsewhere (Settings), it waits until the site is in front.
    c.act("site", host="example.com", key="adblock", value=True, wait=4)
    check("a change made while another site is in front waits", paused())
    c.act("activate", tab=com, wait=8)
    check("Pie no longer lists the site as paused once it is in front", not paused())
    back = ads(com)
    check("per-site ad blocker on again blocks that site again", len(back) == 4 and set(back) <= set("br"), back)
    for t in [t for t in all_tabs(c) if "example.org" in (t.get("url") or "")]:
        c.act("close", tab=t["id"], wait=0.5)

    # History for the auto delete test: two pages that will be made 40 days old while Cove is locked, and one recent page.
    old_urls = [f"http://{OLDHOST}.localhost:{PORT}/old{i}" for i in (1, 2)]
    new_url = f"http://{NEWHOST}.localhost:{PORT}/new"
    c.test("addHistory", urls=old_urls + [new_url])
    hu = c.test("historyUrls") or []
    check("history test pages are in history", all(any(u in x for x in hu) for u in old_urls + [new_url]), hu[:20])

    # ---------- screenshots ----------
    c.act("open", url=site + "/tall", wait=3)
    shots_dir = MOUNT / "Screenshots"
    files = lambda: sorted(shots_dir.glob("*.png"), key=os.path.getmtime) if shots_dir.exists() else []
    c.command("shotVisible", wait=0.5)
    check("visible area screenshot saved inside the volume", wait_for(lambda: len(files()) == 1, 8), files())
    check("thumbnail slides in", c.probe().get("thumbnail") is True)
    shot("screenshot-thumbnail")
    clip = subprocess.run(["osascript", "-e", "clipboard info"], capture_output=True, text=True).stdout
    check("screenshot is copied to the clipboard", "PNGf" in clip or "TIFF" in clip, clip)
    time.sleep(1.1)  # file names carry the second
    c.command("shotFull", wait=0.5)
    check("full page screenshot saved", wait_for(lambda: len(files()) == 2, 15), files())
    if len(files()) >= 2:
        vis, full = png_size(files()[0]), png_size(files()[-1])
        check("full page is taller than the visible area", full[1] > vis[1] * 1.5, (vis, full))
        time.sleep(1.1)
        c.command("shotRegion", wait=0.8)
        check("region mode shows the selection overlay", c.probe().get("region") is True)
        shot("screenshot-region")
        c("shell", message={"type": "selectRegion", "rect": [20, 20, 200, 120]})
        check("region screenshot saved", wait_for(lambda: len(files()) == 3, 8), files())
        reg = png_size(files()[-1])
        check("region is cut to the selected area", reg[0] < vis[0] and reg[1] < vis[1] and abs(reg[0] / reg[1] - 200 / 120) < 0.15, (reg, vis))

    # ---------- lunch mode is gone (1.5) ----------
    c.act("newWindow", incognito=True, wait=3)
    p = c.probe()
    s, st = c.state()
    check("lunch mode is gone: only Lock and Panic are global hotkeys", sorted(st.get("globalKeys", [])) == ["ctrl+opt+cmd+l", "ctrl+opt+cmd+x"], st.get("globalKeys"))
    check("lunch mode is gone: Control+Option+Command+K is not registered", "ctrl+opt+cmd+k" not in st.get("globalKeys", []), st.get("globalKeys"))
    check("lunch mode is gone: no lunch setting or shortcut", "lunchURL" not in settings_file() and "lunch" not in settings_file().get("shortcuts", {}), settings_file())
    check("lunch mode is gone: the launcher has no lunch state", "lunch" not in st, st)
    check("lunch mode is gone: the shell has no lunch state", not any(k.startswith("lunch") for k in p), list(p))
    r = c("set", key="shortcuts.lunch", value="ctrl+opt+cmd+k")
    check("lunch mode is gone: its shortcut cannot be set", "error" in r, r)
    if subprocess.run(["osascript", "-e", 'tell application "System Events" to key code 40 using {control down, option down, command down}'],
                      capture_output=True, timeout=10).returncode == 0:
        time.sleep(2)
        p2 = c.probe()
        check("pressing the old lunch hotkey changes nothing", len(browser_windows(p2, True)) == len(browser_windows(p, True)) and c.state()[1].get("phase") == "open",
              (browser_windows(p2, True), c.state()[1].get("phase")))

    # ---------- split, battery, media ----------
    for w in [w for w in s["windows"] if w["incognito"]]:
        c.act("close", tab=w["tabs"][0]["id"], wait=1)
    c.command("split", wait=4)
    normal = [w for w in c.state()[0]["windows"] if not w["incognito"]]
    check("split makes two halves", len(normal) == 2 and abs(normal[0]["width"] - normal[1]["width"]) < 40, normal)
    shot("split")
    c.command("split", wait=3)
    check("split merges back", len(c.state()[0]["windows"]) == 1)

    check("battery saver is off by default", c.state()[0].get("batteryPref") == 0)
    c("battery"); time.sleep(2)
    check("battery saver turns on", c.state()[0].get("batteryPref") == 3)
    c("battery"); time.sleep(2)
    check("battery saver turns off", c.state()[0].get("batteryPref") == 0)

    check("no media at rest", c.state()[1].get("media") is False)
    c.act("open", url=site + "/wake", wait=4)
    check("power assertion is seen while a page keeps the screen on", c.state()[1].get("media") is True)

    # ---------- idle CPU and memory ----------
    time.sleep(5)
    samples = []
    for _ in range(5):
        samples.append(processes_usage())
        time.sleep(2)
    cpu = sum(s[0] for s in samples) / len(samples)
    rss = max(s[1] for s in samples)
    print(f"idle: {cpu:.1f}% CPU, {rss:.0f} MB")
    check("idle CPU under 25% with several tabs open", cpu < 25, cpu)
    # A plain sum of every engine process's resident memory, which counts shared pages more than once.
    top = subprocess.run("ps -Ao rss=,command= | grep -E 'Cove.app|Cove/Engine' | grep -v grep | sort -rn | head -8 | cut -c1-160",
                         shell=True, capture_output=True, text=True).stdout
    print("largest Cove processes (KB):", top)
    check("memory (summed RSS) under 3 GB with several tabs open", rss < 3000, rss)

    # ---------- YouTube: transcript, tools, picture in picture ----------
    c.act("open", url=f"https://www.youtube.com/watch?v={YT[0]}", wait=12)
    store = c.test("storage") or {}
    maybe("transcript is fetched in the background as the video loads", any(k.startswith("tr:") for k in store), list(store)[:20])
    tab = next((t for w in c.state()[0]["windows"] for t in w["tabs"] if "youtube.com/watch" in (t["url"] or "")), None)
    if tab:
        maybe("loop button added to the player", c.test("eval", tab=tab["id"], code="!!document.querySelector('.cove-loop')") is True)
        maybe("Cove Transcript button next to the video", c.test("eval", tab=tab["id"], code="!!document.querySelector('cove-transcript')") is True)
        c.command("transcript", wait=2)
        shot("transcript")
        c.command("pip", wait=3)
        maybe("Option+Command+P pops the video out", c.test("eval", tab=tab["id"], code="!!document.pictureInPictureElement") is True)
        shot("pip")
        c.command("pip", wait=1)
    c.act("open", url=f"https://www.youtube.com/shorts/{YT[1]}", wait=6)
    check("Cove still answers after YouTube pages", "windows" in c.state()[0])

    # ---------- private window, download, lock with a busy volume ----------
    c.act("newWindow", incognito=True, wait=2)
    pw = next((w for w in c.state()[0]["windows"] if w["incognito"]), None)
    if pw:
        c.act("go", tab=pw["tabs"][0]["id"], url=f"http://{PRIVATE}.localhost:{PORT}/", wait=4)
    s = c.state()[0]
    check("private window opens", any(w["incognito"] for w in s["windows"]), s["windows"])
    check("no profile menu with a private window open", "Profiles" not in c.probe().get("menus", ["Profiles"]))
    shot("private")
    for w in [w for w in c.state()[0]["windows"] if w["incognito"]]:
        c.act("close", tab=w["tabs"][0]["id"], wait=1)
    c.act("open", url=site + "/file", wait=3)
    check("download after a private window lands inside the volume", wait_for(lambda: (MOUNT / f"Downloads/{SITE}.txt").exists(), 10),
          (os.listdir(MOUNT / "Downloads") if (MOUNT / "Downloads").exists() else "", c.test("downloads")))

    priv = scan(PRIVATE, [str(MOUNT)])[0]
    holder = open(MOUNT / "Downloads" / f"{SITE}.txt") if (MOUNT / "Downloads" / f"{SITE}.txt").exists() else None
    t = time.time()
    r = c("lock")
    took = time.time() - t
    print("lock took", round(took, 1), "s", r)
    check("lock unmounts even with a file held open inside", r["status"].get("phase") == "locked" and not mounted(), r)
    if holder:
        holder.close()
    check("lock ends every engine process", wait_for(lambda: not engine_processes(), 5), engine_processes())
    check("lock takes under 10 s", took < 10, took)
    time.sleep(1)
    shot("lock")
    check("private page left nothing inside the volume", not priv, priv)

    # Backdate history while Cove is locked: Cove's own mount, then the History file itself.
    r = c("mount", password=PW)
    try:
        con = sqlite3.connect(MOUNT / "Data/Default/History")
        old = int((time.time() - 40 * 86400 + 11644473600) * 1e6)
        n = con.execute("UPDATE visits SET visit_time=? WHERE url IN (SELECT id FROM urls WHERE url LIKE ?)", (old, f"%{OLDHOST}%")).rowcount
        con.execute("UPDATE urls SET last_visit_time=? WHERE url LIKE ?", (old, f"%{OLDHOST}%"))
        d = con.execute("UPDATE downloads SET start_time=?, end_time=? WHERE id IN (SELECT id FROM downloads_url_chains WHERE url LIKE '%early%')", (old, old)).rowcount
        con.commit()
        con.close()
    except Exception as e:
        n = d = 0
        print("backdate failed", e)
    check("history and a download record backdated 40 days in the locked profile", n >= 2 and d >= 1, (r, n, d))
    check("Cove's own close shuts the volume again", c("close").get("closed") is True and not mounted())

    t = time.time()
    r = timed_open(c)
    took = time.time() - t
    check("unlock takes under 12 s", r.get("ok") is True and took < 12, (r, took))
    time.sleep(6)
    wait_for(lambda: not any(OLDHOST in u for u in c.test("historyUrls") or [OLDHOST]), 20, 2)
    hu = c.test("historyUrls") or []
    check("auto delete at unlock removes history older than 30 days", bool(hu) and not any(OLDHOST in u for u in hu), hu[:20])
    check("auto delete keeps newer history", any(NEWHOST in u for u in hu), hu[:20])
    check("auto delete asks Cove to compact the history files at the next lock", (MOUNT / ".compact").exists())
    dl = c.test("downloads") or []
    check("auto delete removes old downloads list entries and keeps newer ones",
          not any("early" in (x.get("url") or "") for x in dl) and any("/file" in (x.get("url") or "") for x in dl), dl)
    st = c.test("sites") or {}
    saved = (st.get("stored") or {}).get(H, {})
    check("per-site settings survive lock and unlock", saved.get("mute") is True and saved.get("zoom") == 1.1 and saved.get("dark") is False, st)
    c.act("open", url=pref + "/quiet", wait=3)
    t2 = tab_of(c, SITEHOST)
    check("after unlock a saved site opens muted and zoomed again", t2 is not None and t2["muted"] and abs((c.test("zoom", tab=t2["id"]) or 0) - 1.1) < 0.01, t2)
    if t2:
        c.act("close", tab=t2["id"], wait=1)
    s = c.state()[0]
    check("tabs come back after unlock", any(SITE in u for u in urls(s)), urls(s))
    check("private page does not come back", not any(PRIVATE in u for u in urls(s)), urls(s))
    check("ad blocker and VPN states survive a restart", ext_state(c).get("adblock") is True and settings_file().get("vpn") is True)
    cookies.clear()
    c.act("open", url=site + "/again", wait=3)
    check("still logged in (cookie kept)", any(SITE in k for k in cookies), cookies)
    shot("restored")

    # ---------- killing the browser mid session ----------
    os.kill(int(c.state()[1].get("pid")), signal.SIGKILL)
    check("browser killed mid session: volume closes", wait_for(lambda: not mounted() and not engine_processes(), 25))
    # The browser ending counts as Quit: Cove locks and quits too.
    check("browser killed: Cove locks and quits", wait_for(lambda: c.p.poll() is not None, 15))

    time.sleep(3)
    for name, text in (("the site", SITE), ("the private page", PRIVATE), ("the YouTube video or its transcript", YT[0])):
        h = leaks(text, start)
        check(f"LEAK TEST: no trace of {name} outside the volume", not h, h)
    h = leaks(PW, start)
    check("password is nowhere on disk", not h, h)
    for name, text in (("a site with saved settings", SITEHOST), ("deleted history", OLDHOST), ("kept history", NEWHOST)):
        h = leaks(text, start)
        check(f"LEAK TEST: no trace of {name} outside the volume", not h, h)

    # ---------- the profile's files after the lock that followed the history sweep ----------
    c = Cove()
    time.sleep(3)
    r = c("mount", password=PW)
    data = MOUNT / "Data/Default"
    files = {n: (data / n).read_bytes() for n in ("History", "Favicons", "Shortcuts", "Top Sites", "Network Action Predictor") if (data / n).exists()}
    check("auto delete: old pages are gone from the database files themselves (compacted at lock)",
          "History" in files and not any(OLDHOST.encode() in b for b in files.values()), [n for n, b in files.items() if OLDHOST.encode() in b])
    anywhere = scan(OLDHOST, [str(MOUNT)])[0]
    check("auto delete: no file in the profile still names the old pages", not anywhere, anywhere)
    check("auto delete: newer pages remain in the History file", NEWHOST.encode() in files.get("History", b""))
    jar = next((f for f in (data / "Network/Cookies", data / "Cookies") if f.exists()), None)
    check("auto delete: the site's sign-in cookie is still in the Cookies file", jar is not None and SITE.encode() in jar.read_bytes(), jar)
    if (data / "History").exists() and OLDHOST.encode() in files.get("History", b""):
        con = sqlite3.connect(data / "History")
        for (t,) in con.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall():
            cols = [r[1] for r in con.execute(f"PRAGMA table_info('{t}')")]
            for col in cols:
                n = con.execute(f"SELECT count(*) FROM '{t}' WHERE CAST(\"{col}\" AS TEXT) LIKE ?", (f"%{OLDHOST}%",)).fetchone()[0]
                if n:
                    print("old host still in History table", t, col, n)
        print("free pages", con.execute("PRAGMA freelist_count").fetchone())
        con.close()
    check("the compaction request is used up", not (MOUNT / ".compact").exists())
    check("per-site settings live inside the volume", bool(scan(SITEHOST, [str(MOUNT)])[0]))
    c("close")
    c.p.terminate()
    c.p.wait(20)

    # ---------- the launcher dying, idle lock, password change ----------
    c = Cove()
    time.sleep(3)
    timed_open(c)
    c.p.kill()
    c.p.wait(10)
    check("volume closes by itself if the launcher dies", wait_for(lambda: not mounted() and not engine_processes(), 25))

    c = Cove()
    time.sleep(3)
    refuses_wrong(c, "after the launcher died")
    r = timed_open(c)
    check("profile opens after the launcher died", r.get("ok") is True, r)
    wait_for(lambda: c.state()[0] is not None, 30, 2)
    c.act("open", url=site + "/wake", wait=1)
    print("wake lock seen:", wait_for(lambda: c("status")["status"].get("media") is True, 30), (c.state()[0] or {}).get("windows"))
    # Set live, which also shows an idle change applies without a restart.
    check("idle time change applies at once", "error" not in c("set", key="idleSeconds", value=15))
    time.sleep(20)
    check("no idle lock while a video holds the screen", c("status")["status"].get("phase") == "open")
    c.act("open", url="about:blank", wait=1)
    check("idle lock works", wait_for(lambda: not mounted(), 30))
    time.sleep(2)

    new = "changed pass " + rnd()
    r = c("change", password=PW, new=new)
    check("password change", r.get("ok") is True, r)
    check("old password stops working", c("open", password=PW).get("error") == "wrong password")
    c.p.terminate()
    c.p.wait(20)
    settings(idleSeconds=3600)

    # ---------- 50 lock and unlock cycles of the volume ----------
    # Cove's own open and close code, the same calls an unlock and a lock make.
    c = Cove()
    t = time.time()
    r = c("cycle", password=new, times=50, timeout=900)
    print(f"50 cycles in {time.time() - t:.0f} s", r)
    check("50 mount and unmount cycles, none stuck", r.get("stuck") == 0 and r.get("mounted") is False and not mounted(), r)
    c.p.terminate()
    c.p.wait(20)

    c = Cove()
    time.sleep(3)
    t = time.time()
    r = timed_open(c, new)
    check("new password works", r.get("ok") is True, r)
    ok = wait_for(lambda: bool(front(c.probe())), 20, 0.5)
    print(f"startup to a usable window: {time.time() - t:.1f} s")
    check("startup to a usable window under 20 s", ok and time.time() - t < 20)
    for i in range(3):
        r = c("lock")
        r2 = timed_open(c, new)
        check(f"full lock and unlock cycle {i + 1}", r["status"].get("phase") == "locked" and r2.get("ok") is True, (r, r2))
    subprocess.run(["pkill", "-TERM", "-f", "Cove.app/Contents/MacOS/Google Chrome for Testing --user"])
    check("quitting the browser quits Cove and unmounts", wait_for(lambda: c.p.poll() is not None and not mounted(), 25))

    # ---------- upgrade from 1.0: an existing Personal volume and an old School one ----------
    old_pw = "old personal " + rnd()
    shutil.move(str(IMAGE), str(SUPPORT / "keep.sparsebundle"))
    for name, password in (("personal", old_pw), ("school", "old school " + rnd())):
        subprocess.run(["hdiutil", "create", "-size", "1g", "-type", "SPARSEBUNDLE", "-fs", "APFS", "-volname", "Cove", "-encryption", "AES-256",
                        "-stdinpass", "-quiet", str(SUPPORT / f"{name}.sparsebundle")], input=password.encode(), check=True)
    subprocess.run(["hdiutil", "attach", str(IMAGE), "-stdinpass", "-nobrowse", "-mountpoint", str(MOUNT)], input=old_pw.encode(), check=True, capture_output=True)
    (MOUNT / "from-1.0.txt").write_text("kept")
    subprocess.run(["hdiutil", "detach", str(MOUNT)], check=True, capture_output=True)
    (SUPPORT / "settings.json").write_text(json.dumps({"lastProfile": "school", "idleSeconds": 3600, "batterySaver": False,
                                                       "lunchURL": "https://example.com/lunch", "shortcuts": {"lunch": "ctrl+opt+cmd+k"}}))
    c = Cove()
    time.sleep(3)
    shot("upgrade-lock")
    r = timed_open(c, old_pw)
    check("upgrade: the existing Personal volume opens as the one profile", r.get("ok") is True, r)
    check("upgrade: its files are untouched", (MOUNT / "from-1.0.txt").exists())
    check("upgrade: the old School volume is left on disk", (SUPPORT / "school.sparsebundle").exists())
    time.sleep(4)
    c.command("settings", wait=1.5)
    shot("settings-remove-school")
    c.command("settings", wait=0.3)
    r = c("removeSchool")
    check("Remove old School profile deletes it", r.get("ok") is True and not (SUPPORT / "school.sparsebundle").exists(), r)
    c("lock")
    c.p.terminate()
    c.p.wait(20)
    shutil.rmtree(IMAGE)
    shutil.move(str(SUPPORT / "keep.sparsebundle"), str(IMAGE))

    # ---------- upgrade from the released build before this one: its profile and settings ----------
    if v11:
        shutil.move(str(IMAGE), str(SUPPORT / "keep.sparsebundle"))
        shutil.move(str(SUPPORT / "v11.sparsebundle"), str(IMAGE))
        kept_settings = (SUPPORT / "settings.json").read_text()
        shutil.copy(SUPPORT / "v11-settings.json", SUPPORT / "settings.json")
        c = Cove()
        time.sleep(3)
        r = timed_open(c, OLD_PW)
        check(f"upgrade from {OLD}: its profile opens with its password", r.get("ok") is True, r)
        if not wait_for(lambda: "windows" in (c.state()[0] or {}), 60, 2):
            # Why the companion is missing: its entry in the engine's own records (state and reasons only).
            for name in ("Preferences", "Secure Preferences"):
                try:
                    ext = json.loads((MOUNT / "Data/Default" / name).read_text()).get("extensions", {}).get("settings", {})
                    print(name, {i[:6]: {k: e.get(k) for k in ("state", "disable_reasons", "location", "manifest_version")}
                                 for i, e in ext.items()})
                except Exception as e:
                    print(name, "unreadable", e)
            print(subprocess.run(["ps", "-axo", "pid,etime,command"], capture_output=True, text=True).stdout.count("Cove.app"), "Cove processes")
        check(f"upgrade from {OLD}: its bookmarks are there", any(b.get("title") == f"From {OLD}" for b in bar_marks(c)["children"]), bar_marks(c))
        c("set", key="idleSeconds", value=3600)
        sf = settings_file()
        check(f"upgrade from {OLD}: its settings survive (accent, a changed shortcut)",
              sf.get("accent") == "green" and sf.get("shortcuts", {}).get("lock") == "ctrl+opt+cmd+o", sf)
        check(f"upgrade from {OLD}: lunch mode's settings are dropped", "lunch" not in sf.get("shortcuts", {}) and "lunchURL" not in sf, sf)
        wait_for(lambda: OLD_VPN not in {e["id"] for e in c.state()[0].get("extensions", [])}, 90, 3)
        ids = {e["id"]: e for e in c.state()[0].get("extensions", [])}
        check(f"upgrade from {OLD}: CyberGhost is removed, or at least off", OLD_VPN not in ids or ids[OLD_VPN].get("enabled") is False, ids.get(OLD_VPN))
        check(f"upgrade from {OLD}: the new VPNs arrive", wait_for(lambda: set(VPNS.values()) <= {e["id"] for e in c.state()[0].get("extensions", [])}, 120, 3),
              [e["name"] for e in c.state()[0].get("extensions", [])])
        c("set", key="shortcuts.lock", value="ctrl+opt+cmd+l")
        check(f"upgrade from {OLD}: the new settings start at their defaults",
              sf.get("darkPages") is True and sf.get("shortcuts", {}).get("panic") == "ctrl+opt+cmd+x" and sf.get("shortcuts", {}).get("muteTab") == "opt+cmd+m", sf)
        check(f"upgrade from {OLD}: Cove's toolbar and companion work", bool(front(c.probe())) and "windows" in c.state()[0])
        shot(f"upgrade-from-{OLD}")
        c("lock")
        c.p.terminate()
        c.p.wait(20)
        shutil.rmtree(IMAGE)
        shutil.move(str(SUPPORT / "keep.sparsebundle"), str(IMAGE))
        (SUPPORT / "settings.json").write_text(kept_settings)

    # ---------- lockout ----------
    c = Cove()
    time.sleep(3)
    for i in range(10):
        refuses_wrong(c, f"{i + 1} of 10")
    r = c("open", password=new)
    check("ten wrong tries lock the right password out too", "Too many tries" in r.get("error", ""), r)
    shot("lockout")
    text = c("diagnostics")["text"]
    print(text)
    check("diagnostics hold no addresses", SITE not in text and "http" not in text)
    c.p.terminate()


def finish(name="results"):
    if (SUPPORT / "cove.log").exists():
        print((SUPPORT / "cove.log").read_text()[-20000:])
    print(f"\n{len(passes)} passed, {len(failures)} failed, {len(soft)} soft (outside services)")
    print("failed:", failures)
    print("soft:", soft)
    SHOTS.mkdir(exist_ok=True)
    (SHOTS / f"{name}.json").write_text(json.dumps({"passed": passes, "failed": failures, "soft": soft}, indent=1))
    sys.exit(bool(failures))


def run(body, name="results"):
    try:
        body()
    except Exception as e:
        import traceback
        traceback.print_exc()
        failures.append(f"crashed: {e}")
        shot("crash")
    finish(name)


if __name__ == "__main__":
    run(main)
