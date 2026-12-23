#!/usr/bin/env python3
"""Testovací Jellyfin s živou TV: http://127.0.0.1:8099, uživatel demo, bez hesla.

Vše kromě /LiveTv předává veřejnému demu Jellyfinu. Přidává kanály s programem a tři druhy vysílání:
  1 = nekonečný MPEG-TS přes server, 2 = cizí HLS, 3 = zdroj, který nejde otevřít a musí se překódovat.
"""
import datetime as dt, http.server, json, re, sys, time, urllib.error, urllib.parse, urllib.request

DEMO = "https://demo.jellyfin.org/stable"
HLS = "https://test-streams.mux.dev/x36xhzz/x36xhzz.m3u8"
SHOWS = ["Zprávy", "Počasí", "Večerníček", "Detektivka od moře", "Hokej: Pardubice – Sparta", "Dokument o řekách", "Noční film"]
timers, log, segment = {}, [], None
iso = lambda t: dt.datetime.fromtimestamp(t, dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.0000000Z")


def programs(ch, a, b):
    n, out = int(ch[2:]), []
    t = (a // 86400) * 86400 - 3600 + n * 600
    i = 0
    while t < b:
        length = [1800, 600, 900, 5400, 7200, 3000, 6000][(i + n) % 7]
        if t + length > a:
            pid = f"prog{n}x{int(t)}"
            p = {"Id": pid, "Name": SHOWS[(i + n) % 7], "Type": "Program", "ChannelId": ch, "ChannelName": f"Kanál {n}", "StartDate": iso(t), "EndDate": iso(t + length),
                 "Overview": "Zkušební popis pořadu.", "IsSeries": (i + n) % 7 == 0}
            if pid in timers: p["TimerId"] = "t" + pid
            out.append(p)
        t += length; i += 1
    return out


def channel(n):
    now = time.time()
    return {"Id": f"ch{n}", "Name": f"Kanál {n}", "Number": str(n), "ChannelNumber": str(n), "Type": "TvChannel", "MediaType": "Video", "ImageTags": {}, "UserData": {"IsFavorite": n == 2},
            "CurrentProgram": programs(f"ch{n}", now, now + 1)[0]}


def ts_segment():
    """Pár vteřin TS z veřejného testovacího HLS, pouští se dokola."""
    global segment
    if segment is None:
        get = lambda u: urllib.request.urlopen(u, timeout=20).read()
        m = HLS
        for _ in range(3):
            line = next(l for l in get(m).decode().splitlines() if l and not l.startswith("#"))
            m = urllib.parse.urljoin(m, line)
            if ".ts" in m: segment = get(m); break
    return segment


class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass

    def send(self, obj, code=200):
        b = b"" if obj is None else json.dumps(obj).encode()
        self.send_response(code); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)

    def handle_all(self):
        n = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(n) if n else None
        u = urllib.parse.urlparse(self.path); p = u.path; q = urllib.parse.parse_qs(u.query)
        wrap = lambda x: {"Items": x, "TotalRecordCount": len(x), "StartIndex": 0}
        if p.startswith(("/LiveTv", "/Sessions/Playing", "/LiveStreams", "/Videos")) or "PlaybackInfo" in p:
            note = {k: v for k, v in json.loads(body).items() if k in ("PositionTicks", "PlayMethod", "LiveStreamId", "EnableDirectPlay", "IsPaused")} if body else ""
            print(time.strftime("%X"), self.command, p, note, flush=True)
        if p == "/LiveTv/Channels": return self.send(wrap([channel(i) for i in range(1, 25)]))
        if p == "/LiveTv/Programs":
            d = json.loads(body); ts = lambda k: dt.datetime.fromisoformat(d[k].replace("Z", "+00:00")).timestamp()
            return self.send(wrap([x for c in d["ChannelIds"] for x in programs(c, ts("MinEndDate"), ts("MaxStartDate") + 1)]))
        if m := re.fullmatch(r"/LiveTv/Programs/(prog(\d+)x(\d+))", p):
            return self.send(programs("ch" + m[2], int(m[3]), int(m[3]) + 1)[-1])
        if p == "/LiveTv/Recordings": return self.send(wrap([]))
        if p == "/LiveTv/Timers/Defaults": return self.send({"ProgramId": q["programId"][0], "PrePaddingSeconds": 60})
        if p in ("/LiveTv/Timers", "/LiveTv/SeriesTimers"):
            if self.command == "POST":
                x = json.loads(body)["ProgramId"]; m = re.fullmatch(r"prog(\d+)x(\d+)", x)
                timers[x] = programs("ch" + m[1], int(m[2]), int(m[2]) + 1)[-1]; return self.send(None, 204)
            return self.send(wrap([{"Id": "t" + k, "Name": v["Name"], "ChannelName": v["ChannelName"], "StartDate": v["StartDate"], "EndDate": v["EndDate"], "Status": "New"} for k, v in timers.items()]))
        if m := re.fullmatch(r"/LiveTv/Timers/t(.+)", p): timers.pop(m[1], None); return self.send(None, 204)
        if m := re.fullmatch(r"/Items/ch(\d+)/PlaybackInfo", p):
            n = int(m[1]); s = {"Id": f"src{n}", "Protocol": "Http", "IsRemote": True, "IsInfiniteStream": True, "LiveStreamId": f"live{n}", "SupportsDirectPlay": True, "SupportsDirectStream": True, "SupportsTranscoding": True,
                                "Container": "ts", "Path": "http://127.0.0.1:8096/LiveTv/LiveStreamFiles/x/stream.ts", "MediaStreams": [{"Index": 0, "Type": "Video"}, {"Index": 1, "Type": "Audio"}]}
            if n % 3 == 2: s.update(Container="hls", Path=HLS)
            if not json.loads(body)["EnableDirectPlay"]: s.update(SupportsDirectPlay=False, SupportsDirectStream=False, TranscodingUrl=f"/Videos/ch1/stream?ApiKey=x&transcode=1")
            return self.send({"MediaSources": [s], "PlaySessionId": "ps"})
        if m := re.fullmatch(r"/Videos/ch(\d+)/stream", p):
            if int(m[1]) % 3 == 0: return self.send({"chyba": "tuner"}, 500)
            if "transcode" not in q and "Token=" not in (self.headers.get("Authorization") or ""): return self.send(None, 401)
            data = ts_segment()
            self.send_response(200); self.send_header("Content-Type", "video/mp2t"); self.send_header("Connection", "close"); self.end_headers(); self.close_connection = True
            try:
                while True:
                    for i in range(0, len(data), 188 * 1000): self.wfile.write(data[i:i + 188 * 1000]); time.sleep(0.1)
            except OSError: return
        if m := re.fullmatch(r"/(?:Items|MediaSegments)/ch(\d+)", p): return self.send(channel(int(m[1])))
        if p.startswith("/LiveStreams") or (p.startswith("/Sessions/Playing") and b'"ch' in (body or b"")): return self.send(None, 204)
        # Ostatní předat demu.
        r = urllib.request.Request(DEMO + self.path, data=body, method=self.command)
        for k in ("Authorization", "Content-Type", "Accept", "Range"):
            if self.headers.get(k): r.add_header(k, self.headers[k])
        try: resp = urllib.request.urlopen(r, timeout=30)
        except urllib.error.HTTPError as e: resp = e
        if p == "/UserViews":
            d = json.loads(resp.read()); d["Items"].append({"Id": "livetv", "Name": "Živá TV", "Type": "UserView", "CollectionType": "livetv"}); return self.send(d)
        if p == "/Users/Me":
            d = json.loads(resp.read()); d["Policy"]["EnableLiveTvManagement"] = True; return self.send(d)
        self.send_response(resp.status)
        for k in ("Content-Type", "Content-Length", "Content-Range", "Accept-Ranges", "Cache-Control"):
            if resp.headers.get(k): self.send_header(k, resp.headers[k])
        if not resp.headers.get("Content-Length"): self.send_header("Connection", "close"); self.close_connection = True
        self.end_headers()
        try:
            while b := resp.read(65536): self.wfile.write(b)
        except OSError: self.close_connection = True

    do_GET = do_POST = do_DELETE = handle_all


if __name__ == "__main__":
    http.server.ThreadingHTTPServer(("127.0.0.1", 8099), H).serve_forever()
