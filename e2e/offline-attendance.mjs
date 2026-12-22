#!/usr/bin/env node
/**
 * Offline attendance (roadmap N20) — end-to-end run against a production
 * build (service workers only run there) and a local, seeded backend.
 *
 *   npm run build && npx next start -p 3103
 *   E2E_BASE_URL=http://localhost:3103 E2E_PGDATABASE=<local db> node e2e/offline-attendance.mjs
 *
 * Needs the synthetic fixtures described in
 * docs/audit/2026-12-20/fixes/WAVE2-offline.md (coach derrick@dlang.test and
 * coach2@dlang.test on one team of 12 synthetic players, two sessions today,
 * one tomorrow). DB checks are read-only SELECTs, except the access-removal
 * step, which removes and restores one team_coaches row of the fixture team.
 * NEVER point this at a shared or production database.
 *
 * Screenshots: docs/audit/2026-12-20/evidence/offline-attendance/.
 */
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const { chromium } = require(execFileSync("npm", ["root", "-g"]).toString().trim() + "/playwright");

const BASE = process.env.E2E_BASE_URL ?? "http://localhost:3103";
const SB = process.env.E2E_SUPABASE_URL ?? "http://127.0.0.1:31031";
const ANON = process.env.E2E_ANON_KEY ?? "";
const PGDB = process.env.E2E_PGDATABASE ?? "zzO_e2e";
const OUT = path.resolve(process.env.E2E_EVIDENCE ?? "docs/audit/2026-12-20/evidence/offline-attendance");
fs.mkdirSync(OUT, { recursive: true });

const DERRICK = "00000000-0000-0000-0000-0000000000f3";
const DERRICK_COACH = "00000000-0000-0000-0000-000000000011";
const TEAM = "00000000-0000-0000-0000-00000000e241";
const EV_ONLINE = "00000000-0000-0000-0000-00000000e2e1";
const EV_TOMORROW = "00000000-0000-0000-0000-00000000e2e2";
const EV_OFFLINE = "00000000-0000-0000-0000-00000000e2e3";
const PLAYERS = Array.from({ length: 12 }, (_, i) => `00000000-0000-0000-0000-0000000e23${String(i + 1).padStart(2, "0")}`);

const results = [];
const check = (ok, msg) => { results.push({ ok, msg }); console.log(`${ok ? "PASS" : "FAIL"} — ${msg}`); };
const sql = (q) => execFileSync("psql", ["-X", "-At", "-h", process.env.PGHOST ?? "localhost", "-U", process.env.PGUSER ?? "postgres", "-d", PGDB, "-c", q],
  { env: { ...process.env, PGPASSWORD: process.env.PGPASSWORD ?? "postgres" } }).toString().trim();
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
async function until(fn, ms = 15000, step = 200) {
  const end = Date.now() + ms;
  for (;;) {
    const v = await fn().catch(() => null);
    if (v) return v;
    if (Date.now() > end) return null;
    await sleep(step);
  }
}

async function signIn(page, email) {
  await page.goto(`${BASE}/login`);
  await page.fill('input[type="email"]', email);
  await page.fill("#password", "password123");
  await Promise.all([page.waitForURL((u) => !u.pathname.startsWith("/login"), { timeout: 30000 }), page.click('button[type="submit"]')]);
}

/** Tap one status button in the page and time it to the next painted frame. */
async function tap(page, athleteId, index) {
  return page.evaluate(async ([id, i]) => {
    const btn = document.querySelectorAll(`#player-${id} [role=radio]`)[i];
    const t0 = performance.now();
    btn.click();
    await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
    return { ms: performance.now() - t0, checked: btn.getAttribute("aria-checked") === "true" };
  }, [athleteId, index]);
}

async function markSheet(page, statuses) {
  const taps = [];
  for (let i = 0; i < PLAYERS.length; i++) {
    await page.locator(`#player-${PLAYERS[i]}`).scrollIntoViewIfNeeded();
    taps.push(await tap(page, PLAYERS[i], statuses[i]));
  }
  return taps;
}

async function queueRecord(page, eventId) {
  return page.evaluate(([u, e]) => new Promise((resolve) => {
    const open = indexedDB.open("club-offline-attendance", 1);
    open.onsuccess = () => {
      const db = open.result;
      if (!db.objectStoreNames.contains("drafts")) { resolve(null); return; }
      const req = db.transaction("drafts").objectStore("drafts").get(`${u}:${e}`);
      req.onsuccess = () => { resolve(req.result ?? null); db.close(); };
    };
    open.onerror = () => resolve(null);
  }), [DERRICK, eventId]);
}
async function putRecord(page, rec) {
  await page.evaluate((r) => new Promise((resolve) => {
    const open = indexedDB.open("club-offline-attendance", 1);
    open.onsuccess = () => {
      const tx = open.result.transaction("drafts", "readwrite");
      tx.objectStore("drafts").put(r);
      tx.oncomplete = () => { open.result.close(); resolve(); };
    };
  }), rec);
}

const browser = await chromium.launch();
const context = await browser.newContext({
  viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true,
  userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
  locale: "en-GB",
});
const page = await context.newPage();
const cdp = await context.newCDPSession(page);
await cdp.send("Emulation.setCPUThrottlingRate", { rate: 4 });
const timings = {};

// Fixture reset (throwaway DB only): no sheet yet for the three sessions, the coach on the team.
if (process.env.E2E_RESET === "1") {
  sql(`delete from team_attendance_sheets where event_id in ('${EV_ONLINE}', '${EV_TOMORROW}', '${EV_OFFLINE}')`);
  sql(`insert into team_coaches (team_id, coach_id, org_id, role) values ('${TEAM}', '${DERRICK_COACH}', '00000000-0000-0000-0000-000000000001', 'head') on conflict do nothing`);
}

try {
  // ---- 0. Sign in online, let the worker install and the home store its copies.
  await signIn(page, "derrick@dlang.test");
  await page.goto(`${BASE}/coach`);
  await page.getByRole("button", { name: "Necessary only" }).click({ timeout: 5000 }).catch(() => undefined);
  await page.evaluate(() => navigator.serviceWorker.ready.then(() => true));
  const controlled = await until(() => page.evaluate(() => Boolean(navigator.serviceWorker.controller)), 15000);
  check(Boolean(controlled), "service worker controls the coach app");
  const cached = await until(async () => {
    const n = await page.evaluate((u) => caches.open(`club-app-user-${u}`).then((c) => c.keys()).then((k) => k.map((r) => new URL(r.url).pathname)), DERRICK);
    return n.length >= 4 ? n : null;
  }, 60000, 500);
  check(Boolean(cached) && cached.includes("/coach") && cached.includes(`/coach/trainings/${EV_OFFLINE}/attendance`)
        && cached.includes(`/coach/trainings/${EV_TOMORROW}/attendance`),
        `home + today's and tomorrow's sheets cached per user: ${JSON.stringify(cached)}`);
  const copy = await page.evaluate(async (u) => {
    const c = await caches.open(`club-app-user-${u}`);
    return (await (await c.match(`/coach/trainings/${"00000000-0000-0000-0000-00000000e2e3"}/attendance`))?.text()) ?? "";
  }, DERRICK);
  check(copy.includes("data-offline-snapshot") && !copy.includes("Synthetic flu details") && !copy.includes('"illness"'),
        "cached sheet is the reduced snapshot (no absence text, no health category)");
  check(sql(`select count(*) from team_attendance_sheets where event_id in ('${EV_TOMORROW}', '${EV_OFFLINE}')`) === "0",
        "pre-caching created no sheet (read-only preview)");
  await page.screenshot({ path: `${OUT}/01-home-online.png` });

  // ---- 1. Online: home -> sheet -> 12 marks saved.
  await page.goto(`${BASE}/coach`);
  let t0 = Date.now();
  await page.click(`a[href="/coach/trainings/${EV_ONLINE}/attendance"] >> nth=0`);
  await page.waitForSelector(`#player-${PLAYERS[11]}`);
  const openOnline = Date.now() - t0;
  const tapsOnline = await markSheet(page, Array(12).fill(0));
  await page.getByText("Synced", { exact: true }).first().waitFor({ timeout: 30000 });
  timings.online = { openSheetMs: openOnline, totalMs: Date.now() - t0, taps: tapsOnline.map((x) => Math.round(x.ms)) };
  check(tapsOnline.every((x) => x.checked), "online: every tap shows at once (optimistic)");
  check(sql(`select count(*) from team_attendance_marks where event_id = '${EV_ONLINE}' and status = 'present'`) === "12", "online: 12 present rows in the DB");
  await page.screenshot({ path: `${OUT}/02-sheet-online-synced.png` });

  // ---- 2. Offline: reload home from the device, open the sheet, mark 12.
  await page.goto(`${BASE}/coach`);
  await context.setOffline(true);
  await until(() => page.evaluate(() => !navigator.onLine), 5000, 100);
  t0 = Date.now();
  await page.reload();
  await page.getByTestId("offline-banner").waitFor({ timeout: 15000 });
  check(true, "offline: home opens from the device with the offline banner");
  await page.screenshot({ path: `${OUT}/03-home-offline.png` });
  await page.click(`a[href="/coach/trainings/${EV_OFFLINE}/attendance"] >> nth=0`);
  await page.waitForSelector(`#player-${PLAYERS[11]}`, { timeout: 20000 });
  const openOffline = Date.now() - t0;
  const statuses = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2]; // 10 present, 1 late, 1 excused
  const tapsOffline = await markSheet(page, statuses);
  await page.getByText("12 marks waiting to sync").first().waitFor({ timeout: 15000 });
  timings.offline = { openSheetMs: openOffline, totalMs: Date.now() - t0, taps: tapsOffline.map((x) => Math.round(x.ms)) };
  check(tapsOffline.every((x) => x.checked), "offline: every tap shows at once");
  const queued = await until(async () => { const r = await queueRecord(page, EV_OFFLINE); return r && Object.keys(r.pending).length === 12 ? r : null; }, 10000);
  check(Boolean(queued) && Object.values(queued.pending).every((p) => /^[0-9a-f-]{36}$/.test(p.key) && p.at > 0),
        "offline: 12 marks in the IndexedDB queue, each with a key and a tap time");
  await page.screenshot({ path: `${OUT}/04-sheet-offline-waiting.png`, fullPage: false });
  await sleep(1500); // let the sheet's autosave fail offline (keeps its inflight batch)
  const beforeSync = await queueRecord(page, EV_OFFLINE);

  // Back to the home (from the device): the chip shows the queue; the agent syncs on reconnect.
  await page.goto(`${BASE}/coach`);
  await page.getByText("12 marks waiting to sync").first().waitFor({ timeout: 15000 });
  await page.screenshot({ path: `${OUT}/05-home-offline-chip.png` });
  check(sql(`select count(*) from team_attendance_marks m join team_attendance_sheets s on s.id = m.sheet_id where s.event_id = '${EV_OFFLINE}' and m.status <> 'unmarked'`) === "0",
        "offline: nothing reached the DB yet");

  // ---- 3. Online again: the agent sends the queue.
  t0 = Date.now();
  await context.setOffline(false);
  await page.evaluate(() => window.dispatchEvent(new Event("online")));
  const synced = await until(async () => sql(`select count(*) from team_attendance_marks where event_id = '${EV_OFFLINE}' and status <> 'unmarked'`) === "12", 30000, 300);
  timings.syncAfterReconnectMs = Date.now() - t0;
  check(Boolean(synced), "after reconnect: 12 marked rows in the DB");
  check(sql(`select string_agg(status, ',' order by athlete_id) from team_attendance_marks where event_id = '${EV_OFFLINE}'`)
        === "present,present,present,present,present,present,present,present,present,present,late,excused", "statuses as tapped");
  const histBefore = sql(`select count(*) || '/' || count(distinct client_key) from team_attendance_mark_history where event_id = '${EV_OFFLINE}'`);
  check(histBefore === "12/12", `one history row per mark key (${histBefore})`);
  await page.getByText("Synced", { exact: true }).first().waitFor({ timeout: 20000 });
  await page.screenshot({ path: `${OUT}/06-home-synced.png` });

  // ---- 4. Repeat the sync: lost acknowledgement (same request id) and a resend under a new request id.
  const marksBefore = sql(`select string_agg(status || rev, ',' order by athlete_id) from team_attendance_marks where event_id = '${EV_OFFLINE}'`);
  await putRecord(page, beforeSync);
  await page.evaluate(() => window.dispatchEvent(new Event("online")));
  await until(async () => { const r = await queueRecord(page, EV_OFFLINE); return r && Object.keys(r.pending).length === 0; }, 20000);
  await putRecord(page, { ...beforeSync, inflight: null });
  await page.evaluate(() => window.dispatchEvent(new Event("online")));
  await until(async () => { const r = await queueRecord(page, EV_OFFLINE); return r && Object.keys(r.pending).length === 0; }, 20000);
  const histAfter = sql(`select count(*) || '/' || count(distinct client_key) from team_attendance_mark_history where event_id = '${EV_OFFLINE}'`);
  const marksAfter = sql(`select string_agg(status || rev, ',' order by athlete_id) from team_attendance_marks where event_id = '${EV_OFFLINE}'`);
  check(histAfter === "12/12" && marksAfter === marksBefore, `re-sync twice: no duplicate, no extra change (${histAfter})`);
  check(sql(`select count(*) from team_attendance_marks where event_id = '${EV_OFFLINE}'`) === "12", "still exactly one row per player");

  // ---- 5. Conflict: the other coach changes marks while this coach is offline.
  const coach2Token = await (await fetch(`${SB}/auth/v1/token?grant_type=password`, {
    method: "POST", headers: { "content-type": "application/json", apikey: ANON }, body: JSON.stringify({ email: "coach2@dlang.test", password: "password123" }),
  })).json().then((j) => j.access_token);
  const coach2Save = (athleteId, status) => fetch(`${SB}/rest/v1/rpc/attendance_save`, {
    method: "POST", headers: { "content-type": "application/json", apikey: ANON, authorization: `Bearer ${coach2Token}` },
    body: JSON.stringify({ p_event: EV_OFFLINE, p_marks: [{ athlete_id: athleteId, status }], p_expected_version: 1 }),
  }).then((r) => r.json());
  await page.goto(`${BASE}/coach/trainings/${EV_OFFLINE}/attendance`);
  await page.waitForSelector(`#player-${PLAYERS[11]}`);
  await context.setOffline(true);
  await coach2Save(PLAYERS[1], "excused");          // B: other coach first ...
  await sleep(300);
  await tap(page, PLAYERS[0], 1);                   // A: this coach (offline) -> late
  await tap(page, PLAYERS[1], 1);                   // B: ... then this coach (offline, later) -> late
  await sleep(300);
  await coach2Save(PLAYERS[0], "unexcused");        // A: other coach later -> wins
  await sleep(1500);
  await context.setOffline(false);
  await page.evaluate(() => window.dispatchEvent(new Event("online")));
  await page.getByRole("alert").filter({ hasText: /Keep|changed|marked/i }).first().waitFor({ timeout: 20000 }).catch(() => undefined);
  await sleep(1500);
  const a = sql(`select status from team_attendance_marks where event_id = '${EV_OFFLINE}' and athlete_id = '${PLAYERS[0]}'`);
  const b = sql(`select status from team_attendance_marks where event_id = '${EV_OFFLINE}' and athlete_id = '${PLAYERS[1]}'`);
  check(a === "unexcused", `conflict: the newer change by the other coach stands (A = ${a})`);
  check(b === "late", `last writer wins: the later offline tap is applied (B = ${b})`);
  const conflictShown = await page.locator(`#player-${PLAYERS[0]} [role=alert]`).count();
  check(conflictShown === 1, "conflict shown on the player for the coach to keep or take");
  await page.locator(`#player-${PLAYERS[0]}`).scrollIntoViewIfNeeded();
  await page.screenshot({ path: `${OUT}/07-conflict.png` });
  await page.getByRole("button", { name: /Take|Use/i }).first().click().catch(() => undefined);

  // ---- 6. Access removed while offline: the queued marks are rejected, nothing written.
  await page.goto(`${BASE}/coach`);
  await context.setOffline(true);
  await page.goto(`${BASE}/coach/trainings/${EV_TOMORROW}/attendance`);
  await page.waitForSelector(`#player-${PLAYERS[2]}`, { timeout: 20000 });
  for (const p of PLAYERS.slice(0, 3)) await tap(page, p, 0);
  await sleep(500);
  await page.goto(`${BASE}/coach`);
  await page.getByText("3 marks waiting to sync").first().waitFor({ timeout: 15000 });
  sql(`delete from team_coaches where team_id = '${TEAM}' and coach_id = '${DERRICK_COACH}'`);
  await context.setOffline(false);
  await page.evaluate(() => window.dispatchEvent(new Event("online")));
  const rejected = await until(() => page.getByTestId("rejected-banner").filter({ hasText: "3 marks rejected" }).isVisible(), 20000);
  check(Boolean(rejected), "access removed: the 3 queued marks are shown as rejected");
  check(sql(`select count(*) from team_attendance_marks m where m.event_id = '${EV_TOMORROW}' and m.status <> 'unmarked'`) === "0", "access removed: nothing written");
  await page.screenshot({ path: `${OUT}/08-rejected.png` });
  sql(`insert into team_coaches (team_id, coach_id, org_id, role) values ('${TEAM}', '${DERRICK_COACH}', '00000000-0000-0000-0000-000000000001', 'head') on conflict do nothing`);

  // ---- 7. Logout clears the offline copies.
  await page.goto(`${BASE}/coach`);
  await page.evaluate(() => document.querySelector('form[action="/auth/signout"]')?.requestSubmit());
  await page.waitForURL(/\/login/, { timeout: 20000 });
  const left = await until(async () => {
    const k = await page.evaluate(() => caches.keys());
    return k.some((x) => x.startsWith("club-app-user-")) ? null : k;
  }, 10000);
  check(Boolean(left), `logout: per-user cache removed (${JSON.stringify(left)})`);
  await context.setOffline(true);
  await page.goto(`${BASE}/coach/trainings/${EV_OFFLINE}/attendance`).catch(() => undefined);
  const html = await page.content();
  check(!html.includes("data-offline-snapshot") && !html.includes("Synthetic A"), "logout: offline, the sheet is not served any more");
  await page.screenshot({ path: `${OUT}/09-after-logout-offline.png` });
  await context.setOffline(false);
} catch (e) {
  check(false, `run aborted: ${e && e.message}`);
  await page.screenshot({ path: `${OUT}/error.png` }).catch(() => undefined);
} finally {
  await browser.close();
}

fs.writeFileSync(`${OUT}/results.json`, JSON.stringify({ at: new Date().toISOString(), viewport: "390x844", cpuThrottle: 4, timings, results }, null, 2));
console.log(JSON.stringify(timings, null, 2));
const failed = results.filter((r) => !r.ok).length;
console.log(`${results.length - failed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
