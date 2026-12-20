import { createRequire } from "module"; import fs from "fs";
const require = createRequire(import.meta.url);
const { chromium, devices } = require(require.resolve("playwright", { paths: [process.env.PWROOT] }));
const AXE = fs.readFileSync("/tmp/claude-0/s/967011967647/scratchpad/audit/ux/node_modules/axe-core/axe.min.js", "utf8");
const L = "http://localhost:3100", P = "http://dlang.localhost:3100";
const EN_RE = /\b(the|and|Upcoming|Nothing|Save|Cancel|Delete|Add|Edit|View|Search|Loading|Submit|Back|Settings|Players|Week|Today|Tomorrow|Invoice|Payment|Due|Paid|Status|Name|Email|Phone|Select|Create|Update|No [a-z]+ yet|Total|Amount|Open|Close)\b/;
const PLAN = JSON.parse(fs.readFileSync(process.argv[2], "utf8"));
const b = await chromium.launch(); const out = [];
for (const [email, pages] of PLAN) {
  const ctx = await b.newContext({ ...devices["iPhone 13"], deviceScaleFactor: 1, locale: "fr-CH" });
  for (const u of [L, P]) await ctx.addCookies([{ name: "locale", value: "fr", url: u }]);
  const page = await ctx.newPage();
  if (email) { await page.goto(L + "/login", { timeout: 120000 }); await page.fill("#email", email); await page.fill("#password", process.env.TEST_PASSWORD); await page.click('button[type="submit"]'); await page.waitForURL((u) => !u.pathname.startsWith("/login"), { timeout: 120000 }); }
  let banner = false;
  for (const path of pages) {
    const base = email ? L : P;
    let status = 0; try { const r = await page.goto(base + path, { waitUntil: "load", timeout: 120000 }); status = r?.status() ?? 0; } catch (e) { out.push({ path, err: String(e).slice(0, 80) }); continue; }
    await page.waitForLoadState("networkidle", { timeout: 10000 }).catch(() => {});
    if (!banner) await page.getByRole("button", { name: /^(Necessary only|Nécessaires uniquement)$/ }).click({ timeout: 2500 }).then(() => { banner = true; }).catch(() => {});
    const info = await page.evaluate(() => {
      const vis = (el) => { const r = el.getBoundingClientRect(); const cs = getComputedStyle(el); return r.width > 0 && r.height > 0 && cs.visibility !== "hidden" && cs.display !== "none"; };
      const unl = [...document.querySelectorAll("input:not([type=hidden]):not([type=submit]):not([type=button]), select, textarea")].filter(vis).filter((i) => !(i.labels?.length) && !i.getAttribute("aria-label") && !i.getAttribute("aria-labelledby") && !i.closest("label")).map((i) => i.name || i.id || i.type);
      return { sw: document.documentElement.scrollWidth, unl };
    });
    const body = await page.locator("body").innerText().catch(() => "");
    const en = [...new Set(body.split("\n").filter((l) => EN_RE.test(l) && l.length < 120))];
    const errScreen = /Something went wrong|Une erreur s.est produite|introuvable/i.test(body);
    await page.addScriptTag({ content: AXE });
    const v = await page.evaluate(async () => (await window.axe.run(document, { resultTypes: ["violations"] })).violations.map((v) => ({ id: v.id, impact: v.impact, n: v.nodes.length })));
    const contrast = v.find((x) => x.id === "color-contrast")?.n ?? 0;
    const serious = v.filter((x) => x.impact === "serious" || x.impact === "critical").reduce((a, x) => a + x.n, 0);
    const row = { path, status, sw: info.sw, unlabeled: info.unl.length, enLines: en.length, en: en.slice(0, 4), contrast, serious, errScreen };
    out.push(row); console.log(JSON.stringify(row).slice(0, 400));
  }
  await ctx.close();
}
await b.close();
fs.writeFileSync(process.argv[3], JSON.stringify(out, null, 1));
