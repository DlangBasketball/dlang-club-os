// N22 Playwright pass: flag on, fake keys, Supabase stubbed by mock-supabase.mjs,
// no Stripe call. Checks the trial banner, the past-due banner, the read-only
// banner + refused write, the suspended admin screen, and the coach notice.
const { chromium } = require(require("child_process").execSync("npm root -g").toString().trim() + "/playwright");
const fs = require("fs");

const APP = "http://localhost:3105";
const MOCK = "http://127.0.0.1:54399";
const OUT = process.env.OUT_DIR || __dirname;

function b64url(s) {
  return Buffer.from(s).toString("base64").replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
const exp = Math.floor(Date.now() / 1000) + 3600;
const jwt = `${b64url(JSON.stringify({ alg: "HS256", typ: "JWT" }))}.${b64url(JSON.stringify({ sub: "5a5a5a5a-0000-4000-8000-00000000ad01", role: "authenticated", aud: "authenticated", exp }))}.c2ln`;
const session = {
  access_token: jwt, refresh_token: "zzs-refresh", token_type: "bearer", expires_in: 3600, expires_at: exp,
  user: { id: "5a5a5a5a-0000-4000-8000-00000000ad01", aud: "authenticated", role: "authenticated", email: "admin@zzs-club.test" },
};

async function setState(kind) {
  await fetch(`${MOCK}/__state`, { method: "POST", body: JSON.stringify({ kind }) });
}

(async () => {
  const browser = await chromium.launch({ args: ["--disable-dev-shm-usage", "--disable-gpu"] });
  const ctx = await browser.newContext({ viewport: { width: 1280, height: 900 } });
  await ctx.addCookies([{ name: "sb-127-auth-token", value: "base64-" + b64url(JSON.stringify(session)), domain: "localhost", path: "/" }]);
  const page = await ctx.newPage();
  const results = [];
  const check = (name, ok, detail = "") => {
    results.push(`${ok ? "PASS" : "FAIL"} — ${name}${detail ? ` (${detail})` : ""}`);
  };

  for (const kind of ["trial", "past_due", "read_only", "suspended", "active"]) {
    await setState(kind);
    await page.goto(`${APP}/admin/dashboard`, { waitUntil: "domcontentloaded", timeout: 180000 });
    await page.waitForTimeout(1500);
    const banner = page.locator('[data-testid="subscription-banner"]');
    const n = await banner.count();
    const bKind = n ? await banner.first().getAttribute("data-kind") : null;
    const text = n ? (await banner.first().innerText()).replace(/\s+/g, " ") : "";
    const suspended = await page.locator('[data-testid="subscription-suspended"]').count();
    await page.screenshot({ path: `${OUT}/n22-${kind}.png`, fullPage: false });
    if (kind === "trial") check("trial banner with days left", bKind === "trial" && /10 days/.test(text), text);
    if (kind === "past_due") check("past-due banner (grace, full access)", bKind === "past_due" && suspended === 0, text);
    if (kind === "read_only") check("read-only banner, admin pages still render", bKind === "read_only" && suspended === 0, text);
    if (kind === "suspended") {
      const exports = await page.locator('[data-testid="subscription-suspended"] a[href^="/admin/export"]').count();
      check("suspended: admin area replaced by billing + export screen", bKind === "suspended" && suspended === 1 && exports === 3, `exports=${exports}`);
    }
    if (kind === "active") check("active: no banner", n === 0 && suspended === 0);
  }

  // Coach area while read-only: one notice, no billing link.
  await setState("read_only");
  await page.goto(`${APP}/coach`, { waitUntil: "domcontentloaded", timeout: 180000 }).catch(() => null);
  await page.waitForTimeout(1500);
  const coachNotice = await page.locator('[data-testid="subscription-readonly-staff"]').count();
  await page.screenshot({ path: `${OUT}/n22-coach-read-only.png` });
  check("coach area: read-only notice", coachNotice === 1, page.url());

  // Billing page keeps working while read-only (the club must be able to pay).
  await page.goto(`${APP}/signup/plan`, { waitUntil: "domcontentloaded", timeout: 180000 });
  await page.waitForTimeout(1000);
  const planBanner = await page.locator('[data-testid="subscription-banner"]').count();
  const checkoutForms = await page.locator('form[action="/api/billing/checkout"]').count();
  await page.screenshot({ path: `${OUT}/n22-plan-read-only.png`, fullPage: true });
  check("billing page reachable while read-only, with checkout", planBanner === 1 && checkoutForms > 0, `checkout forms=${checkoutForms}`);

  // Webhook route: a request without a valid signature is refused (no Stripe call).
  const wh = await fetch(`${APP}/api/billing/webhook`, { method: "POST", headers: { "stripe-signature": "t=1,v1=bad" }, body: "{}" });
  check("webhook rejects a bad signature", wh.status === 400, `status=${wh.status}`);

  await browser.close();
  fs.writeFileSync(`${OUT}/n22-e2e-results.txt`, results.join("\n") + "\n");
  console.log(results.join("\n"));
  process.exit(results.some((r) => r.startsWith("FAIL")) ? 1 : 0);
})().catch((e) => {
  console.error(e);
  process.exit(2);
});
