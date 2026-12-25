#!/usr/bin/env node
/**
 * Player portal: admin-assisted set-up and approval (migration
 * 20250420109860; founder request 2026-12-22). As admin@dlang.test, at
 * desktop (1280x900) and 390x844, in English and French:
 *   1. the follow-up list (Admin > Settings > Player app) shows the pending
 *      player and filters by name;
 *   2. a player WITHOUT a login: the "Player app" panel offers the set-up
 *      (invite the child's e-mail, pairing code + QR that gives no approval);
 *   3. a PENDING player: the assisted form lists only that athlete's guardians,
 *      refuses a future date, needs the confirmation tick; the last pass
 *      submits it and the panel shows Active + the assisted record.
 * Synthetic users only. NEVER point this at production.
 *
 * Needs a stack with the migrations up to 109860 and the player portal on for
 * the club (feature + club switch). Example (throwaway copy of the local stack):
 *   NEXT_PUBLIC_SUPABASE_URL=http://127.0.0.1:54421 npx next dev -p 3113
 *   E2E_BASE_URL=http://127.0.0.1:3113 node e2e/player-admin-assisted.mjs
 * The assisted approval is submitted once (last pass); re-run on a fresh copy.
 *
 * Env: E2E_SETUP_ATHLETE (no login yet), E2E_ASSIST_ATHLETE (pending account),
 *      E2E_ASSIST_SEARCH (its last name, for the list filter), E2E_SUBMIT=0 to skip the submit.
 * Screenshots: docs/audit/2026-12-20/evidence/player-portal/admin-assisted-*.png
 */
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const { chromium } = require(execFileSync("npm", ["root", "-g"]).toString().trim() + "/playwright");

const BASE = process.env.E2E_BASE_URL ?? "http://127.0.0.1:3113";
const SETUP = process.env.E2E_SETUP_ATHLETE ?? "ee000000-0000-4000-8000-0000000000a2";
const ASSIST = process.env.E2E_ASSIST_ATHLETE ?? "c0a0e2e0-0000-4000-8000-0000000000a1";
const SEARCH = process.env.E2E_ASSIST_SEARCH ?? "Qakid";
const SUBMIT = process.env.E2E_SUBMIT !== "0";
const OUT = path.resolve(process.env.E2E_EVIDENCE ?? "docs/audit/2026-12-20/evidence/player-portal");
fs.mkdirSync(OUT, { recursive: true });

const results = [];
const check = (ok, msg) => { results.push({ ok: !!ok, msg }); console.log(`${ok ? "PASS" : "FAIL"} - ${msg}`); };
const shot = (page, name) => {
  // The panel only on athlete pages (the full profile page is long); the whole page elsewhere.
  const panel = page.locator('[data-testid="admin-player-app"]');
  const file = path.join(OUT, `admin-assisted-${name}.png`);
  return panel.count().then((n) => (n ? panel.screenshot({ path: file }) : page.screenshot({ path: file, fullPage: true })));
};
const noOverflow = (page) => page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth + 1);

const VIEWPORTS = {
  desktop: { viewport: { width: 1280, height: 900 } },
  mobile: { viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true },
};
const TEXT = {
  en: { title: "Player app", none: "No login", pending: "Waiting for a guardian", active: "Active", assist: "Confirm approval on behalf of a guardian",
        revoked: "Turned off", restore: "Restore access on behalf of a guardian",
        future: "The date cannot be in the future.", showCode: "Show a pairing code", list: "Player logins to follow up", done: "Recorded." },
  fr: { title: "App joueur", none: "Pas d'accès", pending: "En attente d'un responsable", active: "Actif", assist: "Confirmer l'accord au nom d'un responsable",
        revoked: "Désactivé", restore: "Réactiver l'accès au nom d'un responsable",
        future: "La date ne peut pas être dans le futur.", showCode: "Afficher un code d'appairage", list: "Accès joueurs à suivre", done: "Enregistré." },
};

async function signIn(page) {
  await page.goto(`${BASE}/login`, { waitUntil: "load", timeout: 90000 });
  await page.fill('input[type="email"]', "admin@dlang.test");
  await page.fill("#password", "password123");
  await Promise.all([page.waitForURL((u) => !u.pathname.startsWith("/login"), { timeout: 90000 }), page.click('button[type="submit"]')]);
}

const plusDays = (n) => { const d = new Date(Date.now() + n * 86400000); return d.toISOString().slice(0, 10); };

async function pass(browser, vp, lang, last) {
  const L = TEXT[lang];
  const tag = `${vp}-${lang}`;
  const ctx = await browser.newContext({ ...VIEWPORTS[vp], locale: lang === "fr" ? "fr-CH" : "en-GB" });
  await ctx.addCookies([{ name: "locale", value: lang, url: BASE }]);
  const page = await ctx.newPage();
  page.on("dialog", (d) => d.accept());
  page.on("pageerror", (e) => console.log(`  page error: ${e.message.slice(0, 200)}`));
  await signIn(page);

  // 1. Follow-up list
  await page.goto(`${BASE}/admin/settings/player-app`, { waitUntil: "load", timeout: 90000 });
  check(await page.locator('[data-testid="player-accounts-link"]').isVisible(), `${tag}: settings links the follow-up list`);
  await page.goto(`${BASE}/admin/settings/player-app/accounts?status=all&q=${encodeURIComponent(SEARCH)}`, { waitUntil: "load", timeout: 90000 });
  check((await page.locator("h2").filter({ hasText: L.list }).count()) > 0, `${tag}: follow-up list title (${lang})`);
  check((await page.locator(`[data-testid="player-accounts-rows"] a[href="/admin/athletes/${ASSIST}"]`).count()) > 0, `${tag}: list filtered by name shows the player`);
  check(await noOverflow(page), `${tag}: list has no horizontal overflow`);
  await shot(page, `${tag}-list`);
  await page.goto(`${BASE}/admin/settings/player-app/accounts?q=zz-nobody-zz`, { waitUntil: "load", timeout: 90000 });
  check((await page.locator('[data-testid="player-accounts-rows"]').count()) === 0, `${tag}: a filter with no match shows the empty state`);

  // 2. No login: set-up
  await page.goto(`${BASE}/admin/athletes/${SETUP}`, { waitUntil: "networkidle", timeout: 90000 });
  const panel = page.locator('[data-testid="admin-player-app"]');
  check(await panel.isVisible(), `${tag}: Player app panel on the athlete page`);
  check((await panel.locator("text=" + L.title).count()) > 0, `${tag}: panel title in ${lang}`);
  check((await page.locator('[data-testid="admin-player-status"]').innerText()).includes(L.none), `${tag}: status "${L.none}"`);
  check(await page.locator('[data-testid="admin-player-setup"]').isVisible(), `${tag}: set-up offered`);
  check((await page.locator('[data-testid="admin-player-assist"]').count()) === 0, `${tag}: no assisted form without a login`);
  await page.locator('[data-testid="admin-player-invite"] summary').click();
  check(await page.locator('[data-testid="admin-invite-email"]').isVisible(), `${tag}: invite form (child's e-mail)`);
  await page.locator('[data-testid="admin-player-pair"] summary').click();
  check((await page.locator('[data-testid="pair-consent"]').count()) === 0, `${tag}: admin pairing has no guardian consent tick`);
  const create = page.locator('[data-testid="pair-create"]');
  check((await create.innerText()).includes(L.showCode), `${tag}: "${L.showCode}" button`);
  if (vp === "desktop" || last) {
    await create.click();
    const pairAlert = '[data-testid="admin-player-pair"] [role="alert"]';
    await page.locator(`[data-testid="pair-code"], ${pairAlert}`).first().waitFor({ timeout: 30000 });
    const code = (await page.locator('[data-testid="pair-code"]').count()) ? await page.locator('[data-testid="pair-code"]').innerText() : "";
    const err = code ? "" : await page.locator(pairAlert).first().innerText();
    check(/^[A-Z2-9]{4}-[A-Z2-9]{4}$/.test(code) || /Too many|Trop de/.test(err) /* 5 codes per admin per hour */, `${tag}: pairing code shown (${code || err})`);
    if (code) {
      check((await page.locator('[data-testid="pair-code-panel"] img').count()) === 1, `${tag}: QR shown`);
      check((await page.locator('[data-testid="pair-countdown"]').innerText()).match(/\d+:\d\d/), `${tag}: 10-minute countdown`);
    }
  }
  check(await noOverflow(page), `${tag}: athlete page (set-up) has no horizontal overflow`);
  await shot(page, `${tag}-setup`);

  // 3. Pending: assisted form
  await page.goto(`${BASE}/admin/athletes/${ASSIST}`, { waitUntil: "networkidle", timeout: 90000 });
  const status = await page.locator('[data-testid="admin-player-status"]').innerText();
  const form = page.locator('[data-testid="assisted-form"]');
  if (await form.count()) {
    check(status.includes(L.pending), `${tag}: status "${L.pending}"`);
    check((await page.locator('[data-testid="admin-player-assist"] summary').innerText()).includes(L.assist), `${tag}: assisted form title in ${lang}`);
    const options = await page.locator('[data-testid="assisted-guardian"] option').allInnerTexts();
    check(options.length >= 2 && options.every((o) => !o.includes("@")), `${tag}: guardian picker lists this athlete's guardians (${options.length - 1}), names only`);
    check(await page.locator('[data-testid="assisted-submit"]').isDisabled(), `${tag}: submit disabled until guardian + tick`);
    await page.fill('[data-testid="assisted-date"]', plusDays(3));
    check((await form.locator("text=" + L.future).count()) > 0, `${tag}: a future date is refused`);
    await page.fill('[data-testid="assisted-date"]', plusDays(0));
    await page.selectOption('[data-testid="assisted-guardian"]', { index: 1 });
    await page.locator('[data-testid="assisted-channel-phone"]').check();
    await page.fill('[data-testid="assisted-note"]', "x".repeat(320));
    check((await page.locator('[data-testid="assisted-note"]').inputValue()).length === 300, `${tag}: note capped at 300 characters`);
    await page.fill('[data-testid="assisted-note"]', "Called back after training");
    check(await page.locator('[data-testid="assisted-submit"]').isDisabled(), `${tag}: still disabled without the confirmation tick`);
    await page.locator('[data-testid="assisted-check"]').check();
    check(await page.locator('[data-testid="assisted-submit"]').isEnabled(), `${tag}: enabled with guardian + tick`);
    check(await noOverflow(page), `${tag}: assisted form has no horizontal overflow`);
    await shot(page, `${tag}-assist`);
    if (last && SUBMIT) {
      await page.locator('[data-testid="assisted-submit"]').click();
      await page.waitForFunction(() => (document.querySelector('[data-testid="assisted-status"]')?.textContent ?? "").length > 0, null, { timeout: 30000 });
      const msg = await page.locator('[data-testid="assisted-status"]').innerText();
      check(msg.startsWith(L.done), `${tag}: assisted approval recorded (${msg.slice(0, 80)})`);
      await page.reload({ waitUntil: "load" });
      check((await page.locator('[data-testid="admin-player-status"]').innerText()).includes(L.active), `${tag}: status now "${L.active}"`);
      check(await page.locator('[data-testid="admin-player-last-assisted"]').isVisible(), `${tag}: panel shows the assisted record`);
      check((await page.locator('[data-testid="assisted-form"]').count()) === 0, `${tag}: no assisted form once active`);
      await shot(page, `${tag}-active`);
      // Restore (QA finding C): pause access from the panel, then restore with the assisted form.
      await page.locator('[data-testid="admin-player-pause"] summary').click();
      await page.locator(`[data-testid="revoke-${ASSIST}"]`).click();
      await page.waitForTimeout(1500);
      await page.reload({ waitUntil: "networkidle" });
      check((await page.locator('[data-testid="admin-player-status"]').innerText()).includes(L.revoked), `${tag}: paused -> "${L.revoked}"`);
      check((await page.locator('[data-testid="admin-player-assist"] summary').innerText()).includes(L.restore), `${tag}: restore form offered for the turned-off account`);
      await shot(page, `${tag}-restore`);
      await page.selectOption('[data-testid="assisted-guardian"]', { index: 1 });
      await page.locator('[data-testid="assisted-channel-in_person"]').check();
      await page.locator('[data-testid="assisted-check"]').check();
      await page.locator('[data-testid="assisted-submit"]').click();
      await page.waitForFunction(() => (document.querySelector('[data-testid="assisted-status"]')?.textContent ?? "").length > 0, null, { timeout: 30000 });
      check((await page.locator('[data-testid="assisted-status"]').innerText()).startsWith(L.done), `${tag}: restore recorded`);
      await page.reload({ waitUntil: "networkidle" });
      check((await page.locator('[data-testid="admin-player-status"]').innerText()).includes(L.active), `${tag}: restored -> "${L.active}"`);
    }
  } else {
    // Already approved by an earlier run: the record is shown instead.
    check(status.includes(L.active) && (await page.locator('[data-testid="admin-player-last-assisted"]').count()) > 0,
          `${tag}: account already active with its assisted record (earlier run)`);
    await shot(page, `${tag}-active`);
  }
  await ctx.close();
}

const browser = await chromium.launch();
try {
  const runs = [["desktop", "en"], ["mobile", "en"], ["desktop", "fr"], ["mobile", "fr"]];
  for (let i = 0; i < runs.length; i++) await pass(browser, runs[i][0], runs[i][1], i === runs.length - 1);
} finally {
  await browser.close();
}
const failed = results.filter((r) => !r.ok);
fs.writeFileSync(path.join(OUT, "admin-assisted-results.json"), JSON.stringify({ base: BASE, passed: results.length - failed.length, failed: failed.length, results }, null, 2));
console.log(`\n${results.length - failed.length} passed, ${failed.length} failed`);
process.exit(failed.length ? 1 : 0);
