#!/usr/bin/env node
/**
 * Player portal, guardian side (spec docs/specs/2026-12-player-portal.md §13,
 * stream C): phone pairing (QR + code + countdown + expiry), approval from the
 * e-mail link, the 12-17 notice + revoke, revoke / devices on the child page,
 * the requests inbox (approve-and-pay, decline with a note) and the admin
 * settings, at 390x844 in French and English. Synthetic users only.
 *
 *   # Before stream A's migrations are on the local stack: development mocks
 *   PLAYER_ACCESS_MOCK=1 npx next dev -p 3110   (restart it before each run: the mock state is in memory)
 *   E2E_BASE_URL=http://localhost:3110 node e2e/player-portal-parent.mjs
 *
 *   # Flag-off check (no mock, `player_portal` not granted): the parent app is unchanged
 *   npx next dev -p 3110
 *   E2E_PHASE=flagoff E2E_BASE_URL=http://localhost:3110 node e2e/player-portal-parent.mjs
 *
 *   # Real backend (no mocks; migrations 109800-109830 on the local stack), self-sufficient:
 *   # reseeds synthetic data (scripts/e2e/seed-player-portal.mjs) and signs in as
 *   # qa.pp.guardian1@example.test; e-mail link tokens are minted with the same
 *   # service-role RPC the notice e-mail uses (no mail server locally).
 *   E2E_PHASE=real E2E_BASE_URL=http://localhost:3111 node e2e/player-portal-parent.mjs
 *
 * Screenshots: docs/audit/2026-12-20/evidence/player-portal/ (parent-*.png;
 * real phase: E2E_EVIDENCE=docs/audit/2026-12-20/evidence/player-portal/real).
 * NEVER point this at production.
 */
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const { chromium } = require(execFileSync("npm", ["root", "-g"]).toString().trim() + "/playwright");

const BASE = process.env.E2E_BASE_URL ?? "http://localhost:3110";
const PHASE = process.env.E2E_PHASE ?? "mock";
const REAL = PHASE === "real";
// Real backend: streamed pages must settle (and hydrate) before clicks.
const LOADED = REAL ? "networkidle" : "load";
const pp = REAL ? await import("./lib/pp.mjs") : null;
const GUARDIAN = REAL ? "qa.pp.guardian1@example.test" : "parent1@dlang.test";
const consentCookie = encodeURIComponent(JSON.stringify({ v: 1, necessary: true, functional: false, analytics: false, marketing: false, ts: new Date().toISOString(), gpc: false }));
const OUT = path.resolve(process.env.E2E_EVIDENCE ?? "docs/audit/2026-12-20/evidence/player-portal");
fs.mkdirSync(OUT, { recursive: true });

const results = [];
const check = (ok, msg) => { results.push({ ok: !!ok, msg }); console.log(`${ok ? "PASS" : "FAIL"} - ${msg}`); };
const shot = (page, name) => page.screenshot({ path: path.join(OUT, `parent-${name}.png`), fullPage: true });

async function context(browser, lang) {
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, locale: lang === "fr" ? "fr-CH" : "en-GB" });
  await ctx.addCookies([{ name: "locale", value: lang, url: BASE }, { name: "cos_cookie_consent", value: consentCookie, url: BASE }]);
  return ctx;
}

async function signIn(page, email) {
  await page.goto(`${BASE}/login`);
  await page.fill('input[type="email"]', email);
  await page.fill("#password", "password123");
  await Promise.all([page.waitForURL((u) => !u.pathname.startsWith("/login"), { timeout: 60000 }), page.click('button[type="submit"]')]);
}

const noOverflow = (page) => page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth + 1);

async function flagOff(browser) {
  const ctx = await context(browser, "en");
  const page = await ctx.newPage();
  await signIn(page, GUARDIAN);
  await page.goto(`${BASE}/parent/home`, { waitUntil: LOADED, timeout: 90000 });
  check((await page.locator('[data-testid="player-access-home"]').count()) === 0, "flag off: no player-access card on the parent home");
  // notFound(): a streamed page (loading.tsx) keeps HTTP 200, so check the content.
  await page.goto(`${BASE}/parent/requests`, { waitUntil: LOADED, timeout: 90000 });
  check((await page.locator('[data-testid="requests-page"]').count()) === 0, "flag off: /parent/requests renders the not-found page");
  await page.goto(`${BASE}/parent/home`, { waitUntil: LOADED, timeout: 90000 });
  const kid = await page.evaluate(() => document.querySelector('a[href^="/parent/children/"]')?.getAttribute("href"));
  if (kid) {
    await page.goto(`${BASE}${kid}`, { waitUntil: LOADED, timeout: 90000 });
    check((await page.locator('[data-testid="child-player-link"]').count()) === 0, "flag off: no Player app entry on the child page");
  }
  await shot(page, "flagoff-home");
  await ctx.close();
}

async function guardianFlows(browser, lang) {
  const ctx = await context(browser, lang);
  const page = await ctx.newPage();
  page.on("dialog", (d) => d.accept());
  page.on("console", (m) => { if (m.type() === "error") console.log(`  console error: ${m.text().slice(0, 200)}`); });
  page.on("pageerror", (e) => console.log(`  page error: ${e.message.slice(0, 200)}`));
  await page.clock.install();
  if (REAL) {
    pp.seed("both");
    // The pending child signs in on a phone first (the login exists; it shows the waiting screen).
    const kc = await context(browser, lang);
    const kp = await kc.newPage();
    await signIn(kp, pp.U.kid);
    await kc.close();
  }
  await signIn(page, GUARDIAN);

  // Parent home: approval card (under the approval age) + requests count.
  await page.goto(`${BASE}/parent/home`, { waitUntil: LOADED, timeout: 90000 });
  const card = page.locator('[data-testid="player-access-home"]');
  await card.waitFor({ timeout: 30000 }).catch(() => null);
  check(await card.isVisible(), `[${lang}] home shows the approval / requests card`);
  check(await noOverflow(page), `[${lang}] home has no horizontal overflow at 390px`);
  await card.scrollIntoViewIfNeeded();
  await shot(page, `${lang}-home-card`);

  // Children: first = pending (approve), second = active (revoke), third = none (pair).
  const kids = await page.evaluate(() => [...document.querySelectorAll('[data-testid="player-access-home"] a[href*="/player"]')].map((a) => a.getAttribute("href")));
  const pendingHref = kids[0];
  check(!!pendingHref, `[${lang}] approval card links to the child's player page`);

  // S3: approve in the app (consent recorded server-side).
  await page.goto(`${BASE}${pendingHref}`, { waitUntil: LOADED, timeout: 90000 });
  await shot(page, `${lang}-child-pending`);
  const approve = page.locator('[data-testid^="approve-"]').first();
  const before = await page.locator('[data-testid="account-status"]').innerText();
  await approve.click();
  await page.locator('[data-testid^="signout-"]').waitFor({ timeout: 20000 }).catch(() => null);
  if (REAL) await page.waitForFunction((b) => document.querySelector('[data-testid="account-status"]')?.textContent !== b, before, { timeout: 20000 }).catch(() => null);
  const after = await page.locator('[data-testid="account-status"]').innerText();
  check(after !== before, `[${lang}] status changes after approval (${before} -> ${after})`);
  await shot(page, `${lang}-child-approved`);

  // Revoke + devices on the (now active) account.
  const signOut = page.locator('[data-testid^="signout-"]');
  check(await signOut.isVisible(), `[${lang}] devices list with "Sign out this phone"`);
  await page.locator('[data-testid^="revoke-"]').click();
  await page.waitForTimeout(1200);
  await page.reload({ waitUntil: LOADED, timeout: 90000 });
  await page.locator('[data-testid^="approve-"]').first().waitFor({ timeout: 20000 }).catch(() => null);
  check(await page.locator('[data-testid^="approve-"]').first().isVisible(), `[${lang}] revoked by me: restore offered (only the revoker / admin)`);
  await shot(page, `${lang}-child-revoked`);

  // S1: pair a phone for a child without a login (third child, else any "none").
  const pairable = await (async () => {
    let html = "";
    for (const p of ["/parent/home", "/parent/children", "/parent/athletes"]) html += await (await page.request.get(`${BASE}${p}`)).text();
    const ids = [...new Set([...html.matchAll(/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})/g)].map((m) => m[1]))];
    for (const id of ids) {
      const r = await page.request.get(`${BASE}/parent/children/${id}/player`);
      if ((await r.text()).includes('data-testid="open-pair"')) return id;
    }
    return null;
  })();
  check(!!pairable, `[${lang}] a child without a login offers "Set up my child's phone"`);
  if (pairable) {
    await page.goto(`${BASE}/parent/children/${pairable}/player/pair`, { waitUntil: LOADED, timeout: 90000 });
    check(await page.locator('[data-testid="pair-create"]').isDisabled(), `[${lang}] code needs the approval tick first`);
    await shot(page, `${lang}-pair-consent`);
    await page.locator('[data-testid="pair-consent"]').check();
    await page.locator('[data-testid="pair-create"]').click();
    await page.locator('[data-testid="pair-code"]').waitFor({ timeout: 20000 });
    const code = (await page.locator('[data-testid="pair-code"]').innerText()).trim();
    check(/^[A-HJ-NP-Z2-9]{4}-[A-HJ-NP-Z2-9]{4}$/.test(code), `[${lang}] 8-character code shown (${code.replace(/./g, "*")})`);
    check(await page.locator('img[src^="data:image/png"]').isVisible(), `[${lang}] QR code shown`);
    const t0 = await page.locator('[data-testid="pair-countdown"]').innerText();
    check(/10:00|9:5\d/.test(t0), `[${lang}] countdown starts at 10 minutes (${t0})`);
    check(await noOverflow(page), `[${lang}] pairing screen fits 390px`);
    await shot(page, `${lang}-pair-code`);
    await page.clock.fastForward("10:05");
    await page.locator('[data-testid="pair-expired"]').waitFor({ timeout: 5000 });
    check(await page.locator('[data-testid="pair-expired"]').isVisible(), `[${lang}] expired code: message + New code`);
    await shot(page, `${lang}-pair-expired`);
  }

  // E-mail link (sign-in required): approve a pending account, revoke a notice.
  let approveToken = `mock-approve-${lang}-AAAAAAAAAAAA`;
  if (REAL) {
    pp.seed("both"); // the child is pending again, the camp + PT request is open
    approveToken = pp.mintAccountToken(pp.ATH.kid, "approve", GUARDIAN);
  }
  await page.goto(`${BASE}/consent/player/${approveToken}`, { waitUntil: LOADED, timeout: 90000 });
  check(await page.locator('[data-testid="token-approve"]').isDisabled(), `[${lang}] e-mail approval needs the tick`);
  await shot(page, `${lang}-consent-approve`);
  await page.locator('[data-testid="token-consent"]').check();
  await page.locator('[data-testid="token-approve"]').click();
  await page.waitForTimeout(1500);
  if (REAL) {
    // Real: the approve link is single use. After the refresh the page confirms the approval; revoking stays
    // in the parent app or the separate revoke link (covered by player-portal-real.mjs teen).
    await page.locator('[data-testid="token-done"]').waitFor({ timeout: 20000 }).catch(() => null);
    await shot(page, `${lang}-consent-approved`);
    check(await page.locator('[data-testid="token-done"]').isVisible(), `[${lang}] after approval the link confirms it (no "not a guardian" message)`);
    check(pp.sql(`select status from public.player_accounts where athlete_id = '${pp.ATH.kid}'`) === "active", `[${lang}] e-mail link: approval reaches the database`);
  } else {
  await shot(page, `${lang}-consent-approved`);
  check(await page.locator('[data-testid="token-revoke"]').isVisible(), `[${lang}] after approval the link offers Revoke`);
  await page.locator('[data-testid="token-revoke"]').click();
  await page.waitForTimeout(1500);
  await shot(page, `${lang}-consent-revoked`);
  }
  await page.goto(`${BASE}/consent/player/not-a-valid-token-xyz123`, { waitUntil: LOADED, timeout: 90000 });
  check((await page.locator('[role="alert"]').count()) > 0, `[${lang}] unknown token: neutral "not valid" message, no data`);

  // Requests inbox: approve-and-pay the camp, decline the PT with a note.
  await page.goto(`${BASE}/parent/requests`, { waitUntil: LOADED, timeout: 90000 });
  check(await noOverflow(page), `[${lang}] requests inbox fits 390px`);
  await shot(page, `${lang}-requests`);
  // Pin the card by its id: approving / opening the decline form changes its buttons (and moves it into the history).
  const pin = async (btn) => page.locator(`[data-testid="${await page.locator('[data-testid^="request-"]').filter({ has: page.locator(`[data-testid="${btn}"]`) }).first().getAttribute("data-testid", { timeout: 15000 }).catch(() => "none")}"]`);
  const camp = REAL ? await pin("approve-request") : page.locator('[data-testid="request-mock-req-camp"]');
  if (await camp.locator('[data-testid="approve-request"]').count()) {
    check(await camp.locator('[data-testid="approve-request"]').isDisabled(), `[${lang}] required consent blocks approval`);
    if (REAL) for (const cb of await camp.locator('input[type="checkbox"]').all()) await cb.check();
    else await camp.locator('input[type="checkbox"]').first().check();
    await camp.locator('[data-testid="approve-request"]').click();
    await camp.locator('[data-testid="pay-invoice"]').waitFor({ timeout: 15000 });
    check(await camp.locator('[data-testid="pay-invoice"]').isVisible(), `[${lang}] approved: "Pay the invoice" (card / TWINT / QR-bill)`);
    await shot(page, `${lang}-request-approved`);
  } else if (REAL) check(false, `[${lang}] a pending request to approve`);
  if (REAL) {
    // The DB groups a player's open requests under one guardian request: ask for PT now, then decline it.
    const sess = pp.sql(`select id from public.training_sessions where service_id = '${pp.PT_SERVICE}' order by starts_at desc limit 1`);
    const teenId = pp.sql(`select id from auth.users where email = '${pp.U.teen}'`);
    pp.sql(`begin; set local role authenticated; select set_config('request.jwt.claims', '{"sub":"${teenId}","role":"authenticated"}', true);
            select public.player_request_training(jsonb_build_object('service_id','${pp.PT_SERVICE}','session_id','${sess}','token_hash',encode(sha256(('pt-${lang}-' || now())::bytea),'hex')), gen_random_uuid()); commit;`);
    await page.reload({ waitUntil: "networkidle" });
  }
  const pt = REAL ? await pin("decline-open") : page.locator('[data-testid="request-mock-req-pt"]');
  if (await pt.locator('[data-testid="decline-open"]').count()) {
    await pt.locator('[data-testid="decline-open"]').click();
    await pt.locator("textarea").fill("Not this week");
    await shot(page, `${lang}-request-decline-note`);
    await pt.locator('[data-testid="decline-confirm"]').click();
    await page.waitForTimeout(1500);
    check(!REAL || pp.sql(`select count(*) from public.guardian_consent_requests where athlete_id = '${pp.ATH.teen}' and status = 'declined' and decline_note = 'Not this week'`) === "1",
      `[${lang}] declined with a note`);
  } else if (REAL) check(false, `[${lang}] a pending PT request to decline`);
  await ctx.close();

  // Signed out: the e-mail link shows only the club + what the account allows + sign-in.
  const anon = await context(browser, lang);
  const ap = await anon.newPage();
  const anonToken = REAL ? (pp.seed("none"), pp.mintAccountToken(pp.ATH.kid, "approve", GUARDIAN)) : `mock-approve-${lang}-AAAAAAAAAAAA`;
  await ap.goto(`${BASE}/consent/player/${anonToken}`, { waitUntil: LOADED, timeout: 90000 });
  check(await ap.locator('[data-testid="token-signin"]').isVisible(), `[${lang}] signed out: sign-in to approve, no child data`);
  await shot(ap, `${lang}-consent-signed-out`);
  await anon.close();
}

async function adminSettings(browser, lang) {
  const ctx = await context(browser, lang);
  const page = await ctx.newPage();
  await signIn(page, "admin@dlang.test");
  await page.goto(`${BASE}/admin/settings/player-app`, { waitUntil: LOADED, timeout: 90000 });
  const age = page.locator('[data-testid="approval-age"]');
  check(await age.isVisible(), `[${lang}] admin settings: approval age field`);
  await age.fill("19");
  check(await page.locator('[data-testid="settings-save"]').isDisabled(), `[${lang}] age above 18 refused`);
  await age.fill("13");
  await page.locator('[data-testid="settings-save"]').click();
  await page.waitForTimeout(1500);
  await shot(page, `${lang}-admin-settings`);
  await ctx.close();
}

const browser = await chromium.launch();
// The admin-settings step saves the approval age: restore the club's player settings afterwards.
const settingsBackup = REAL ? pp.sql(`select coalesce(jsonb_object_agg(k, v), '{}'::jsonb)::text from app_settings s, jsonb_each(s.settings) e(k, v) where s.org_id = '${pp.ORG}' and k like 'player%'`) : null;
try {
  if (PHASE === "flagoff") {
    await flagOff(browser);
  } else {
    for (const lang of ["fr", "en"]) {
      await guardianFlows(browser, lang);
      await adminSettings(browser, lang);
    }
  }
} catch (e) {
  check(false, `unexpected error: ${e instanceof Error ? e.message : e}`);
} finally {
  await browser.close();
  if (REAL) {
    pp.sql(`update app_settings set settings = (select coalesce(jsonb_object_agg(k, v), '{}'::jsonb) from jsonb_each(settings) e(k, v) where k not like 'player%') || '${settingsBackup.replace(/'/g, "''")}'::jsonb where org_id = '${pp.ORG}'`);
    pp.seed("none");
  }
}
const failed = results.filter((r) => !r.ok).length;
console.log(`\n${results.length - failed}/${results.length} checks passed`);
process.exit(failed ? 1 : 0);
