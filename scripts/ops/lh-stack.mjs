#!/usr/bin/env node
/**
 * Minimal "Supabase" for Lighthouse CI (and local perf runs): no secrets, no
 * real data. It serves the synthetic, seeded throwaway database built by
 * scripts/db-test.sh through PostgREST, under the paths supabase-js uses.
 *
 *   node scripts/ops/lh-stack.mjs keys            -> prints KEY=VALUE lines: a random
 *        per-run JWT secret plus anon / service_role tokens signed with it
 *        (append to $GITHUB_ENV). They are useless outside this run.
 *   node scripts/ops/lh-stack.mjs proxy <port> <postgrestPort>
 *        -> /rest/v1/* is forwarded to PostgREST; /auth/v1/* answers 401
 *           (anonymous visitor: no session); anything else 404.
 *
 * Not for production or staging. Used by the `lighthouse` job in
 * .github/workflows/ci.yml; see docs/ops/lighthouse-ci.md.
 */
import { createHmac, randomBytes } from "node:crypto";
import http from "node:http";

const [, , cmd, a1, a2] = process.argv;

if (cmd === "keys") {
  const secret = randomBytes(32).toString("hex");
  const b64 = (o) => Buffer.from(JSON.stringify(o)).toString("base64url");
  const exp = Math.floor(Date.now() / 1000) + 6 * 3600;
  const sign = (role) => {
    const h = `${b64({ alg: "HS256", typ: "JWT" })}.${b64({ role, iss: "lh-ci", exp })}`;
    return `${h}.${createHmac("sha256", secret).update(h).digest("base64url")}`;
  };
  process.stdout.write(`LH_JWT_SECRET=${secret}\nLH_ANON_KEY=${sign("anon")}\nLH_SERVICE_KEY=${sign("service_role")}\n`);
} else if (cmd === "proxy") {
  const port = Number(a1 ?? 54407);
  const upstream = Number(a2 ?? 54406);
  http
    .createServer((req, res) => {
      const url = req.url ?? "/";
      if (url.startsWith("/rest/v1")) {
        const p = http.request(
          { host: "127.0.0.1", port: upstream, path: url.slice("/rest/v1".length) || "/", method: req.method, headers: req.headers },
          (r) => { res.writeHead(r.statusCode ?? 502, r.headers); r.pipe(res); },
        );
        p.on("error", () => { res.writeHead(502); res.end(); });
        req.pipe(p);
        return;
      }
      if (url.startsWith("/auth/v1")) {
        res.writeHead(401, { "content-type": "application/json" });
        res.end(JSON.stringify({ code: 401, error_code: "no_session", msg: "anonymous" }));
        return;
      }
      res.writeHead(404, { "content-type": "application/json" });
      res.end("{}");
    })
    .listen(port, "127.0.0.1", () => console.log(`lh-stack proxy on 127.0.0.1:${port} -> PostgREST :${upstream}`));
} else {
  console.error("usage: lh-stack.mjs keys | proxy <port> <postgrestPort>");
  process.exit(2);
}
