// envs/loadtest — the stub `media-agent` beside the pools (node 22, no dependencies; runs in the mediamtx image).
// "Auth off" WITHOUT editing prod's pool.yml: pool.yml's authHTTPAddress is http://media-agent:3004/mtx/auth and its
// hooks POST to http://media-agent:3005 — this answers them.
//   :3004 POST /mtx/auth       200 for everything; an SRT publish gets {"srtPassphrase": <the run's passphrase>}
//                              (the patched +gkoi MediaMTX refuses an SRT publish whose answer carries none)
//   :3005 POST /mtx/segment    deletes the closed segment (the real agent deletes it after its upload; no upload here)
//   :3005 POST /mtx/stopped    200
//   :3005 GET  /stats          the counters, JSON
import http from "node:http";
import fs from "node:fs/promises";
import path from "node:path";

const PASS = process.env.LOADTEST_SRT_PASSPHRASE ?? "";
const c = { auth: 0, authPublish: 0, authRead: 0, authApi: 0, authSrtPublish: 0, segment: 0, segmentDeleted: 0, segmentErrors: 0, stopped: 0 };

function body(req) {
  return new Promise((resolve) => {
    let b = "";
    req.on("data", (d) => {
      b += d;
      if (b.length > 65536) req.destroy();
    });
    req.on("end", () => resolve(b));
    req.on("error", () => resolve(""));
  });
}

function reply(res, status, json) {
  if (json === undefined) {
    res.writeHead(status);
    res.end();
  } else {
    res.writeHead(status, { "content-type": "application/json" });
    res.end(JSON.stringify(json));
  }
}

http
  .createServer(async (req, res) => {
    if (req.method === "POST" && req.url.startsWith("/mtx/auth")) {
      let j = {};
      try {
        j = JSON.parse(await body(req));
      } catch {}
      c.auth++;
      if (j.action === "publish") c.authPublish++;
      else if (j.action === "read") c.authRead++;
      else if (j.action === "api") c.authApi++;
      if (j.protocol === "srt" && j.action === "publish") {
        c.authSrtPublish++;
        return reply(res, 200, { srtPassphrase: PASS });
      }
      return reply(res, 200);
    }
    return reply(res, 404);
  })
  .listen(3004);

http
  .createServer(async (req, res) => {
    if (req.method === "POST" && req.url.startsWith("/mtx/segment")) {
      const p = new URLSearchParams(await body(req));
      c.segment++;
      const abs = path.resolve(p.get("segment") ?? "");
      if (abs.startsWith("/recordings/")) {
        try {
          await fs.unlink(abs);
          c.segmentDeleted++;
        } catch {
          c.segmentErrors++;
        }
      } else c.segmentErrors++;
      return reply(res, 200);
    }
    if (req.method === "POST" && req.url.startsWith("/mtx/stopped")) {
      await body(req);
      c.stopped++;
      return reply(res, 200);
    }
    if (req.method === "GET" && req.url === "/stats") return reply(res, 200, c);
    return reply(res, 404);
  })
  .listen(3005);

console.log("stub-hook: listening on :3004 (auth) and :3005 (segment/stopped/stats)");
