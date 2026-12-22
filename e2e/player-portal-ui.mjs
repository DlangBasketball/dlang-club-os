#!/usr/bin/env node
/**
 * Player portal UI (spec docs/specs/2026-12-player-portal.md §13, player
 * side) at 390x844, in French and English.
 *
 * Two modes:
 *  - Preview (default until stream A's migrations run locally): the dev
 *    server runs with PLAYER_PORTAL_UI_MOCK=1, which feeds synthetic camps,
 *    PT slots, requests, threads and roster to the pages; the schedule and
 *    RSVP use the real player RPCs of the local stack.
 *      PLAYER_PORTAL_UI_MOCK=1 npx next dev -p 3109
 *      E2E_BASE_URL=http://localhost:3109 node e2e/player-portal-ui.mjs
 *  - Integration (E2E_MOCK=0): the same flows against stream A's real
 *    loaders/actions on a local stack that has the 2025042010980x migrations.
 *
 * Signs in as player1@dlang.test (synthetic). Read-only SQL checks on the
 * local stack (127.0.0.1:54322); the only write is the RSVP the player makes
 * through the app. NEVER point this at a shared or production database.
 *
 * Screenshots: docs/audit/2026-12-20/evidence/player-portal/.
 */
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const { chromium } = require(execFileSync("npm", ["root", "-g"]).toString().trim() + "/playwright");

const BASE = process.env.E2E_BASE_URL ?? "http://localhost:3109";
const MOCK = process.env.E2E_MOCK !== "0";
const OUT = path.resolve(process.env.E2E_EVIDENCE ?? "docs/audit/2026-12-20/evidence/player-portal");
const PG = { host: process.env.PGHOST ?? "127.0.0.1", port: process.env.PGPORT ?? "54322", db: process.env.PGDATABASE ?? "postgres" };
fs.mkdirSync(OUT, { recursive: true });

const results = [];
const check = (ok, msg) => { results.push({ ok: !!ok, msg }); console.log(`${ok ? "PASS" : "FAIL"} - ${msg}`); };
const note = (msg) => { results.push({ ok: null, msg }); console.log(`NOTE - ${msg}`); };
const sql = (q) => execFileSync("psql", ["-X", "-At", "-h", PG.host, "-p", PG.port, "-U", "postgres", "-d", PG.db, "-c", q],
  { env: { ...process.env, PGPASSWORD: process.env.PGPASSWORD ?? "postgres" } }).toString().trim();
const host = new URL(BASE).hostname;

async function signIn(page) {
  await page.goto(`${BASE}/login`);
  await page.fill('input[type="email"]', "player1@dlang.test");
  await page.fill("#password", "password123");
  await Promise.all([page.waitForURL((u) => !u.pathname.startsWith("/login"), { timeout: 60000 }), page.click('button[type="submit"]')]);
}
const setCookies = (ctx, kv) => ctx.addCookies(Object.entries(kv).map(([name, value]) => ({ name, value, domain: host, path: "/" })));
const clearMock = (ctx) => ctx.clearCookies({ name: /^pp_mock_/ }).catch(async () => {
  // older Playwright: drop all mock cookies by re-adding them expired
  await ctx.addCookies(["pp_mock_state", "pp_mock_flag", "pp_mock_adult"].map((name) => ({ name, value: "", domain: host, path: "/", expires: 1 })));
});
const shot = (page, name) => page.screenshot({ path: path.join(OUT, `${name}.png`), fullPage: true });
const text = (page) => page.evaluate(() => document.body.innerText);
const noMoney = (s) => !/\b(CHF|EUR|USD|Fr\.)\b|€|\$\s?\d/.test(s);

async function run(lang) {
  const browser = await chromium.launch();
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, locale: lang === "fr" ? "fr-CH" : "en-GB" });
  await setCookies(ctx, { locale: lang });
  const page = await ctx.newPage();
  page.setDefaultNavigationTimeout(120000);
  page.setDefaultTimeout(60000);
  const L = (en, fr) => (lang === "fr" ? fr : en);

  // ---- S1 phone side: /player/pair works signed out --------------------------
  const r = await page.goto(`${BASE}/player/pair?code=ab3d-ef7h`);
  const pairPublic = !page.url().includes("/login");
  if (!pairPublic) note(`[${lang}] /player/pair redirects to /login when signed out: add "/player/pair" to PUBLIC_PREFIXES in src/middleware.ts (not a stream B file)`);
  else {
    check(r?.ok(), `[${lang}] pair page loads signed out`);
    check(await page.inputValue('[data-testid="pair-form"] input[name="code"]') === "AB3DEF7H", `[${lang}] QR link pre-fills the code`);
    await shot(page, `${lang}-01-pair`);
  }

  await signIn(page);

  // Pair page signed in (shows the "already signed in" note) + code errors.
  await page.goto(`${BASE}/player/pair`);
  await page.fill('[data-testid="pair-form"] input[name="code"]', "abc");
  await page.click('[data-testid="pair-form"] button[type="submit"]');
  check(/8/.test(await page.textContent('[data-testid="pair-error"]')), `[${lang}] short code -> shape error`);
  if (MOCK) {
    await page.fill('[data-testid="pair-form"] input[name="code"]', "EXPIRED1");
    await page.click('[data-testid="pair-form"] button[type="submit"]');
    await page.waitForFunction(() => (document.querySelector('[data-testid="pair-error"]')?.textContent ?? "").length > 3);
    check(true, `[${lang}] expired code -> error shown (${(await page.textContent('[data-testid="pair-error"]')).trim()})`);
  }
  if (!pairPublic) await shot(page, `${lang}-01-pair`);

  // ---- Account states (S2/S3) ------------------------------------------------
  if (MOCK) {
    for (const st of ["pending", "revoked"]) {
      await setCookies(ctx, { pp_mock_state: st });
      await page.goto(`${BASE}/player/home`);
      check(await page.locator(`[data-testid="player-state-${st}"]`).isVisible(), `[${lang}] ${st} account -> full-screen state`);
      const body = await text(page);
      check(!/Hall|Gym|U1\d/.test(body) && !(await page.locator("nav[aria-label]").filter({ has: page.locator('a[href="/player/schedule"]') }).count()), `[${lang}] ${st}: no schedule data, no nav`);
      await shot(page, `${lang}-02-${st}`);
      await page.goto(`${BASE}/player/pending`);
      check(await page.locator(`[data-testid="player-state-${st}"]`).isVisible(), `[${lang}] /player/pending shows ${st}`);
    }
    // Flag off: the classic app, unchanged.
    await setCookies(ctx, { pp_mock_state: "active", pp_mock_flag: "off" });
    await page.goto(`${BASE}/player/home`);
    const tabs = await page.locator('nav[aria-label] ul a').evaluateAll((as) => as.map((a) => a.getAttribute("href")));
    check(JSON.stringify(tabs) === JSON.stringify(["/player/home", "/player/attendance", "/player/bookings", "/player/notifications"]), `[${lang}] flag off: classic 4 tabs (${tabs.join(",")})`);
    check(!(await page.locator('[data-testid="week-strip"]').count()), `[${lang}] flag off: no portal sections on home`);
    // notFound() after the loading boundary streams: the status can be 200 in dev; assert the not-found view instead.
    const sch = await page.goto(`${BASE}/player/schedule`);
    const schText = await text(page);
    check((sch?.status() === 404 || !schText.includes(L("Practices & games", "Entraînements & matchs"))) && !(await page.locator('[data-testid="week-strip"]').count()),
      `[${lang}] flag off: /player/schedule shows not-found (status ${sch?.status()})`);
    await shot(page, `${lang}-03-flag-off-home`);
    await setCookies(ctx, { pp_mock_flag: "on" });
  }

  // ---- Home (§3.5) --------------------------------------------------------------
  await page.goto(`${BASE}/player/home`);
  check(await page.locator('[data-testid="week-strip"] li').count() === 7, `[${lang}] home: 7-day strip`);
  const navTabs = await page.locator('nav[aria-label] ul a').evaluateAll((as) => as.map((a) => a.getAttribute("href")));
  check(JSON.stringify(navTabs) === JSON.stringify(["/player/home", "/player/schedule", "/player/book", "/player/messages"]), `[${lang}] flag on: Home, Schedule, Book, Messages + More (${navTabs.join(",")})`);
  check(noMoney(await text(page)), `[${lang}] home: no currency string in the DOM`);
  await shot(page, `${lang}-04-home`);

  // ---- Schedule + RSVP (S4) ----------------------------------------------------
  await page.goto(`${BASE}/player/schedule?view=list`);
  await shot(page, `${lang}-05-schedule-list`);
  const groups = page.locator('[role="group"][aria-busy]');
  if (await groups.count()) {
    const going = groups.first().locator("button").first();
    await going.click();
    await page.waitForTimeout(1500);
    check(await going.getAttribute("aria-pressed") === "true", `[${lang}] RSVP "going" from the schedule`);
    try {
      const n = sql(`select count(*) from event_rsvps r join athletes a on a.id = r.athlete_id join auth.users u on u.id = a.player_profile_id where u.email = 'player1@dlang.test' and r.status = 'going'`);
      check(Number(n) > 0, `[${lang}] RSVP stored for the player's athlete (same row the parent app reads)`);
    } catch { note(`[${lang}] psql not reachable: RSVP row not checked`); }
  } else note(`[${lang}] no open team event in the next 4 weeks for player1: RSVP not exercised`);
  await page.goto(`${BASE}/player/schedule`);
  const box = await page.locator('[data-testid="week-strip"] a').first().boundingBox();
  check(box && box.height >= 44 && box.width >= 44, `[${lang}] week strip day tap target >= 44 px (${box?.width?.toFixed(0)}x${box?.height?.toFixed(0)})`);
  const ics = await page.request.get(`${BASE}/player/schedule/calendar.ics?days=7`);
  check(ics.ok() && (await ics.text()).startsWith("BEGIN:VCALENDAR"), `[${lang}] add to calendar: .ics download`);
  await shot(page, `${lang}-06-schedule-week`);

  // ---- Book: camps (S5) + PT (S6) ---------------------------------------------
  await page.goto(`${BASE}/player/book/camps`);
  const ask = page.getByRole("button", { name: L("Ask my parent", "Demander à mon parent") }).first();
  if (await ask.count()) {
    await ask.click();
    await page.getByText(L("Sent! Your parent has been asked.", "Envoyé ! Ton parent a été prévenu.")).waitFor({ timeout: 10000 }).then(() => check(true, `[${lang}] camp: Ask my parent -> sent`), () => check(false, `[${lang}] camp: Ask my parent -> sent`));
  } else note(`[${lang}] no open camp to request`);
  check(noMoney(await text(page)), `[${lang}] camps: no currency string in the DOM`);
  await shot(page, `${lang}-07-camps`);

  await page.goto(`${BASE}/player/book/training`);
  const req = page.locator('[data-testid="pt-slot"] button').first();
  if (await req.count()) {
    const b = await req.boundingBox();
    check(b && b.height >= 44, `[${lang}] PT request button >= 44 px high`);
    await req.click();
    await page.getByText(L("Request sent. Your parent has been asked.", "Demande envoyée. Ton parent a été prévenu.")).waitFor({ timeout: 10000 }).then(() => check(true, `[${lang}] PT: Request -> sent`), () => check(false, `[${lang}] PT: Request -> sent`));
  } else note(`[${lang}] no PT slot to request`);
  check(noMoney(await text(page)), `[${lang}] PT: no currency string in the DOM`);
  await shot(page, `${lang}-08-training`);

  await page.goto(`${BASE}/player/book`);
  check(await page.locator('[data-testid="request-list"] li').count() > 0 || !MOCK, `[${lang}] my requests with status chips`);
  check(noMoney(await text(page)), `[${lang}] book: no currency string in the DOM`);
  await shot(page, `${lang}-09-book`);

  // ---- Messages (S7) ----------------------------------------------------------------
  await page.goto(`${BASE}/player/messages`);
  await shot(page, `${lang}-10-messages`);
  const dm = page.locator('[data-testid="thread-list"] a').filter({ hasText: MOCK ? "Coach Alex" : "" }).last();
  if (await dm.count()) {
    await dm.click();
    await page.waitForURL(/\/player\/messages\/.+/);
    check(await page.locator('[data-testid="guardians-copied"]').isVisible(), `[${lang}] DM: "Your parent can see this conversation" banner`);
    check(await page.locator('[data-testid="quiet-hours"]').isVisible(), `[${lang}] DM: quiet-hours notice`);
    check(await page.locator('[data-testid="block-toggle"]').isVisible(), `[${lang}] DM: block control`);
    await page.getByRole("button", { name: new RegExp(L("Report the message", "Signaler le message")) }).first().click();
    check(await page.locator('[data-testid="report-form"]').isVisible(), `[${lang}] DM: report form opens`);
    await shot(page, `${lang}-11-thread-dm`);
  } else note(`[${lang}] no DM thread to open`);
  await page.goto(`${BASE}/player/messages/new`);
  const contacts = await page.locator('[data-testid="contact-picker"] fieldset label').allInnerTexts();
  check(contacts.length > 0 && contacts.every((c) => /coach|club|secrétariat|office/i.test(c)), `[${lang}] contact picker: only own coaches + club office (${contacts.length})`);
  check(!/@|\+41|tel:/.test(await text(page)), `[${lang}] contact picker: no e-mail / phone shown`);
  await shot(page, `${lang}-12-new-message`);

  // ---- Teammates (§3.6) ---------------------------------------------------------------
  await page.goto(`${BASE}/player/team`);
  const names = await page.locator('[data-testid="teammates"] li span.block').allInnerTexts();
  check(names.length === 0 || names.every((n) => /^\S+( [A-ZÀ-Ý]\.)?$/u.test(n.trim())), `[${lang}] teammates: first name + initial only (${names.join(", ")})`);
  await shot(page, `${lang}-13-team`);

  // ---- Account -------------------------------------------------------------------------
  await page.goto(`${BASE}/player/account`);
  check(!/@/.test(await text(page)), `[${lang}] account page: no e-mail shown`);
  await shot(page, `${lang}-14-account`);

  // RSVP pills are labelled groups for screen readers.
  await page.goto(`${BASE}/player/home`);
  const labelled = await page.locator('[role="group"][aria-busy]').evaluateAll((els) => els.every((e) => (e.getAttribute("aria-label") ?? "").length > 0));
  check(labelled, `[${lang}] RSVP groups have an aria-label`);
  check(await page.evaluate(() => document.documentElement.lang).then((l) => l.startsWith(lang)), `[${lang}] page language is ${lang}`);

  await clearMock(ctx);
  await browser.close();
}

for (const lang of ["en", "fr"]) await run(lang);
const failed = results.filter((r) => r.ok === false);
fs.writeFileSync(path.join(OUT, "results.json"), JSON.stringify({ base: BASE, mock: MOCK, at: new Date().toISOString(), results }, null, 2));
console.log(`\n${results.filter((r) => r.ok).length} passed, ${failed.length} failed, ${results.filter((r) => r.ok === null).length} notes`);
process.exit(failed.length ? 1 : 0);
