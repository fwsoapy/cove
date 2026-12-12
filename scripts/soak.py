#!/usr/bin/env python3
"""One hour open with Remote Watch Guard on and nothing happening: Cove's launcher must stay near zero CPU,
and the guard must never act."""
import os, json, subprocess, sys, threading, time, socketserver

sys.path.insert(0, os.path.dirname(__file__))
from e2e import ROOT, check, Cove, Web, settings, install_from_dmg, timed_open, mounted, wait_for, processes_usage, run, SHOTS, PORT, SITE, PW

MINUTES = int(os.environ.get("SOAK_MINUTES", "60"))


def cpu_seconds(pid):
    """CPU time used so far by one process, in seconds."""
    out = subprocess.run(["ps", "-o", "time=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
    if not out:
        return None
    parts = [float(x) for x in out.replace("-", ":").split(":")]
    total = 0.0
    for x in parts:
        total = total * 60 + x
    return total


def main():
    SHOTS.mkdir(exist_ok=True)
    threading.Thread(target=socketserver.ThreadingTCPServer(("127.0.0.1", PORT), Web).serve_forever, daemon=True).start()
    # Cove's idle lock is at most an hour, so the soak taps Shift now and then, as someone at the desk would.
    subprocess.run(["swiftc", "-O", str(ROOT / "scripts/presskey.swift"), "-o", "/tmp/presskey"], check=True)
    install_from_dmg(checks=False)
    settings(idleSeconds=3600)
    c = Cove()
    time.sleep(3)
    check("soak: setup", c("setup", timeout=420, password=PW).get("ok") is True)
    r = timed_open(c)
    check("soak: unlocked with the guard on", r.get("status", {}).get("phase") == "open", r)
    wait_for(lambda: "windows" in c.state()[0], 60, 2)
    for n in range(3):
        c.act("open", url=f"http://{SITE}.localhost:{PORT}/sample/soak{n}", wait=1)
    time.sleep(30)
    start_cpu, start = cpu_seconds(c.p.pid), time.time()
    samples = []
    for m in range(MINUTES):
        time.sleep(60)
        if m % 10 == 9:
            subprocess.run(["/tmp/presskey", "56"], capture_output=True)
        samples.append(round(processes_usage()[0], 1))
        print(f"minute {m + 1}: all Cove processes {samples[-1]}% CPU, launcher {cpu_seconds(c.p.pid)} s so far", flush=True)
    used = cpu_seconds(c.p.pid) - start_cpu
    percent = 100 * used / (time.time() - start)
    st = c.state()[1]
    numbers = {"minutes": MINUTES, "launcherCpuSeconds": round(used, 2), "launcherCpuPercent": round(percent, 3),
               "allProcessesMedianPercent": sorted(samples)[len(samples) // 2]}
    print("soak", numbers)
    (SHOTS / "soak-numbers.json").write_text(json.dumps(numbers, indent=1))
    check(f"{MINUTES} minutes with the guard on: the launcher stays near zero CPU (under 0.5%)", percent < 0.5, numbers)
    check("with no session the guard never acted: Cove is still open", st.get("phase") == "open" and mounted(), st)
    c("lock")
    c.p.terminate()


if __name__ == "__main__":
    run(main, "results-soak")
