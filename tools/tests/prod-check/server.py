"""A small HTTPS server on 127.0.0.1 that answers like the load balancer's rules and the services behind them.
server.py <folder with cert.pem, key.pem, world.json>; writes its port to <folder>/port and one line per request to
requests.log. world.json: lock (true = origin-www wants the header), page (true = the upgrade page), sha {site, engine, files},
over {"<host><path>": [code, content type, body]} to break one answer."""
import json, os, ssl, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

D = sys.argv[1]
PAGE = "<html><body>x</body></html>"
NGINX_404 = "<html>\r\n<head><title>404 Not Found</title></head>\r\n<body>\r\n<center><h1>404 Not Found</h1></center>\r\n<hr><center>nginx/1.27.3</center>\r\n</body>\r\n</html>\r\n"
HTML, JSON, TEXT = "text/html; charset=utf-8", "application/json", "text/plain"


class H(BaseHTTPRequestHandler):
    def answer(self, w):
        host, path = self.headers["Host"], self.path.split("?")[0]
        key = host + path
        if key in w["over"]:
            return (*w["over"][key], {})
        cf = {"X-Amz-Cf-Id": "abc"} if host in ("www.gkoi.com", "labs.gkoi.com", "dl.gkoi.com", "vod.gkoi.com", "stats.gkoi.com") else {}
        if w["page"] and host in ("www.gkoi.com", "labs.gkoi.com"):
            return 503, HTML, PAGE, {**cf, "X-Maintenance": "1"}
        if host == "origin-www.gkoi.com" and w["lock"] and self.headers.get("X-Origin-Verify") != w["secret"]:
            return 403, TEXT, "Forbidden", {}
        if host in ("origin-cdn.gkoi.com", "origin-labs.gkoi.com") and w["lock"] and self.headers.get("X-Origin-Verify") != w["secret"]:
            return 403, TEXT, "Forbidden", {}  # rules 203 and 212
        if host == "engine.gkoi.com" and path.startswith("/internal/"):  # the engine task's own nginx (edge.conf.template)
            return 404, "text/html", NGINX_404, {"Server": "nginx/1.27.3"}
        if host in ("origin-www.gkoi.com", "www.gkoi.com"):
            if path in ("/", "/files", "/login"):
                return 200, HTML, PAGE, cf
            if path == "/health":
                return 200, JSON, json.dumps({"status": "ok", "checks": {"db": "ok"}, "role": "frontend", "build": {"sha": w["sha"]["site"]}}), cf
            if path == "/api/v1/app/sync/keys":
                return 200, JSON, '{"keys":[{"kid":"a"}]}', cf
        fixed = {
            "origin-labs.gkoi.com/robots.txt": (200, TEXT, "User-agent: *\nDisallow: /\n"),
            "labs.gkoi.com/robots.txt": (200, TEXT, "User-agent: *\nDisallow: /\n"),
            "engine.gkoi.com/api/v1/healthz": (200, JSON, json.dumps({"build": {"sha": w["sha"]["engine"]}})),
            "files.gkoi.com/api/v1/healthz": (200, JSON, json.dumps({"build": {"sha": w["sha"]["files"]}})),
            "files.gkoi.com/api/v1/readyz": (200, JSON, "{}"),
            "files.gkoi.com/api/v2/admin/clients": (404, JSON, '{"error":"not_found"}'),
            "stats-admin.gkoi.com/": (200, HTML, PAGE),
            "origin-live.gkoi.com/": (403, TEXT, "Forbidden"),
            "stats.gkoi.com/healthz": (200, JSON, '{"ok":true}'),
            "dl.gkoi.com/": (403, "text/xml", "MissingKey"), "vod.gkoi.com/": (403, "text/xml", "AccessDenied"),
            "dl.gkoi.com/a/file.zip": (200, "application/zip", "x"), "vod.gkoi.com/s1/playlist.m3u8": (200, TEXT, "#EXTM3U"),
        }
        if key == "gkoi.com/":
            return 301, TEXT, "", {"Location": "https://www.gkoi.com:443/"}
        return (*fixed.get(key, (404, TEXT, "Not found")), cf)

    def do_GET(self):
        with open(f"{D}/world.json") as f:
            w = json.load(f)
        code, kind, body, more = self.answer(w)
        with open(f"{D}/requests.log", "a") as f:
            f.write(f"{self.command} {self.headers['Host']}{self.path} header={'yes' if self.headers.get('X-Origin-Verify') else 'no'}\n")
        self.send_response(code)
        for k, v in {"Content-Type": kind, "Content-Length": str(len(body)), **more}.items():
            self.send_header(k, v)
        self.end_headers()
        if self.command == "GET":
            self.wfile.write(body.encode())

    do_HEAD = do_GET

    def log_message(self, *a):
        pass


s = ThreadingHTTPServer(("127.0.0.1", 0), H)
c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
c.load_cert_chain(f"{D}/cert.pem", f"{D}/key.pem")
s.socket = c.wrap_socket(s.socket, server_side=True)
with open(f"{D}/port.new", "w") as f:
    f.write(str(s.server_address[1]))
os.rename(f"{D}/port.new", f"{D}/port")
s.serve_forever()
