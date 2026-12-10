#!/usr/bin/env python3
"""Deterministic HTTP test server for the Velox emulator tests.

usage: server.py PORT [DOCROOT] [TLSPORT CERT KEY]

Fixed routes are below; anything else is served from DOCROOT (test/www).
"""
import hashlib
import http.server
import os
import urllib.parse
import sys
import time

BIG = bytes((i * 7 + 13) % 251 for i in range(100000))
HELLO = b"Hello from the Velox test server\n"
SLOW_HITS = {}                  # requests for each /slow/ image
LM_HITS = {}                    # requests for each file?lm
IMG_HITS = {}                   # requests for each /imgpage/ file
CACHED = {"v": 1, "200": 0, "304": 0}  # /cached: version, replies
LAZY_HITS = []                  # /lazyimg/: the images asked for
DL_HITS = {}                    # requests for each /dl/ file
ANUBIS = {"n": 0, "issued": {}, "meta": {}, "old": set(), "opassed": 0, "passed": 0, "rejected": 0, "mpassed": 0, "mrejected": 0}  # /anubis/
BGCHECK = {"n": 0, "issued": set(), "passed": 0, "rejected": 0}  # /bgcheck/
BGCHECK_PAGE = """<!doctype html><html lang="sv"><head><meta charset="utf-8">
<title>Kontrollerar webbl\u00e4saren</title></head><body><main><h1>Ett \u00f6gonblick</h1>
<p id="status">Sidan laddas om automatiskt.</p>
<noscript><p>JavaScript beh\u00f6ver vara p\u00e5slaget.</p></noscript></main>
<script>
(async function () {
  const cfg = {"challenge":"%s","difficulty":3,"cookie":"_bg=%%s; Max-Age=1728000; Path=\\/; SameSite=Lax"};
  const enc = new TextEncoder();
  const zeros = '0'.repeat(cfg.difficulty);
  for (let n = 0; ; n++) {
    const buf = new Uint8Array(await crypto.subtle.digest('SHA-256', enc.encode(cfg.challenge + '.' + n)));
    let hex = '';
    for (let i = 0; i < 2; i++) hex += buf[i].toString(16).padStart(2, '0');
    if (hex.startsWith(zeros)) {
      document.cookie = cfg.cookie.replace('%%s', cfg.challenge + '.' + n);
      location.reload();
      return;
    }
  }
})();
</script></body></html>
"""
ANUBIS_PAGE = """<!doctype html><html><head><title>Making sure you&#39;re not a bot!</title>\
<script id="anubis_challenge" type="application/json">\
{"rules":{"algorithm":"fast","difficulty":3},"challenge":{"metadata":{"X-Real-IP":"192.0.2.1"},\
"id":"%s","method":"fast","randomData":"%s","difficulty":3,"spent":false}}
</script><script id="anubis_base_prefix" type="application/json">""
</script><script id="anubis_public_url" type="application/json">""
</script></head><body><h1>Making sure you&#39;re not a bot!</h1><p id="status">Loading...</p>\
<noscript><p>Sadly, you must enable JavaScript to get past this challenge.</p></noscript></body></html>
"""
DOCROOT = sys.argv[2] if len(sys.argv) > 2 else "test/www"


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        sys.stderr.write("server: [%d] %s\n" % (self.client_address[1], fmt % args))

    def send(self, code, body, ctype="text/plain", headers=()):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        for k, v in headers:
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        p = self.path
        if p.startswith("/hello-close"):
            # a new connection each time (TLS: a session resumed)
            self.send(200, b"<title>Hello</title>" + HELLO, "text/html",
                      headers=[("Connection", "close")])
        elif p == "/hello":
            self.send(200, HELLO)
        elif p == "/chunked":
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            for part in (b"chunk one, ", b"chunk two, ", b"chunk three\n"):
                self.wfile.write(b"%x\r\n%s\r\n" % (len(part), part))
            self.wfile.write(b"0\r\n\r\n")
        elif p == "/setcookie":
            self.send(302, b"", headers=[("Location", "/echo/cookie"),
                                         ("Set-Cookie", "test=42; Path=/"),
                                         ("Set-Cookie", "other=x; Path=/nowhere")])
        elif p == "/setcookie2":
            self.send(302, b"", headers=[("Location", "/echo/cookie"),
                                         ("Set-Cookie", "sess=2; Path=/"),
                                         ("Set-Cookie", "keep=1; Max-Age=86400; Path=/"),
                                         ("Set-Cookie", "far=3; Expires=Mon, 01 Jan 2060 00:00:00 GMT; Path=/")])
        elif p == "/auth":
            if self.headers.get("Authorization") == "Basic dXNlcjpwdw==":
                self.send(200, b"auth ok\n")
            else:
                self.send(401, b"<title>Login</title><p>Who are you?",
                          "text/html", headers=[("WWW-Authenticate", 'Basic realm="test"')])
        elif p.startswith("/slowcount/"):
            # requests for /slow/ images whose names start with this
            n = p[len("/slowcount/"):]
            self.send(200, b"%d" % sum(v for k, v in SLOW_HITS.items() if k.startswith(n)))
        elif p.startswith("/hugepage"):
            # a page whose layout takes seconds even on a fast CPU
            n = int(p.split("?")[1].split("&")[0]) if "?" in p else 3000
            css = "".join(".c%d p a { color: #%06x } div.r.c%d > p { margin: 2px %dpx }\n"
                          % (i, i * 2654435 & 0xffffff, i, i % 9) for i in range(60))
            # (selectors no index rules out: each <b> and <i> tries them all)
            css += "".join('div p[lang|="z%d"] b, div p[lang|="z%d"] i { color: #%06x }\n'
                           % (i, i, i * 40503 & 0xffffff) for i in range(150))
            rows = []
            for i in range(n):
                rows.append('<div class="r c%d"><p>Row %d: lorem <a href="#r%d">ipsum</a> '
                            '<b>dolor</b> sit amet, <i>consectetur</i> adipiscing elit, sed do '
                            'eiusmod tempor incididunt ut labore et dolore magna aliqua.</p></div>'
                            % (i % 60, i, i))
                if i % 100 == 99:     # (nested tables: laid out more than once)
                    inner = "<table border=1>" + "".join(
                        "<tr>" + "".join("<td>in %d.%d</td>" % (r, c) for c in range(3)) + "</tr>"
                        for r in range(3)) + "</table>"
                    rows.append("<table border=1>" + "".join(
                        "<tr>" + "".join("<td>cell %d.%d %s</td>" % (r, c, inner) for c in range(4)) + "</tr>"
                        for r in range(4)) + "</table>")
            body = ("<title>Huge</title><style>%s</style><body><h1>Huge</h1>%s<p id=end>End</p>"
                    % (css, "".join(rows))).encode()
            self.send(200, body, "text/html")
        elif p.startswith("/lmhits/"):
            self.send(200, b"%d" % LM_HITS.get(p[len("/lmhits/"):], 0))
        elif p == "/cached":
            # a page with a validator: 304 when the browser has it
            tag = '"v%d"' % CACHED["v"]
            if self.headers.get("If-None-Match") == tag:
                CACHED["304"] += 1
                self.send_response(304)
                self.send_header("ETag", tag)
                self.end_headers()
            else:
                CACHED["200"] += 1
                self.send(200, b"<title>Cached v%d</title><p>Version %d of the page." % (CACHED["v"], CACHED["v"]),
                          "text/html", headers=[("ETag", tag)])
        elif p == "/cached-bump":
            CACHED["v"] += 1
            self.send(200, b"%d" % CACHED["v"])
        elif p.startswith("/imgpage/"):
            # an image as image/...; its requests counted (imgpage test:
            # shown as a page, fetched once)
            name = p[len("/imgpage/"):]
            IMG_HITS[name] = IMG_HITS.get(name, 0) + 1
            ext = name.rsplit(".", 1)[-1]
            ctype = {"jpg": "image/jpeg", "svg": "image/svg+xml"}.get(ext, "image/" + ext)
            with open(os.path.join(DOCROOT, os.path.basename(name)), "rb") as f:
                self.send(200, f.read(), ctype)
        elif p.startswith("/imgpage-count/"):
            self.send(200, b"%d" % IMG_HITS.get(p[len("/imgpage-count/"):], 0))
        elif p == "/cached-count":
            self.send(200, b"200:%d 304:%d" % (CACHED["200"], CACHED["304"]))
        elif p == "/bigslow":
            # big.html in four parts, 2 s apart: laid out again as it comes
            with open(os.path.join(DOCROOT, "big.html"), "rb") as f:
                data = f.read()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            q = len(data) // 4
            for i in range(4):
                part = data[i * q:] if i == 3 else data[i * q:(i + 1) * q]
                if i:
                    time.sleep(2)
                self.wfile.write(b"%x\r\n%s\r\n" % (len(part), part))
                self.wfile.flush()
            self.wfile.write(b"0\r\n\r\n")
        elif p.split("?")[0] == "/trickle":
            # a page in three parts, 5 s apart (chunked): shown as it
            # comes; its style sheet is fetched in the middle of it
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            para = "".join("<p>Paragraph %d of the page that trickles in, with a few words.</p>\n" % i for i in range(60))
            parts = ['<html><head><title>Trickle</title><link rel="stylesheet" href="css/trickle.css"></head>'
                     '<body><p><a href="#late">To the late part</a></p>\n' + para,
                     "<h2>Second part</h2>\n" + para,
                     '<h2 id="late">The late part</h2>\n' + para + "</body></html>"]
            for i, part in enumerate(parts):
                if i:
                    time.sleep(5)
                data = part.encode()
                self.wfile.write(b"%x\r\n%s\r\n" % (len(data), data))
                self.wfile.flush()
            self.wfile.write(b"0\r\n\r\n")
        elif p == "/latecss":
            # a page whose style sheet comes late: shown before it
            self.send(200, b'<html><head><title>Late CSS</title>'
                      b'<link rel="stylesheet" href="/slowcss"></head><body>'
                      b'<p>Shown before its style sheet comes.</p>'
                      b'<p class="late">Moved down by it.</p></body></html>',
                      "text/html")
        elif p == "/slowcss":
            time.sleep(6)
            self.send(200, b".late { margin-top: 600px }", "text/css")
        elif p == "/slowpage":
            time.sleep(12)
            self.send(200, b"<title>Slow</title><p>A slow page.", "text/html")
        elif p.startswith("/slow/"):
            # a slow image: the browser must stay usable meanwhile
            SLOW_HITS[p[6:]] = SLOW_HITS.get(p[6:], 0) + 1
            time.sleep(8)
            with open(os.path.join(DOCROOT, "test.iff"), "rb") as f:
                self.send(200, f.read(), "image/x-ilbm")
        elif p == "/redirect":
            self.send(302, b"", headers=[("Location", "/hello")])
        elif p == "/redirect-rel":
            self.send(301, b"moved", headers=[("Location", "sub/../hello")])
        elif p == "/loop":
            self.send(302, b"", headers=[("Location", "/loop")])
        elif p == "/big":
            self.send(200, BIG, "application/octet-stream")
        elif p.startswith("/huge/"):
            # /huge/N: N MB of /big's pattern (more than the Amiga's RAM:
            # a download goes to its file as it comes), sent as it is made
            # (/huge/N?chunked: in chunks, no length)
            chunked = p.endswith("?chunked")
            n = int(p[len("/huge/"):].split("?")[0]) << 20
            block = bytes((i * 7 + 13) % 251 for i in range(251 * 256))
            self.send_response(200)
            self.send_header("Content-Type", "application/zip")
            if chunked:
                self.send_header("Transfer-Encoding", "chunked")
            else:
                self.send_header("Content-Length", str(n))
            self.end_headers()
            try:
                while n > 0:
                    k = min(n, len(block))
                    if chunked:
                        self.wfile.write(b"%x\r\n" % k + block[:k] + b"\r\n")
                    else:
                        self.wfile.write(block[:k])
                    n -= k
                if chunked:
                    self.wfile.write(b"0\r\n\r\n")
            except (BrokenPipeError, ConnectionResetError):
                self.close_connection = True
        elif p.startswith("/dl/"):
            # /dl/NAME?kb=N&rate=R: N KB of /big's pattern at R KB/s (a
            # download to stop, restart, resume), with Accept-Ranges and an
            # ETag; Range: bytes=A- gives 206 from A (If-Range must match,
            # else all of it: 200); &norange: no ranges (200 always);
            # &nolen: no Content-Length, the connection closes at the end;
            # &changes: a new ETag each time it is asked for (a resume's
            # If-Range does not match: all of it again)
            q = dict(urllib.parse.parse_qsl(p.split("?", 1)[1] if "?" in p else "",
                                            keep_blank_values=True))
            n = int(q.get("kb", "256")) << 10
            rate = int(q.get("rate", "256")) << 10
            name = p.split("?")[0]
            DL_HITS[name] = DL_HITS.get(name, 0) + 1
            etag = '"dl-%d"' % n
            if "changes" in q:
                etag = '"dl-%d-%d"' % (n, DL_HITS[name])
            block = bytes((i * 7 + 13) % 251 for i in range(251 * 256))
            start = 0
            rng = self.headers.get("Range", "")
            ifr = self.headers.get("If-Range")
            sys.stderr.write("server: DL %s range=%s if-range=%s\n" % (
                p.split("?")[0], rng or "-", ifr or "-"))
            if rng.startswith("bytes=") and "norange" not in q and (ifr is None or ifr == etag):
                start = int(rng[6:].split("-")[0])
            if start >= n and n:
                self.send_response(416)
                self.send_header("Content-Range", "bytes */%d" % n)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            self.send_response(206 if start else 200)
            self.send_header("Content-Type", "application/zip")
            if "norange" not in q:
                self.send_header("Accept-Ranges", "bytes")
                self.send_header("ETag", etag)
            if start:
                self.send_header("Content-Range", "bytes %d-%d/%d" % (start, n - 1, n))
            if "nolen" in q:
                self.send_header("Connection", "close")
                self.close_connection = True
            else:
                self.send_header("Content-Length", str(n - start))
            self.end_headers()
            try:
                pos = start
                while pos < n:
                    k = min(n - pos, 4096, rate // 10 or 1)
                    off = pos % len(block)
                    chunk = (block[off:] + block)[:k]
                    self.wfile.write(chunk)
                    self.wfile.flush()
                    pos += k
                    time.sleep(k / rate)
            except (BrokenPipeError, ConnectionResetError):
                self.close_connection = True
        elif p == "/attach":
            # HTML, but to be saved (Content-Disposition: attachment)
            self.send(200, b"<title>Report</title><p>A report.", "text/html",
                      headers=[("Content-Disposition", 'attachment; filename="report.txt"')])
        elif p.startswith("/anubis/"):
            # behind a (fake) Anubis: its challenge until it is solved
            cookie = self.headers.get("Cookie", "")
            if "anubis-auth=ok" in cookie:
                self.send(200, b"<title>Past Anubis</title><p>Let in.", "text/html")
                return
            ANUBIS["n"] += 1
            cid = "019ad7a2-0000-7000-8000-%012d" % ANUBIS["n"]
            data = hashlib.sha512(b"%d" % ANUBIS["n"]).hexdigest()
            page = ANUBIS_PAGE % (cid, data)
            if p.startswith("/anubis/sha/"):   # "sha256": bytes, 12 zero bits
                page = page.replace('"fast"', '"sha256"').replace('"difficulty":3', '"difficulty":12')
                ANUBIS["issued"][cid] = ("sha256", data)
            else:
                ANUBIS["issued"][cid] = data
            self.send(200, page.encode(), "text/html; charset=utf-8",
                      headers=[("Cache-Control", "no-store"),
                               ("Set-Cookie", "techaro.lol-anubis-cookie-verification=%s; Path=/; "
                                "Expires=%s; SameSite=None; Partitioned"
                                % (cid, self.date_time_string(time.time() + 1800)))])
        elif p.startswith("/lazyimg/"):
            # an image whose requests are noted (loading=lazy)
            LAZY_HITS.append(p[9:].split(".")[0])
            with open(os.path.join(DOCROOT, "bgtile.png"), "rb") as f:
                self.send(200, f.read(), "image/png")
        elif p == "/lazyhits":
            self.send(200, ",".join(LAZY_HITS).encode())
        elif p.startswith("/bgcheck/"):
            # a site's own check (as 99musik.se's): a cookie of
            # challenge.nonce whose SHA-256 begins with 3 zero digits
            c = dict(x.strip().split("=", 1) for x in self.headers.get("Cookie", "").split(";") if "=" in x)
            v = c.get("_bg", "")
            if v.rsplit(".", 1)[0] in BGCHECK["issued"] and hashlib.sha256(v.encode()).hexdigest().startswith("000"):
                BGCHECK["passed"] += 1
                self.send(200, b"<title>Past the check</title><p>Let in.", "text/html")
                return
            if v.rsplit(".", 1)[0] in BGCHECK["issued"]:
                BGCHECK["rejected"] += 1    # (not one of an earlier run's)
            BGCHECK["n"] += 1
            chal = "1797764652.%s" % hashlib.sha256(b"bg%d" % BGCHECK["n"]).hexdigest()
            BGCHECK["issued"].add(chal)
            self.send(403, (BGCHECK_PAGE % chal).encode(), "text/html; charset=utf-8",
                      headers=[("Cache-Control", "no-store")])
        elif p.startswith("/bgstat"):
            self.send(200, b"passed %d rejected %d" % (BGCHECK["passed"], BGCHECK["rejected"]))
        elif p.startswith("/anubisold/"):
            # Anubis up to v1.15: its version in the page, no challenge
            if "anubis-auth-old=ok" in self.headers.get("Cookie", ""):
                self.send(200, b"<title>Past old Anubis</title><p>Let in.", "text/html")
                return
            self.send(200, b'<!doctype html><html><head><title>Making sure you&#39;re not a bot!</title>'
                      b'<script id="anubis_version" type="application/json">"v1.15.0-37-g878b371"\n</script>'
                      b'<script async type="module" src="/.within.website/x/cmd/anubis/static/js/main.mjs">'
                      b'</script></head><body><h1>Making sure you&#39;re not a bot!</h1></body></html>',
                      "text/html; charset=utf-8", headers=[("Cache-Control", "no-store")])
        elif p.startswith("/anubismeta/"):
            # Anubis's metarefresh method: no work, a refresh after 2 s to
            # pass-challenge, as a Refresh header (hdr) or a <meta> (tag)
            mode = p.split("/")[2]
            if "anubis-auth-%s=ok" % mode in self.headers.get("Cookie", ""):
                self.send(200, b"<title>Past Anubis %s</title><p>Let in." % mode.encode(), "text/html")
                return
            ANUBIS["n"] += 1
            cid = "019ad7a2-0000-7000-9000-%012d" % ANUBIS["n"]
            data = hashlib.sha512(b"m%d" % ANUBIS["n"]).hexdigest()
            ANUBIS["meta"][cid] = data
            to = ("/.within.website/x/cmd/anubis/api/pass-challenge?challenge=%s&id=%s&redir=%s"
                  % (data, cid, urllib.parse.quote(p, safe="")))
            chal = ('{"rules":{"algorithm":"metarefresh","difficulty":1},"challenge":{"id":"%s",'
                    '"method":"metarefresh","randomData":"%s","difficulty":1}}' % (cid, data))
            body = ('<!doctype html><html><head><title>Making sure you&#39;re not a bot!</title>'
                    '<script id="anubis_challenge" type="application/json">%s\n</script></head><body>'
                    '<h1>Making sure you&#39;re not a bot!</h1>%s</body></html>'
                    % (chal, '<meta http-equiv="refresh" content="2; url=%s">' % to.replace("&", "&amp;")
                       if mode == "tag" else ""))
            hdrs = [("Cache-Control", "no-store"),
                    ("Set-Cookie", "techaro.lol-anubis-cookie-verification=%s; Path=/; Expires=%s"
                     % (cid, self.date_time_string(time.time() + 1800)))]
            if mode == "hdr":
                hdrs.append(("Refresh", "2; url=" + to))
            self.send(200, body.encode(), "text/html; charset=utf-8", headers=hdrs)
        elif p.startswith("/anubisoldstat"):
            self.send(200, b"passed %d" % ANUBIS["opassed"])
        elif p.startswith("/anubismetastat"):
            self.send(200, b"passed %d rejected %d" % (ANUBIS["mpassed"], ANUBIS["mrejected"]))
        elif p.startswith("/anubisstat"):
            self.send(200, b"passed %d rejected %d" % (ANUBIS["passed"], ANUBIS["rejected"]))
        elif p.startswith("/.within.website/x/cmd/anubis/api/pass-challenge?"):
            q = dict(urllib.parse.parse_qsl(p.split("?", 1)[1]))
            cid = q.get("id", "")
            if not cid:                 # up to v1.15: no id, no cookie
                ok = [d for d in ANUBIS["old"]
                      if hashlib.sha256((d + q.get("nonce", "")).encode()).hexdigest() == q.get("response")]
                if ok and q["response"].startswith("000") and q.get("elapsedTime", "").isdigit() \
                        and q.get("redir", "").startswith("http://127.0.0.1:8080/anubisold/"):
                    ANUBIS["old"].discard(ok[0])
                    ANUBIS["opassed"] += 1
                    self.send(302, b"", headers=[("Location", q["redir"]),
                                                 ("Set-Cookie", "techaro.lol-anubis-auth-old=ok; Path=/")])
                else:
                    self.send(403, b"<title>Oh noes!</title><p>Invalid response.", "text/html")
                return
            if "challenge" in q:        # metarefresh: the data back, no work
                if (ANUBIS["meta"].get(cid) == q["challenge"]
                        and "verification=" + cid in self.headers.get("Cookie", "")
                        and q.get("redir", "").startswith("/anubismeta/")):
                    ANUBIS["mpassed"] += 1
                    mode = q["redir"].split("/")[2]
                    self.send(302, b"", headers=[("Location", q["redir"]),
                                                 ("Set-Cookie", "techaro.lol-anubis-auth-%s=ok; Path=/" % mode)])
                else:
                    ANUBIS["mrejected"] += 1
                    self.send(403, b"<title>Oh noes!</title><p>Invalid response.", "text/html")
                return
            data = ANUBIS["issued"].get(cid)
            if isinstance(data, tuple):   # "sha256": the data's bytes, the
                b = bytes.fromhex(data[1])    # nonce 4 bytes (LE if the last
                n = int(q.get("nonce", "0")) & 0xffffffff     # byte >= $80)
                h = hashlib.sha256(b + n.to_bytes(4, "little" if b[-1] >= 0x80 else "big")).hexdigest()
                zeros = int(h, 16) >> (256 - 12) == 0
            else:
                h = hashlib.sha256((str(data) + q.get("nonce", "")).encode()).hexdigest()
                zeros = h.startswith("000")
            if (data and "verification=" + cid in self.headers.get("Cookie", "")
                    and h == q.get("response") and zeros
                    and q.get("elapsedTime", "").isdigit()
                    and q.get("redir", "").startswith("http://127.0.0.1:8080/anubis/")):
                ANUBIS["passed"] += 1
                self.send(302, b"", headers=[("Location", q["redir"]),
                                             ("Set-Cookie", "techaro.lol-anubis-auth=ok%s; Path=/" % ("x" * 400))])
            else:
                ANUBIS["rejected"] += 1
                self.send(403, b"<title>Oh noes!</title><p>Invalid response.", "text/html")
        elif p.startswith("/echo"):
            # body = request line + headers as received
            lines = [self.requestline] + [f"{k}: {v}" for k, v in self.headers.items()]
            self.send(200, ("\n".join(lines) + "\n").encode("latin-1"))
        else:
            path = os.path.normpath(p.split("?")[0]).lstrip("/")
            full = os.path.join(DOCROOT, path)
            if os.path.isdir(full):
                full = os.path.join(full, "index.html")
            if os.path.isfile(full) and os.path.realpath(full).startswith(os.path.realpath(DOCROOT)):
                ctype = ("text/html; charset=utf-8" if full.endswith(".html") else
                         "text/css" if full.endswith(".css") else
                         "image/svg+xml" if full.endswith(".svg") else "application/octet-stream")
                hdrs = []
                if p.endswith("?nostore"):  # (never kept: a forum's pages)
                    hdrs = [("Cache-Control", "no-store")]
                if p.endswith("?lm"):
                    # unchanged for long, no max-age: fresh for a while
                    # (heuristic freshness); its requests are counted
                    LM_HITS[path] = LM_HITS.get(path, 0) + 1
                    hdrs = [("Last-Modified", "Mon, 01 Jan 2024 00:00:00 GMT")]
                with open(full, "rb") as f:
                    self.send(200, f.read(), ctype, headers=hdrs)
            else:
                self.send(404, b"not found\n")


    def do_POST(self):
        n = int(self.headers.get("Content-Length", 0))
        body = self.rfile.read(n)
        if self.path == "/.within.website/x/cmd/anubis/api/make-challenge":
            # Anubis up to v1.15: the page asks for its challenge
            ANUBIS["n"] += 1
            data = hashlib.sha256(b"old%d" % ANUBIS["n"]).hexdigest()
            ANUBIS["old"].add(data)
            self.send(200, b'{"challenge":"%s","rules":{"difficulty":3,"report_as":3,"algorithm":"fast"}}'
                      % data.encode())
            return
        if self.path.startswith("/upload"):
            # multipart/form-data: each part logged (a file: its name,
            # type, size and MD5), not the bytes
            ctype = self.headers.get("Content-Type", "")
            sys.stderr.write("server: POST %s %s\n" % (self.path, ctype))
            b = ctype.split("boundary=", 1)[-1].encode("latin-1")
            for part in body.split(b"--" + b)[1:]:
                if part.startswith(b"--"):
                    break
                head, _, data = part[2:].partition(b"\r\n\r\n")
                data = data[:-2] if data.endswith(b"\r\n") else data
                h = head.decode("latin-1")
                name = h.split('name="', 1)[1].split('"', 1)[0]
                if 'filename="' in h:
                    fn = h.split('filename="', 1)[1].split('"', 1)[0]
                    ct = h.split("Content-Type: ", 1)[1].split("\r", 1)[0] \
                        if "Content-Type: " in h else "-"
                    sys.stderr.write("server: UPLOAD %s file=%s type=%s size=%d md5=%s\n" % (
                        name, fn, ct, len(data), hashlib.md5(data).hexdigest()))
                else:
                    sys.stderr.write("server: UPLOAD %s=%s\n" % (
                        name, data.decode("utf-8", "replace")))
            self.send(200, b"<title>Uploaded</title><p>Thank you.", "text/html")
            return
        sys.stderr.write("server: POST %s body=%s\n" % (self.path, body.decode("latin-1")))
        if self.path.startswith("/echo"):
            text = "%s\n%s\n" % (self.requestline, body.decode("latin-1"))
            self.send(200, text.encode("latin-1"))
        else:
            self.send(404, b"not found\n")


if __name__ == "__main__":
    import ssl
    import threading
    port = int(sys.argv[1])
    if len(sys.argv) > 5:  # the same site over TLS as well; also on
        # 127.0.0.2, which the certificate does not name
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(sys.argv[4], sys.argv[5])
        # the client's cipher order, as most servers do (nginx, Apache
        # defaults; Cloudflare for ChaCha20)
        ctx.options &= ~ssl.OP_CIPHER_SERVER_PREFERENCE
        for addr in ("127.0.0.1", "127.0.0.2"):
            tls = http.server.ThreadingHTTPServer((addr, int(sys.argv[3])), Handler)
            tls.socket = ctx.wrap_socket(tls.socket, server_side=True)
            threading.Thread(target=tls.serve_forever, daemon=True).start()
        # and a server that speaks only TLS 1.3, on the next port
        ctx13 = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx13.load_cert_chain(sys.argv[4], sys.argv[5])
        ctx13.minimum_version = ssl.TLSVersion.TLSv1_3
        tls = http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[3]) + 1), Handler)
        tls.socket = ctx13.wrap_socket(tls.socket, server_side=True)
        threading.Thread(target=tls.serve_forever, daemon=True).start()
        # and one whose key exchange is P-384 only (as files.scene.org)
        ctx384 = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx384.load_cert_chain(sys.argv[4], sys.argv[5])
        ctx384.set_ecdh_curve("secp384r1")
        ctx384.set_ciphers("ECDHE+AESGCM:ECDHE+CHACHA20")
        tls = http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[3]) + 2), Handler)
        tls.socket = ctx384.wrap_socket(tls.socket, server_side=True)
        threading.Thread(target=tls.serve_forever, daemon=True).start()
    http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
