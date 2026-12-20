// Mobile horizontal-overflow pass: layout width vs device width (390) on every crawled mobile page.
import { createRequire } from "module"; import fs from "fs";
const require = createRequire(import.meta.url);
const { chromium, devices } = require(require.resolve("playwright", { paths: [process.env.PWROOT] }));
const d = JSON.parse(fs.readFileSync("/tmp/claude-0/s/967011967647/scratchpad/audit/ux/crawl-all.json", "utf8"));
const CFG = { admin: "admin@dlang.test", coach: "coach2@dlang.test", parent: "parent1@dlang.test", player: "player1@dlang.test", public: null };
const b = await chromium.launch(); const out = [];
for (const role of Object.keys(CFG)) {
  const base = role === "public" ? "http://dlang.localhost:3000" : "http://localhost:3000";
  const paths = d.results.filter((r) => r.role === role && r.mode === "mobile" && r.status === 200).map((r) => r.path);
  const ctx = await b.newContext({ ...devices["iPhone 13"], deviceScaleFactor: 1 }); await ctx.addCookies([{ name: "locale", value: "fr", url: base }]);
  const p = await ctx.newPage();
  if (CFG[role]) { await p.goto(base + "/login"); await p.fill("#email", CFG[role]); await p.fill("#password", process.env.TEST_PASSWORD); await p.click('button[type="submit"]'); await p.waitForURL((u) => !u.pathname.startsWith("/login")); }
  for (const path of paths) {
    try { await p.goto(base + path, { waitUntil: "load", timeout: 30000 }); await p.waitForTimeout(300); } catch { continue; }
    const r = await p.evaluate(() => { const W = 390; const sw = document.documentElement.scrollWidth; if (sw <= W + 1) return null;
      const off = [...document.querySelectorAll("main *, body > div *")].filter((e) => { const x = e.getBoundingClientRect(); return x.width > 0 && x.right > W + 2 && !e.closest(".fixed"); });
      const leaf = off.filter((e) => !off.some((o) => o !== e && e.contains(o))).slice(0, 2).map((e) => e.tagName.toLowerCase() + "." + String(e.className).split(" ").slice(0, 4).join("."));
      const tbl = off.find((e) => e.tagName === "TABLE"); return { sw, leaf, table: !!tbl }; });
    if (r) out.push({ role, path, ...r });
  }
  console.log(role, paths.length, "checked;", out.filter((o) => o.role === role).length, "overflow");
  await ctx.close();
}
await b.close();
fs.writeFileSync("/tmp/claude-0/s/967011967647/scratchpad/audit/ux/ovf.json", JSON.stringify(out, null, 1));
