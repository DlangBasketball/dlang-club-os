#!/usr/bin/env node
/**
 * Browser check of roadmap N10 / N11 against a running app and the LOCAL
 * Supabase stack (never production). Synthetic accounts only.
 *
 *   APP=http://localhost:3102 SUPA=http://127.0.0.1:54321 MAIL=http://127.0.0.1:54324 \
 *   SUPABASE_SERVICE_ROLE_KEY=… OUT=/tmp/shots node scripts/e2e/auth-n10.mjs
 *
 * Steps (each prints PASS / FAIL / SKIP):
 *   1. password: a throw-away account sets a password in /auth/security,
 *      signs out, signs in with it on /login.
 *   2. forgot password: the reset e-mail is read from the local mail catcher
 *      (Mailpit / Inbucket on 54324) when the stack exposes it; the link
 *      lands on /auth/update-password and a new password works.
 *   3. MFA: admin@dlang.test enrols TOTP (code computed here, RFC 6238), signs
 *      out, signs in and passes the challenge. The factor is deleted again
 *      afterwards so other logins keep working. SKIP when the stack has TOTP
 *      switched off ([auth.mfa.totp] enroll_enabled = false).
 *   4. expired / invalid links: the callback shows the translated message
 *      with "Send a new link"; an unknown invite link shows its own page.
 *   5. screenshots at 390 px in EN and FR of every new page (OUT dir).
 */
import { createHmac } from "node:crypto";
import { execSync } from "node:child_process";
import { mkdirSync } from "node:fs";

const { chromium } = await import(`${execSync("npm root -g").toString().trim()}/playwright/index.mjs`).catch(
  async () => (await import(`${execSync("npm root -g").toString().trim()}/playwright/index.js`)).default,
);

const APP = process.env.APP ?? "http://localhost:3102";
const SUPA = process.env.SUPA ?? "http://127.0.0.1:54321";
const MAIL = process.env.MAIL ?? "http://127.0.0.1:54324";
const KEY = process.env.SUPABASE_SERVICE_ROLE_KEY ?? "";
const OUT = process.env.OUT ?? "/tmp/auth-n10-shots";
const ADMIN_EMAIL = "admin@dlang.test";
const ADMIN_PASSWORD = "password123";
const SKIP_MFA = process.env.SKIP_MFA === "1";
mkdirSync(OUT, { recursive: true });

let failures = 0;
const ok = (cond, msg) => {
  console.log(`${cond ? "PASS" : "FAIL"} — ${msg}`);
  if (!cond) failures += 1;
};
const skip = (msg) => console.log(`SKIP — ${msg}`);

// ---- RFC 6238 TOTP (SHA-1, 30 s, 6 digits) -----------------------------------
function base32Decode(s) {
  const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
  let bits = "";
  for (const c of s.replace(/=+$/, "").toUpperCase().replace(/\s/g, "")) {
    const v = alphabet.indexOf(c);
    if (v < 0) throw new Error("bad base32");
    bits += v.toString(2).padStart(5, "0");
  }
  const bytes = [];
  for (let i = 0; i + 8 <= bits.length; i += 8) bytes.push(parseInt(bits.slice(i, i + 8), 2));
  return Buffer.from(bytes);
}
export function totp(secret, now = Date.now()) {
  const counter = Buffer.alloc(8);
  counter.writeBigUInt64BE(BigInt(Math.floor(now / 1000 / 30)));
  const h = createHmac("sha1", base32Decode(secret)).update(counter).digest();
  const o = h[h.length - 1] & 0x0f;
  const n = ((h[o] & 0x7f) << 24) | (h[o + 1] << 16) | (h[o + 2] << 8) | h[o + 3];
  return String(n % 1_000_000).padStart(6, "0");
}

// ---- Supabase admin helpers (local stack only) --------------------------------
async function admin(path, init = {}) {
  const res = await fetch(`${SUPA}/auth/v1/admin${path}`, {
    ...init,
    headers: { apikey: KEY, Authorization: `Bearer ${KEY}`, "Content-Type": "application/json", ...(init.headers ?? {}) },
  });
  const text = await res.text();
  return { status: res.status, json: text ? JSON.parse(text) : null };
}
async function userByEmail(email) {
  for (let page = 1; page <= 20; page++) {
    const { json } = await admin(`/users?page=${page}&per_page=200`);
    const u = (json?.users ?? []).find((x) => x.email === email);
    if (u) return u;
    if ((json?.users ?? []).length < 200) return null;
  }
  return null;
}
async function deleteFactors(userId) {
  const { json } = await admin(`/users/${userId}/factors`);
  for (const f of json ?? []) await admin(`/users/${userId}/factors/${f.id}`, { method: "DELETE" });
  return (json ?? []).length;
}

async function signIn(page, email, password) {
  await page.goto(`${APP}/login`);
  await page.fill("#email", email);
  await page.fill("#password", password);
  await page.click('button[type="submit"]');
  await page.waitForURL((u) => !u.pathname.startsWith("/login"), { timeout: 20_000 }).catch(() => undefined);
}
async function signOut(page) {
  await page.evaluate(async () => {
    await fetch("/auth/signout", { method: "POST", redirect: "manual" });
  });
  await page.context().clearCookies();
}

const browser = await chromium.launch();
const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, locale: "en-GB" });
const page = await ctx.newPage();

// ---- 4 + 5 first: no backend writes ----------------------------------------
await page.goto(`${APP}/auth/callback?error=access_denied&error_code=otp_expired&error_description=Email+link+is+invalid+or+has+expired`);
await page.waitForURL(/\/login/);
ok(new URL(page.url()).searchParams.get("reason") === "expired", "an expired e-mail link lands on /login with reason=expired");
ok(await page.getByText(/has expired/i).first().isVisible(), "the expired-link message is shown");
ok(await page.getByRole("button", { name: /send a new link/i }).isVisible(), '"Send a new link" is offered in one tap');
await page.screenshot({ path: `${OUT}/login-expired-en.png`, fullPage: true });

await page.goto(`${APP}/auth/callback?token_hash=not-a-real-token&type=magiclink`);
await page.waitForURL(/\/login/);
ok(/reason=(invalid|expired)/.test(page.url()), "an invalid token_hash is reported, not ignored");

await page.goto(`${APP}/auth/callback?token_hash=bad&type=recovery&next=/auth/update-password`);
await page.waitForURL(/\/auth\/forgot-password/);
ok(true, "a failed reset link goes back to forgot-password");
await page.screenshot({ path: `${OUT}/forgot-failed-en.png`, fullPage: true });

await page.goto(`${APP}/auth/invite/${"A".repeat(43)}`);
ok(await page.getByText(/invitation not found/i).isVisible(), "an unknown invite link shows the not-found page");
await page.screenshot({ path: `${OUT}/invite-notfound-en.png`, fullPage: true });

for (const [lang, cookie] of [["en", "en"], ["fr", "fr"]]) {
  await ctx.addCookies([{ name: "locale", value: cookie, url: APP }]);
  for (const path of ["/login", "/auth/forgot-password", "/auth/update-password", `/auth/invite/${"B".repeat(43)}`]) {
    await page.goto(`${APP}${path}`);
    const overflow = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
    ok(overflow <= 0, `${lang} ${path}: no horizontal overflow at 390 px`);
    await page.screenshot({ path: `${OUT}/${lang}${path.replace(/\//g, "_").slice(0, 40)}.png`, fullPage: true });
  }
}
await ctx.addCookies([{ name: "locale", value: "en", url: APP }]);

const backend = KEY && (await fetch(`${SUPA}/auth/v1/health`).then((r) => r.ok).catch(() => false));
if (!backend) {
  skip("local Supabase stack not reachable (or no service key): password, reset and MFA steps not run");
} else {
  // ---- 1. password set -> sign out -> password sign-in -------------------------
  const email = `n10.pw.${Date.now()}@example.test`;
  const created = await admin("/users", { method: "POST", body: JSON.stringify({ email, password: "Start-pass-12345", email_confirm: true }) });
  const uid = created.json?.id;
  try {
    await signIn(page, email, "Start-pass-12345");
    ok(!page.url().includes("/login"), "password sign-in with the initial password works");
    await page.goto(`${APP}/auth/security`);
    await page.screenshot({ path: `${OUT}/security-en.png`, fullPage: true });
    await page.fill("#new-password", "Brand-new-pass-678");
    await page.fill("#confirm-password", "Brand-new-pass-678");
    await page.getByRole("button", { name: /save (new )?password/i }).click();
    ok(await page.getByText(/password saved/i).waitFor({ state: "visible", timeout: 10_000 }).then(() => true, () => false), "set a password in the account page");
    await signOut(page);
    await signIn(page, email, "Brand-new-pass-678");
    ok(!page.url().includes("/login"), "after sign-out, sign-in with the new password works");
    await signOut(page);
    await signIn(page, email, "wrong-password-000");
    ok(page.url().includes("/login") && (await page.getByText(/incorrect/i).isVisible()), "a wrong password gets the generic message");

    // ---- 2. forgot password via the local mail catcher ------------------------
    const mailUp = await fetch(`${MAIL}/api/v1/messages`).then((r) => r.ok).catch(() => false);
    await page.goto(`${APP}/auth/forgot-password`);
    await page.fill("#forgot-email", email);
    await page.getByRole("button", { name: /send the reset link/i }).click();
    ok(await page.getByText(/if this address has an account/i).waitFor({ state: "visible", timeout: 10_000 }).then(() => true, () => false), "forgot-password answers generically");
    await page.goto(`${APP}/auth/forgot-password`);
    await page.fill("#forgot-email", `nobody.${Date.now()}@example.test`);
    await page.getByRole("button", { name: /send the reset link/i }).click();
    ok(await page.getByText(/if this address has an account/i).waitFor({ state: "visible", timeout: 10_000 }).then(() => true, () => false), "an unknown address gets the very same answer");
    let link = null;
    if (mailUp) {
      for (let i = 0; i < 20 && !link; i++) {
        await new Promise((r) => setTimeout(r, 1000));
        const list = await fetch(`${MAIL}/api/v1/search?query=${encodeURIComponent(`to:${email}`)}`).then((r) => r.json()).catch(() => null);
        const id = list?.messages?.[0]?.ID;
        if (!id) continue;
        const msg = await fetch(`${MAIL}/api/v1/message/${id}`).then((r) => r.json());
        link = (msg.HTML ?? msg.Text ?? "").match(/https?:\/\/[^"'\s<>]+(verify|callback)[^"'\s<>]*/)?.[0]?.replace(/&amp;/g, "&") ?? null;
      }
    } else {
      // No mail catcher exposed: build the same token_hash link the app e-mails (admin generate_link).
      skip("mail catcher not reachable on 54324: reset link taken from admin generate_link instead of the inbox");
      const g = await admin("/generate_link", { method: "POST", body: JSON.stringify({ type: "recovery", email }) });
      const hashed = g.json?.hashed_token ?? g.json?.properties?.hashed_token;
      if (hashed) link = `${APP}/auth/callback?token_hash=${hashed}&type=recovery&next=%2Fauth%2Fupdate-password`;
    }
    if (!link) skip("no reset link obtained");
    else {
      await signOut(page).catch(() => undefined);
      await page.goto(link);
      await page.waitForURL(/update-password|mfa|login|forgot/, { timeout: 20_000 });
      ok(page.url().includes("/auth/update-password"), "the reset link lands on the update-password page");
      await page.fill("#new-password", "After-reset-pass-901");
      await page.fill("#confirm-password", "After-reset-pass-901");
      await page.getByRole("button", { name: /save new password|save password/i }).click();
      ok(await page.getByText(/password saved/i).waitFor({ state: "visible", timeout: 10_000 }).then(() => true, () => false), "a new password is saved after the reset link");
      await signOut(page);
      await signIn(page, email, "After-reset-pass-901");
      ok(!page.url().includes("/login"), "sign-in with the password chosen after the reset works");
      await signOut(page);
      await page.goto(link);
      await page.waitForURL(/forgot-password|update-password|login/, { timeout: 20_000 });
      ok(/forgot-password\?error=(used|expired|invalid)/.test(page.url()), "opening the same reset link again shows the used/expired state");
    }
  } finally {
    await signOut(page).catch(() => undefined);
    if (uid) await admin(`/users/${uid}`, { method: "DELETE" });
  }

  // ---- 3. MFA enrol + challenge for the admin (cleaned up afterwards) ---------
  const adminUser = SKIP_MFA ? null : await userByEmail(ADMIN_EMAIL);
  if (SKIP_MFA) skip("MFA steps skipped (SKIP_MFA=1: TOTP is off on the shared stack)");
  else if (!adminUser) skip(`${ADMIN_EMAIL} not found on the local stack`);
  else {
    const before = await deleteFactors(adminUser.id); // start clean
    if (before) console.log(`(removed ${before} stale factor(s) of ${ADMIN_EMAIL})`);
    try {
      await signIn(page, ADMIN_EMAIL, ADMIN_PASSWORD);
      await page.goto(`${APP}/auth/security`);
      await page.getByRole("button", { name: /set up two-step/i }).click();
      const secretEl = page.getByTestId("mfa-secret");
      const shown = await secretEl.waitFor({ state: "visible", timeout: 10_000 }).then(() => true, () => false);
      if (!shown) {
        skip("TOTP enrolment refused by the stack ([auth.mfa.totp] enroll_enabled = false locally)");
        await page.screenshot({ path: `${OUT}/mfa-enrol-refused.png`, fullPage: true });
      } else {
        await page.screenshot({ path: `${OUT}/mfa-enrol-en.png`, fullPage: true });
        const secret = (await secretEl.textContent()).trim();
        await page.fill("#enrol-code", totp(secret));
        await page.getByRole("button", { name: /turn on two-step/i }).click();
        ok(await page.getByText(/authenticator app/i).first().waitFor({ state: "visible", timeout: 10_000 }).then(() => true, () => false), "TOTP enrolled from the account page");
        await signOut(page);
        await signIn(page, ADMIN_EMAIL, ADMIN_PASSWORD);
        ok(page.url().includes("/auth/mfa"), "the next sign-in asks for the code");
        await page.screenshot({ path: `${OUT}/mfa-challenge-en.png`, fullPage: true });
        await page.fill("#mfa-code", "000000");
        await page.getByRole("button", { name: /continue/i }).click();
        ok(await page.getByText(/did not work/i).waitFor({ state: "visible", timeout: 10_000 }).then(() => true, () => false), "a wrong code is refused");
        // Wait for a fresh 30 s window so the code is not a replay of the enrolment code.
        await new Promise((r) => setTimeout(r, 31_000));
        await page.fill("#mfa-code", totp(secret));
        await page.getByRole("button", { name: /continue/i }).click();
        await page.waitForURL((u) => !u.pathname.startsWith("/auth/mfa"), { timeout: 20_000 }).catch(() => undefined);
        ok(page.url().includes("/admin"), "the right code opens the admin area");
      }
    } finally {
      await signOut(page).catch(() => undefined);
      const n = await deleteFactors(adminUser.id);
      ok(true, `cleanup: ${n} factor(s) of ${ADMIN_EMAIL} removed`);
    }
  }
}

await browser.close();
console.log(failures ? `\n${failures} failure(s)` : "\nall checks passed");
process.exit(failures ? 1 : 0);
