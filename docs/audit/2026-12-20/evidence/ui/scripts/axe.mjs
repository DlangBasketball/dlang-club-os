// axe-core + focus-visibility + screenshots on the most-used screens (iPhone 13, FR).
import { createRequire } from "module"; import fs from "fs";
const require = createRequire(import.meta.url);
const { chromium, devices } = require(require.resolve("playwright", { paths: [process.env.PWROOT] }));
const AXE = fs.readFileSync("/tmp/claude-0/s/967011967647/scratchpad/audit/ux/node_modules/axe-core/axe.min.js", "utf8");
const SHOTS = "/home/user/dlang-club-os/docs/audit/2026-12-20/evidence/ui";
const L = "http://localhost:3000", P = "http://dlang.localhost:3000";
const PLAN = [
  [null, [[P, "/", "public-home"], [P, "/login", "public-login"], [P, "/register/camps", "public-camps"], [P, "/club", "public-club"], [P, "/signup", "public-signup"]]],
  ["admin@dlang.test", [[L, "/admin/dashboard", "admin-dashboard"], [L, "/admin/athletes", "admin-athletes"], [L, "/admin/families", "admin-families"], [L, "/admin/invoices", "admin-invoices"], [L, "/admin/registrations", "admin-registrations"], [L, "/admin/programs", "admin-programs"]]],
  ["coach2@dlang.test", [[L, "/coach", "coach-home"], [L, "/coach/trainings", "coach-trainings"], [L, "/coach/attendance", "coach-attendance"]]],
  ["parent1@dlang.test", [[L, "/parent/home", "parent-home"], [L, "/parent/invoices", "parent-invoices"], [L, "/parent/children", "parent-children"], [L, "/parent/camps", "parent-camps"], [L, "/parent/bookings", "parent-bookings"]]],
  ["player1@dlang.test", [[L, "/player/home", "player-home"]]],
];
const b = await chromium.launch(); const out = [];
for (const [email, pages] of PLAN) {
  const ctx = await b.newContext({ ...devices["iPhone 13"], deviceScaleFactor: 1, locale: "fr-CH" });
  for (const u of [L, P]) await ctx.addCookies([{ name: "locale", value: "fr", url: u }]);
  const page = await ctx.newPage();
  if (email) { await page.goto(L + "/login"); await page.fill("#email", email); await page.fill("#password", process.env.TEST_PASSWORD); await page.click('button[type="submit"]'); await page.waitForURL((u) => !u.pathname.startsWith("/login"), { timeout: 30000 }); }
  let bannerDone = false;
  for (const [base, path, name] of pages) {
    await page.goto(base + path, { waitUntil: "load" }); await page.waitForLoadState("networkidle", { timeout: 8000 }).catch(() => {});
    if (!bannerDone) { await page.getByRole("button", { name: /^(Necessary only|Nécessaires uniquement)$/ }).click({ timeout: 2500 }).then(() => { bannerDone = true; }).catch(() => {}); }
    await page.screenshot({ path: `${SHOTS}/${name}.png` });
    await page.addScriptTag({ content: AXE });
    const r = await page.evaluate(async () => { const res = await window.axe.run(document, { resultTypes: ["violations"] }); return res.violations.map((v) => ({ id: v.id, impact: v.impact, n: v.nodes.length, ex: v.nodes.slice(0, 2).map((n) => n.target.join(" ").slice(0, 80)) })); });
    // focus visibility: tab 12 times and check that the focused element draws an outline or box-shadow
    await page.evaluate(() => document.activeElement?.blur()); await page.locator("body").click({ position: { x: 1, y: 1 } }).catch(() => {});
    let tabbed = 0, noRing = [];
    for (let i = 0; i < 12; i++) { await page.keyboard.press("Tab"); const f = await page.evaluate(() => { const e = document.activeElement; if (!e || e === document.body) return null; const cs = getComputedStyle(e); const ring = (cs.outlineStyle !== "none" && parseFloat(cs.outlineWidth) > 0) || (cs.boxShadow && cs.boxShadow !== "none"); return { ring, d: e.tagName.toLowerCase() + ":" + (e.innerText || e.getAttribute("aria-label") || "").trim().slice(0, 25) }; }); if (f) { tabbed++; if (!f.ring) noRing.push(f.d); } }
    out.push({ name, path, violations: r, tabbed, noRing });
    const ser = r.filter((v) => v.impact === "serious" || v.impact === "critical");
    console.log(name, "violations", r.length, "serious/critical", ser.map((v) => `${v.id}(${v.impact},${v.n})`).join(" "), "| focus missing", noRing.length + "/" + tabbed);
  }
  await ctx.close();
}
await b.close();
fs.writeFileSync("/tmp/claude-0/s/967011967647/scratchpad/audit/ux/axe.json", JSON.stringify(out, null, 1));
