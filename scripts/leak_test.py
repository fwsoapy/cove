#!/usr/bin/env python3
"""Looks for text in every file under the home folder, ~/Library and /private/var/folders.

Usage: leak_test.py TEXT [--since FILE] [--skip DIR]...
Run it after browsing to a page whose address and title contain TEXT, with Cove locked.
Prints each hit and exits 1 when there is one. --since limits the search to files changed after FILE.
"""
import argparse, os, stat, sys


def patterns(text):
    out = {text.lower().encode(), text.encode()}
    return [p for t in (text, text.lower()) for p in (t.encode(), t.encode("utf-16-le"))] + list(out)


def file_hits(path, pats):
    keep = max(map(len, pats))
    tail = b""
    with open(path, "rb") as f:
        while chunk := f.read(8 << 20):
            block = tail + chunk
            if any(p in block for p in pats):
                return True
            tail = block[-keep:]
    return False


def scan(text, roots, since=0.0, skip=()):
    pats = patterns(text)
    skip = [os.path.realpath(s) for s in skip]
    hits, count, seen = [], 0, set()
    for root in roots:
        for d, dirs, files in os.walk(root):
            real = os.path.realpath(d)
            if any(real == s or real.startswith(s + "/") for s in skip):
                dirs[:] = []
                continue
            for name in dirs + files:
                if text.lower() in name.lower():
                    hits.append("name: " + os.path.join(d, name))
            for name in files:
                path = os.path.join(d, name)
                try:
                    st = os.lstat(path)
                    if not stat.S_ISREG(st.st_mode) or (st.st_dev, st.st_ino) in seen:
                        continue
                    seen.add((st.st_dev, st.st_ino))
                    if max(st.st_mtime, st.st_ctime) < since:
                        continue
                    count += 1
                    if file_hits(path, pats):
                        hits.append("content: " + path)
                except OSError:
                    pass
    return hits, count


if __name__ == "__main__":
    a = argparse.ArgumentParser()
    a.add_argument("text")
    a.add_argument("--since")
    a.add_argument("--skip", action="append", default=[])
    a = a.parse_args()
    found, n = scan(a.text, [os.path.expanduser("~"), "/private/var/folders"], os.stat(a.since).st_mtime if a.since else 0.0, a.skip)
    print(f"searched {n} files, {len(found)} hits")
    print("\n".join(found))
    sys.exit(bool(found))
