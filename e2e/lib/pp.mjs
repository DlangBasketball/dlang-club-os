/**
 * Shared helpers of the player-portal e2e scripts (real backend, local stack
 * only). Synthetic users and data only; see scripts/e2e/seed-player-portal.sql.
 */
import { execFileSync } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";

const require = createRequire(import.meta.url);
export const { chromium } = require(execFileSync("npm", ["root", "-g"]).toString().trim() + "/playwright");

export const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
export const BASE = process.env.E2E_BASE_URL ?? "http://localhost:3111";
const PG = { host: process.env.PGHOST ?? "127.0.0.1", port: process.env.PGPORT ?? "54322", db: process.env.PGDATABASE ?? "postgres" };
if (!/^(127\.0\.0\.1|localhost)$/.test(PG.host) || !/^http:\/\/(localhost|127\.0\.0\.1):/.test(BASE)) {
  throw new Error("player-portal e2e: local stack and local app only");
}

export const ORG = "00000000-0000-0000-0000-000000000001";
export const ATH = {
  kid: "c0a0e2e0-0000-4000-8000-0000000000a1",
  teen: "c0a0e2e0-0000-4000-8000-0000000000a2",
  adult: "c0a0e2e0-0000-4000-8000-0000000000a3",
  pair: "c0a0e2e0-0000-4000-8000-0000000000a4",
};
export const FAMILY = "c0a0e2e0-0000-4000-8000-0000000000f1";
export const TEAM = "c0a0e2e0-0000-4000-8000-0000000000e1";
export const CAMP = { program: "c0a0e2e0-0000-4000-8000-0000000000c1", edition: "c0a0e2e0-0000-4000-8000-0000000000c2" };
export const PT_SERVICE = "c0a0e2e0-0000-4000-8000-0000000000d1";
export const U = {
  g1: "qa.pp.guardian1@example.test",
  g2: "qa.pp.guardian2@example.test",
  kid: "qa.pp.kid@example.test",
  teen: "qa.pp.teen@example.test",
  adult: "qa.pp.adult@example.test",
  admin: "admin@dlang.test",
  coach: "derrick@dlang.test",
};

export const sql = (q) => execFileSync("psql", ["-X", "-At", "-q", "-v", "ON_ERROR_STOP=1", "-h", PG.host, "-p", PG.port, "-U", "postgres", "-d", PG.db, "-c", q],
  { stdio: ["ignore", "pipe", "pipe"], env: { ...process.env, PGPASSWORD: process.env.PGPASSWORD ?? "postgres" } }).toString().trim();

/** Reset + seed (idempotent). requests: both | camp | none. */
export function seed(requests = "none") {
  execFileSync("node", [path.join(ROOT, "scripts/e2e/seed-player-portal.mjs")], { stdio: ["ignore", "ignore", "inherit"], env: { ...process.env, SEED_REQUESTS: requests } });
}

/**
 * Mint an e-mail link token for a guardian (what the notice e-mail carries):
 * the same RPC as the app, as the service role. Returns the raw token.
 */
export function mintAccountToken(athleteId, kind, recipientEmail) {
  const token = randomBytes(32).toString("base64url");
  const hash = createHash("sha256").update(token, "utf8").digest("hex");
  const rid = sql(`select id from auth.users where email = '${recipientEmail}'`);
  sql(`begin; set local role service_role;
       select set_config('request.jwt.claims', '{"role":"service_role"}', true);
       select public.player_account_issue_token('${athleteId}', '${ORG}', '${kind}', '${hash}', '${rid}');
       commit;`);
  return token;
}

export const results = [];
export const check = (ok, msg) => { results.push({ ok: !!ok, msg }); console.log(`${ok ? "PASS" : "FAIL"} - ${msg}`); return !!ok; };
export const note = (msg) => { results.push({ ok: null, msg }); console.log(`NOTE - ${msg}`); };

/** Necessary-only cookie choice, so the consent banner does not cover the page. */
const consentCookie = () => encodeURIComponent(JSON.stringify({ v: 1, necessary: true, functional: false, analytics: false, marketing: false, ts: new Date().toISOString(), gpc: false }));

export async function newContext(browser, lang, storageState) {
  const ctx = await browser.newContext({ ...(storageState ? { storageState } : {}), viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, locale: lang === "fr" ? "fr-CH" : "en-GB" });
  await ctx.addCookies([
    { name: "locale", value: lang, url: BASE },
    { name: "cos_cookie_consent", value: consentCookie(), url: BASE },
  ]);
  return ctx;
}

export async function newPage(ctx) {
  const page = await ctx.newPage();
  page.setDefaultNavigationTimeout(120000);
  page.setDefaultTimeout(30000);
  page.on("pageerror", (e) => console.log(`  page error: ${e.message.slice(0, 200)}`));
  return page;
}

/**
 * Password sign-in. The shared local GoTrue rate-limits sign-ins per IP, so
 * a 429 / slow redirect is retried once after a pause; scripts should reuse
 * sessions (signInCached) rather than sign in for every step.
 */
export async function signIn(page, email) {
  try {
    await signInOnce(page, email);
  } catch {
    console.log(`  (sign-in of ${email} slow or rate-limited: retrying in 60 s)`);
    await page.waitForTimeout(60000);
    await signInOnce(page, email);
  }
}

const sessions = new Map();
/** Reuse one session per user across flows (storageState); sign in again only when it is gone. */
export async function signInCached(browser, lang, email) {
  const ctx = await newContext(browser, lang, sessions.get(email));
  const page = await newPage(ctx);
  if (sessions.has(email)) {
    // A protected path: signed out (session revoked / expired) it redirects to /login.
    await page.goto(`${BASE}/player`, { waitUntil: "networkidle" });
    if (!/\/login/.test(page.url())) return { ctx, page };
  }
  await signIn(page, email);
  sessions.set(email, await ctx.storageState());
  return { ctx, page };
}
export const forgetSession = (email) => sessions.delete(email);

async function signInOnce(page, email) {
  await page.goto(`${BASE}/login`);
  await page.fill('input[type="email"]', email);
  await page.fill("#password", "password123");
  await Promise.all([page.waitForURL((u) => !u.pathname.startsWith("/login"), { timeout: 60000 }), page.click('button[type="submit"]')]);
}

export function evidence(dir) {
  const out = path.resolve(ROOT, dir);
  fs.mkdirSync(out, { recursive: true });
  return (page, name) => page.screenshot({ path: path.join(out, `${name}.png`), fullPage: true });
}

export const text = (page) => page.evaluate(() => document.body.innerText);
export const noMoney = (s) => !/\b(CHF|EUR|USD|Fr\.)\b|€|\$\s?\d/.test(s);
/** Navigate and let streamed (loading.tsx) pages settle; one retry when a client redirect aborts the load. */
export async function goto(page, p) {
  try {
    return await page.goto(`${BASE}${p}`, { waitUntil: "networkidle" });
  } catch (e) {
    if (!/ERR_ABORTED|interrupted/.test(String(e?.message))) throw e;
    await page.waitForTimeout(1000);
    return page.goto(`${BASE}${p}`, { waitUntil: "networkidle" });
  }
}

export function summary(file) {
  const failed = results.filter((r) => r.ok === false);
  if (file) fs.writeFileSync(path.resolve(ROOT, file), JSON.stringify({ base: BASE, at: new Date().toISOString(), results }, null, 2));
  console.log(`\n${results.filter((r) => r.ok).length} passed, ${failed.length} failed, ${results.filter((r) => r.ok === null).length} notes`);
  return failed.length;
}
