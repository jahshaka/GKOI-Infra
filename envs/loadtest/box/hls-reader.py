#!/usr/bin/env python3
"""envs/loadtest — N LL-HLS readers of ONE path (stdlib only; run by load-box.sh, one process per stream).

Each reader is a thread with its own keep-alive connection, reading the way the media origin / a CDN edge pulls from a
pool: the multivariant playlist once, then every media playlist it names (video + audio renditions) every --poll
seconds, the init section once, and every NEW full segment (parts are not fetched; no blocking _HLS_msn reloads). It
sends `Authorization: Bearer <read secret>` like the origin, so MediaMTX serves it session-less (pool.yml hlsCDNSecret).

Every --interval seconds one line is appended to --out (cumulative over all threads since this process started,
except max_fetch_ms: the slowest segment download since the previous line):
    epoch readers bytes segments errors stalls slow max_fetch_ms
  errors   HTTP != 200 or a socket error AFTER the reader's first good playlist (the cold start is not an error)
  stalls   a media playlist that showed no new segment for --stall seconds (counted once per episode)
  slow     a segment whose download took longer than its own duration
"""
import argparse
import http.client
import threading
import time
import urllib.parse

lock = threading.Lock()
tot = {"bytes": 0, "segments": 0, "errors": 0, "stalls": 0, "slow": 0, "max_fetch_ms": 0}


def add(**kw):
    with lock:
        for k, v in kw.items():
            if k == "max_fetch_ms":
                tot[k] = max(tot[k], v)
            else:
                tot[k] += v


class Conn:
    def __init__(self, host, port, bearer):
        self.host, self.port, self.c = host, port, None
        self.h = {"Authorization": "Bearer " + bearer, "Accept-Encoding": "identity", "Connection": "keep-alive"}

    def get(self, path):
        for attempt in (0, 1):
            try:
                if self.c is None:
                    self.c = http.client.HTTPConnection(self.host, self.port, timeout=10)
                self.c.request("GET", path, headers=self.h)
                r = self.c.getresponse()
                data = r.read()
                return r.status, data
            except (http.client.HTTPException, OSError):
                if self.c is not None:
                    self.c.close()
                self.c = None
                if attempt == 1:
                    raise
        raise OSError("unreachable")


def uris(text):
    """Media playlist URIs in a multivariant playlist: the line after each EXT-X-STREAM-INF + every EXT-X-MEDIA URI."""
    out, take = [], False
    for line in text.splitlines():
        line = line.strip()
        if line.startswith("#EXT-X-STREAM-INF"):
            take = True
        elif line.startswith("#EXT-X-MEDIA:") and 'URI="' in line:
            out.append(line.split('URI="', 1)[1].split('"', 1)[0])
        elif take and line and not line.startswith("#"):
            out.append(line)
            take = False
    return list(dict.fromkeys(out))


def parse_media(text):
    """→ (init uri or None, media sequence of the first segment, [(duration s, uri)])"""
    init, seq, segs, dur = None, 0, [], None
    for line in text.splitlines():
        line = line.strip()
        if line.startswith("#EXT-X-MAP:") and 'URI="' in line:
            init = line.split('URI="', 1)[1].split('"', 1)[0]
        elif line.startswith("#EXT-X-MEDIA-SEQUENCE:"):
            seq = int(line.split(":", 1)[1])
        elif line.startswith("#EXTINF:"):
            dur = float(line.split(":", 1)[1].split(",", 1)[0])
        elif line and not line.startswith("#") and dur is not None:
            segs.append((dur, line))
            dur = None
    return init, seq, segs


def reader(u, bearer, poll, stall_s, stop):
    base = u.path.rsplit("/", 1)[0] + "/"
    conn = Conn(u.hostname, u.port or 80, bearer)
    ok_once = False
    media = None
    last = {}  # playlist → (highest sequence fetched, time a new one was last seen, stalled?)
    while not stop.is_set():
        try:
            if media is None:
                st, data = conn.get(u.path)
                if st != 200:
                    if ok_once:
                        add(errors=1)
                    time.sleep(1)
                    continue
                media = uris(data.decode("utf-8", "replace"))
                ok_once = True
                if not media:
                    media = [u.path.rsplit("/", 1)[1]]
            for m in media:
                st, data = conn.get(base + m)
                if st != 200:
                    add(errors=1)
                    continue
                init, seq0, segs = parse_media(data.decode("utf-8", "replace"))
                now = time.time()
                hi, seen_at, stalled = last.get(m, (None, now, False))
                if hi is None:
                    if init:
                        st, d = conn.get(base + init)
                        if st == 200:
                            add(bytes=len(d))
                        else:
                            add(errors=1)
                    hi = seq0 + len(segs) - 2  # start at the newest segment, like a player joining live
                fresh = [(seq0 + i, d, s) for i, (d, s) in enumerate(segs) if seq0 + i > hi]
                for n, d, s in fresh:
                    t = time.time()
                    st, body = conn.get(base + s)
                    ms = int((time.time() - t) * 1000)
                    if st == 200:
                        add(bytes=len(body), segments=1, max_fetch_ms=ms, slow=1 if ms > d * 1000 else 0)
                    else:
                        add(errors=1)
                    hi = n
                if fresh:
                    seen_at, stalled = now, False
                elif not stalled and now - seen_at > stall_s:
                    add(stalls=1)
                    stalled = True
                last[m] = (hi, seen_at, stalled)
        except (http.client.HTTPException, OSError, ValueError):
            if ok_once:
                add(errors=1)
            media = None if not ok_once else media
            time.sleep(1)
            continue
        stop.wait(poll)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", required=True)
    ap.add_argument("--readers", type=int, required=True)
    ap.add_argument("--bearer-file", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--poll", type=float, default=1.0)
    ap.add_argument("--stall", type=float, default=6.0)
    ap.add_argument("--interval", type=float, default=5.0)
    a = ap.parse_args()
    with open(a.bearer_file) as f:
        bearer = f.read().strip()
    u = urllib.parse.urlparse(a.url)
    stop = threading.Event()
    for i in range(a.readers):
        threading.Thread(target=reader, args=(u, bearer, a.poll, a.stall, stop), daemon=True).start()
        time.sleep(0.05)  # no thundering herd at start
    try:
        while True:
            time.sleep(a.interval)
            with lock:
                row = (int(time.time()), a.readers, tot["bytes"], tot["segments"], tot["errors"], tot["stalls"], tot["slow"], tot["max_fetch_ms"])
                tot["max_fetch_ms"] = 0  # per line, the others cumulative
            with open(a.out, "a") as f:
                f.write(" ".join(str(x) for x in row) + "\n")
    except KeyboardInterrupt:
        stop.set()


if __name__ == "__main__":
    main()
