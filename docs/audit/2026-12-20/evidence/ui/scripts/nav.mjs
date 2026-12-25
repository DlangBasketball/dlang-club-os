// Navigation inventory per role + token contrast (computed tenant values).
import { createRequire } from "module"; import fs from "fs";
const require = createRequire(import.meta.url);
const { chromium, devices } = require(require.resolve("playwright", { paths: [process.env.PWROOT] }));
const L = "http://localhost:3000"; const SHOTS = "/home/user/dlang-club-os/docs/audit/2026-12-20/evidence/ui";
const b = await chromium.launch(); const out = {};
const login = async (page, email) => { await page.goto(L + "/login"); await page.fill("#email", email); await page.fill("#password", process.env.TEST_PASSWORD); await page.click('button[type="submit"]'); await page.waitForURL((u) => !u.pathname.startsWith("/login"), { timeout: 30000 }); await page.getByRole("button", { name: /^(Necessary only|Nécessaires uniquement)$/ }).click({ timeout: 2500 }).catch(() => {}); };
// Admin desktop sidebar: expand every group, list links.
{
  const ctx = await b.newContext({ viewport: { width: 1440, height: 900 } }); await ctx.addCookies([{ name: "locale", value: "fr", url: L }]);
  const page = await ctx.newPage(); await login(page, "admin@dlang.test"); await page.goto(L + "/admin/dashboard"); await page.waitForLoadState("networkidle").catch(() => {});
  const nav = page.locator("aside nav, nav[aria-label]").first();
  for (let i = 0; i < 3; i++) { const closed = nav.locator("button[aria-expanded=false]"); const n = await closed.count(); for (let k = 0; k < n; k++) await closed.nth(0).click().catch(() => {}); }
  out.adminSidebar = await page.evaluate(() => { const navs = [...document.querySelectorAll("aside nav, nav")]; const n = navs.sort((a, b) => b.querySelectorAll("a").length - a.querySelectorAll("a").length)[0];
    return { groups: [...n.querySelectorAll("button[aria-expanded]")].map((x) => x.innerText.trim()), links: [...n.querySelectorAll("a")].map((a) => [a.innerText.trim(), a.getAttribute("href")]) }; });
  await page.screenshot({ path: `${SHOTS}/admin-sidebar-desktop.png` });
  // tokens
  out.tokens = await page.evaluate(() => { const cs = getComputedStyle(document.documentElement); const o = {}; for (const k of ["--bg", "--bg-secondary", "--surface", "--surface-elevated", "--text", "--text-secondary", "--text-muted", "--text-subtle", "--text-disabled", "--brand-primary", "--brand-primary-text", "--brand-accent-text", "--success-text", "--warning-text", "--danger-text", "--info-text", "--success", "--brand-primary-contrast"]) o[k] = cs.getPropertyValue(k).trim(); o.theme = document.documentElement.dataset.theme; return o; });
  await ctx.close();
}
for (const [role, email, home] of [["admin", "admin@dlang.test", "/admin/dashboard"], ["coach", "coach2@dlang.test", "/coach"], ["parent", "parent1@dlang.test", "/parent/home"], ["player", "player1@dlang.test", "/player/home"], ["derrick", "derrick@dlang.test", "/coach"]]) {
  const ctx = await b.newContext({ ...devices["iPhone 13"], deviceScaleFactor: 1 }); await ctx.addCookies([{ name: "locale", value: "fr", url: L }]);
  const page = await ctx.newPage(); await login(page, email); await page.goto(L + home); await page.waitForLoadState("networkidle").catch(() => {});
  const r = await page.evaluate(() => { const fixed = [...document.querySelectorAll("nav")].filter((n) => { const p = n.closest(".fixed") || n; return getComputedStyle(p).position === "fixed" && p.getBoundingClientRect().bottom >= window.innerHeight - 2; });
    const bar = fixed[0]; return { bottom: bar ? [...bar.querySelectorAll("a,button")].map((a) => a.innerText.trim().replace(/\n/g, " ") + " -> " + (a.getAttribute("href") || "(button)")) : null,
      header: [...document.querySelectorAll("header a, header button")].map((a) => (a.innerText.trim() || a.getAttribute("aria-label") || "").slice(0, 30)) }; });
  // open "More" sheet if present
  const more = page.getByRole("button", { name: /^(Plus|More)/ }).last();
  if (await more.isVisible().catch(() => false)) { await more.click(); await page.waitForTimeout(400); r.more = await page.locator('[role=dialog] a').evaluateAll((as) => as.map((a) => a.innerText.trim().replace(/\n/g, " ") + " -> " + a.getAttribute("href"))); await page.screenshot({ path: `${SHOTS}/${role}-more-sheet.png` }); }
  // admin on phone: hamburger
  if (role === "admin") { const m = page.locator("header button").first(); await m.click().catch(() => {}); await page.waitForTimeout(400); r.drawerLinks = await page.locator('[role=dialog] a').count(); await page.screenshot({ path: `${SHOTS}/admin-mobile-drawer.png` }); }
  out[role] = r; await ctx.close();
}
await b.close();
fs.writeFileSync("/tmp/claude-0/s/967011967647/scratchpad/audit/ux/nav.json", JSON.stringify(out, null, 1));
console.log(JSON.stringify(out, null, 1).slice(0, 9000));
