// Copy of the coordinator's regression check (scratchpad e2e/), BASE from E2E_BASE_URL. Synthetic data only.
import { createRequire } from "module"; const require = createRequire(import.meta.url); const { chromium, devices } = require(require.resolve("playwright", { paths: [process.env.PWROOT] }));
const BASE = process.env.E2E_BASE_URL ?? "http://localhost:3000", OUT = process.env.SHOTS; const R = [];
const log = (ok, w, d = "") => { R.push(ok); console.log(`${ok ? "PASS" : "FAIL"} ${w}${d ? " — " + d : ""}`); };
const b = await chromium.launch();
async function as(email, phone, loc = "en") {
  const ctx = await b.newContext({ ...(phone ? devices["iPhone 13"] : { viewport: { width: 1440, height: 1000 } }), locale: loc === "fr" ? "fr-CH" : "en-GB" });
  await ctx.addCookies([{ name: "locale", value: loc, url: BASE }]);
  const p = await ctx.newPage(); const errs = []; p.on("pageerror", (e) => errs.push(e.message));
  await p.goto(BASE + "/login"); await p.fill("#email", email); await p.fill("#password", "password123"); await p.click('button[type="submit"]');
  await p.waitForURL((u) => !u.pathname.startsWith("/login")).catch(async (e) => { console.log("LOGIN STUCK", email, loc, (await p.locator("form").first().innerText().catch(() => "")).replace(/\s+/g, " ").slice(0, 300)); throw e; });
  await p.getByRole("button", { name: /^(Necessary only|Nécessaires uniquement)$/ }).click({ timeout: 3000 }).catch(() => {});
  return { ctx, p, errs };
}
for (const loc of ["en", "fr"]) {
  let { ctx, p, errs } = await as("parent1@dlang.test", true, loc);
  await p.goto(BASE + "/parent/home"); await p.waitForLoadState("networkidle"); await p.screenshot({ path: `${OUT}/parent-${loc}.png`, fullPage: true });
  log((await p.locator(".player-hero").count()) >= 1, `[${loc}] parent: player hero shown`);
  const hero = p.locator("main");
  const btn = hero.getByRole("button", { name: loc === "fr" ? /^Peut-être$/ : /^Maybe$/ }).first();
  await btn.click(); await p.waitForTimeout(1200);
  log((await btn.getAttribute("aria-pressed")) === "true", `[${loc}] parent: tapping a reply in the glow card saves`);
  log(errs.length === 0, `[${loc}] parent: no page errors`, errs.join(" | ").slice(0, 200));
  await ctx.close();
  ({ ctx, p, errs } = await as("derrick@dlang.test", true, loc));
  await p.goto(BASE + "/coach"); await p.waitForLoadState("domcontentloaded"); await p.locator("main").waitFor(); await p.waitForTimeout(2500); await p.screenshot({ path: `${OUT}/coach-${loc}.png`, fullPage: true });
  log(await p.locator('a[href="/coach/team/weekly"]').first().isVisible(), `[${loc}] coach: schedule practice button`);
  log((await p.locator(".card-hero").count()) === 1, `[${loc}] coach: next session glow card`);
  const heroLink = p.locator(".card-hero a").first(); const href = await heroLink.getAttribute("href");
  await heroLink.click(); await p.waitForURL((u) => u.pathname === href, { timeout: 10000 }).catch(() => {});
  log(new URL(p.url()).pathname === href, `[${loc}] coach: glow card button opens the session`, href + " -> " + p.url());
  log(errs.length === 0, `[${loc}] coach: no page errors`, errs.join(" | ").slice(0, 200));
  await ctx.close();
  ({ ctx, p, errs } = await as("admin@dlang.test", false, loc));
  await p.goto(BASE + "/admin/dashboard"); await p.waitForLoadState("networkidle"); await p.screenshot({ path: `${OUT}/admin-${loc}.png`, fullPage: true });
  const txt = (await p.locator("main").innerText());
  log(/REVENUE|REVENUS|RECETTES|CHIFFRE/i.test(txt) && /UNPAID|IMPAY/i.test(txt), `[${loc}] admin: command centre numbers shown`);
  log((await p.locator("section[aria-labelledby=admin-week] ol > li").count()) === 7, `[${loc}] admin: 7-day strip`);
  for (const h of ["/admin/athletes/new", "/admin/teams", "/admin/sponsorships", "/admin/schedule", "/admin/memberships", "/admin/calendar"]) {
    const r = await p.request.get(BASE + h); log(r.status() === 200, `[${loc}] admin link works ${h}`, String(r.status()));
  }
  log(errs.length === 0, `[${loc}] admin: no page errors`, errs.join(" | ").slice(0, 200));
  // phone admin
  await ctx.close();
  ({ ctx, p, errs } = await as("admin@dlang.test", true, loc));
  await p.goto(BASE + "/admin/dashboard"); await p.waitForLoadState("networkidle"); await p.screenshot({ path: `${OUT}/admin-phone-${loc}.png`, fullPage: true });
  const overflow = await p.evaluate(() => document.documentElement.scrollWidth > window.innerWidth + 1);
  log(!overflow, `[${loc}] admin on phone: no sideways scroll`);
  await ctx.close();
}
await b.close();
console.log(`${R.filter(Boolean).length}/${R.length} passed`);
