#!/usr/bin/env node
/**
 * Player portal, full real flows across actors (spec docs/specs/2026-12-player-portal.md
 * §4 + §13) against the real backend: local Supabase stack (GoTrue 54321,
 * Postgres 54322) with migrations 109800-109830, and a production build of the
 * app. 390x844, French and English. Synthetic data only (scripts/e2e/seed-player-portal.*):
 * every flow reseeds first, so the script is self-sufficient and re-runnable.
 *
 *   node scripts/e2e/seed-player-portal.mjs            # once (creates the qa.pp.* users)
 *   E2E_BASE_URL=http://localhost:3111 node e2e/player-portal-real.mjs [flow ...]
 *   node scripts/e2e/seed-player-portal.mjs undo       # clean up afterwards
 *
 * Flows: pairing, under12, teen, requests, adult, messaging, privacy, crosstenant, flagoff,
 * selfbook, selfoff, selflimit, campforms (part 3: self-booking and self-pay, 109900).
 * Screenshots: docs/audit/2026-12-20/evidence/player-portal/real/.
 * NEVER point this at production.
 */
import {
  ATH, BASE, CAMP, FAMILY, ORG, PT_SERVICE, TEAM, U, check, chromium, evidence, goto, mintAccountToken, newContext,
  newPage, noMoney, note, seed, signIn, signInCached, forgetSession, sql, summary, text,
} from "./lib/pp.mjs";

const OUT = "docs/audit/2026-12-20/evidence/player-portal/real";
const shot = evidence(OUT);
const LANGS = (process.env.E2E_LANGS ?? "fr,en").split(",");
const ONLY = process.argv.slice(2);
const L = (lang, en, fr) => (lang === "fr" ? fr : en);
const status = (ath) => sql(`select status from public.player_accounts where athlete_id = '${ath}'`);

/** Run an RPC as a user (auth.uid() = that user), like the app's RLS client does. Returns "OK:<json>" or "ERR:<message>". */
function rpcAs(email, call) {
  try {
    const id = sql(`select id from auth.users where email = '${email}'`);
    const out = sql(`begin; set local role authenticated;
      select set_config('request.jwt.claims', '{"sub":"${id}","role":"authenticated"}', true);
      select (${call})::text; commit;`);
    return `OK:${out.split("\n").filter(Boolean).pop() ?? ""}`;
  } catch (e) {
    const m = String(e.stderr ?? e.message).match(/ERROR:\s+([^\n]+)/);
    return `ERR:${m ? m[1] : String(e.message).slice(0, 120)}`;
  }
}

const browser = await chromium.launch();
async function actor(lang, email) {
  if (email) {
    const a = await signInCached(browser, lang, email);
    a.page.on("dialog", (d) => d.accept());
    return a;
  }
  const ctx = await newContext(browser, lang);
  const page = await newPage(ctx);
  page.on("dialog", (d) => d.accept());
  return { ctx, page };
}

// ---------------------------------------------------------------------------
// S1: device pairing (real managed auth user on local GoTrue)
// ---------------------------------------------------------------------------
async function pairing(lang) {
  seed("none");
  const g = await actor(lang, U.g1);
  await goto(g.page, `/parent/children/${ATH.pair}/player`);
  await g.page.locator('[data-testid="open-pair"]').click();
  await g.page.waitForURL(/\/player\/pair$/);
  await g.page.locator('[data-testid="pair-consent"]').check();
  await g.page.locator('[data-testid="pair-create"]').click();
  await g.page.locator('[data-testid="pair-code"]').waitFor();
  const code = (await g.page.locator('[data-testid="pair-code"]').innerText()).trim();
  check(/^[A-HJ-NP-Z2-9]{4}-[A-HJ-NP-Z2-9]{4}$/.test(code), `[${lang}] pairing: guardian gets an 8-character code + QR`);
  await shot(g.page, `${lang}-pair-01-guardian-code`);

  // Phone, signed out: a wrong code first, then the real one typed as shown (with the dash).
  const p = await actor(lang, null);
  await goto(p.page, "/player/pair");
  await p.page.fill('[data-testid="pair-form"] input[name="code"]', "ZZZZ-ZZZZ");
  await p.page.click('[data-testid="pair-form"] button[type="submit"]');
  await p.page.waitForFunction(() => (document.querySelector('[data-testid="pair-error"]')?.textContent ?? "").length > 3);
  check(true, `[${lang}] pairing: unknown code -> "${(await p.page.textContent('[data-testid="pair-error"]')).trim()}"`);
  await p.page.fill('[data-testid="pair-form"] input[name="code"]', code);
  check((await p.page.inputValue('[data-testid="pair-form"] input[name="code"]')) === code.replace("-", ""), `[${lang}] pairing: code typed with the dash is kept whole (8 characters)`);
  await p.page.click('[data-testid="pair-form"] button[type="submit"]');
  await p.page.waitForURL(/\/player\/home/, { timeout: 60000 }).catch(() => null);
  check(/\/player\/home/.test(p.page.url()), `[${lang}] pairing: phone lands in the player app (${new URL(p.page.url()).pathname})`);
  check(await p.page.locator('[data-testid="week-strip"]').count() > 0, `[${lang}] pairing: home shows the week`);
  await shot(p.page, `${lang}-pair-02-phone-home`);
  const row = sql(`select pa.status || '|' || pa.method || '|' || coalesce(ap.email::text, '') || '|' || coalesce(pa.consent_version::text, '') || '|' || u.email
                     from public.player_accounts pa join auth.users u on u.id = pa.profile_id left join public.profiles ap on ap.id = pa.approved_by
                    where pa.athlete_id = '${ATH.pair}'`).split("|");
  check(row[0] === "active" && row[1] === "device" && row[2] === U.g1 && row[3] !== "", `[${lang}] pairing: account active, method device, approved_by guardian, consent v${row[3]}`);
  check(/\.invalid$/.test(row[4] ?? ""), `[${lang}] pairing: managed login has an undeliverable .invalid address`);
  check(Number(sql(`select count(*) from public.consent_acceptances where athlete_id = '${ATH.pair}' and status = 'accepted'`)) > 0, `[${lang}] pairing: consent row recorded`);
  // The same code cannot be used twice.
  const p2 = await actor(lang, null);
  await goto(p2.page, `/player/pair?code=${code}`);
  await p2.page.click('[data-testid="pair-form"] button[type="submit"]');
  await p2.page.waitForFunction(() => (document.querySelector('[data-testid="pair-error"]')?.textContent ?? "").length > 3);
  check(!/\/player\/home/.test(p2.page.url()), `[${lang}] pairing: a used code is refused on another phone`);
  // Lockout: 5 wrong codes per device, the 6th is locked.
  for (let i = 0; i < 6; i++) {
    await p2.page.fill('[data-testid="pair-form"] input[name="code"]', `ZZZZZZZ${"23456789"[i]}`);
    await p2.page.click('[data-testid="pair-form"] button[type="submit"]');
    await p2.page.waitForTimeout(700);
  }
  const lockMsg = (await p2.page.textContent('[data-testid="pair-error"]')).trim();
  check(/15|bloqu|lock|trop|too many/i.test(lockMsg), `[${lang}] pairing: device locked after repeated wrong codes ("${lockMsg}")`);
  await shot(p2.page, `${lang}-pair-03-locked`);
  // Guardian page now lists the phone (label is not the raw server UA).
  await goto(g.page, `/parent/children/${ATH.pair}/player`);
  const dev = await g.page.locator('[data-testid="devices"]').innerText().catch(() => "");
  check(dev.length > 0 && !/\bnode\b/.test(dev), `[${lang}] pairing: guardian sees the phone in the devices list (${dev.split("\n")[0] ?? ""})`);
  await shot(g.page, `${lang}-pair-04-guardian-devices`);
  for (const a of [g, p, p2]) await a.ctx.close();
}

// ---------------------------------------------------------------------------
// S2/S3: under-12 approval
// ---------------------------------------------------------------------------
async function under12(lang) {
  seed("none");
  const k = await actor(lang, U.kid);
  await goto(k.page, "/player/home");
  check(await k.page.locator('[data-testid="player-state-pending"]').isVisible(), `[${lang}] under-12: pending child sees the waiting screen`);
  const body = await text(k.page);
  check(!/QA Practice|QA Hall/.test(body), `[${lang}] under-12: no schedule data while pending`);
  const rs = rpcAs(U.kid, "public.player_schedule(current_date, current_date + 7)");
  check(rs.startsWith("ERR") || !/QA Practice/.test(rs), `[${lang}] under-12: player_schedule RPC gives nothing while pending (${rs.slice(0, 40)})`);
  await shot(k.page, `${lang}-u12-01-pending`);

  const g = await actor(lang, U.g1);
  await goto(g.page, "/parent/home");
  check(await g.page.locator('[data-testid="player-access-home"]').isVisible(), `[${lang}] under-12: parent home shows the approval card`);
  await g.page.locator('[data-testid="player-access-home"]').scrollIntoViewIfNeeded();
  await shot(g.page, `${lang}-u12-02-parent-card`);
  await goto(g.page, `/parent/children/${ATH.kid}/player`);
  await g.page.locator(`[data-testid="approve-${ATH.kid}"]`).click();
  await g.page.waitForFunction((id) => !document.querySelector(`[data-testid="approve-${id}"]`), ATH.kid, { timeout: 20000 }).catch(() => null);
  check(status(ATH.kid) === "active", `[${lang}] under-12: guardian approves (signed in) -> active`);
  const c = sql(`select coalesce(ap.email::text,'') || '|' || coalesce(pa.consent_version::text,'') || '|' || (pa.approved_at is not null)
                   from public.player_accounts pa left join public.profiles ap on ap.id = pa.approved_by where pa.athlete_id = '${ATH.kid}'`).split("|");
  check(c[0] === U.g1 && c[1] !== "" && c[2] === "true", `[${lang}] under-12: consent recorded (approver, version ${c[1]}, timestamp)`);
  await shot(g.page, `${lang}-u12-03-approved`);

  await goto(k.page, "/player/home");
  check(await k.page.locator('[data-testid="week-strip"]').count() > 0 && /QA Practice/.test(await text(k.page)), `[${lang}] under-12: child now sees the week`);
  await shot(k.page, `${lang}-u12-04-child-home`);
  for (const a of [k, g]) await a.ctx.close();
}

// ---------------------------------------------------------------------------
// 12-17: notice, signed-out revoke from the e-mail token, most-protective-wins
// ---------------------------------------------------------------------------
async function teen(lang) {
  seed("none");
  const t = await actor(lang, U.teen);
  await goto(t.page, "/player/home");
  check(await t.page.locator('[data-testid="week-strip"]').count() > 0, `[${lang}] 12-17: own-email login is active at once`);
  // The messaging cron sends the "now has a login" notice (in-app + e-mail) to every guardian.
  if (process.env.E2E_CRON_SECRET) {
    const r = await fetch(`${BASE}/api/messaging/cron`, { headers: { Authorization: `Bearer ${process.env.E2E_CRON_SECRET}` } });
    const j = await r.json().catch(() => ({}));
    const n = sql(`select count(distinct n.recipient_id) from public.notifications n join public.profiles p on p.id = n.recipient_id
                    where p.email::text in ('${U.g1}', '${U.g2}') and n.type::text = 'player_account_notice' and n.created_at > now() - interval '5 minutes'`);
    check(r.ok && n === "2", `[${lang}] 12-17: cron sends the "now has a login" notice to both guardians (cron ${JSON.stringify(j)}, in-app to ${n}/2)`);
    check(sql(`select guardians_notified_at is not null from public.player_accounts where athlete_id = '${ATH.teen}'`) === "t", `[${lang}] 12-17: notice marked sent (no double send)`);
  } else note(`[${lang}] E2E_CRON_SECRET not set: guardian notice not exercised`);
  const token = mintAccountToken(ATH.teen, "revoke", U.g1);
  const anon = await actor(lang, null);
  await goto(anon.page, `/consent/player/${token}`);
  const preview = await text(anon.page);
  check(/Tom/.test(preview) && !/Qateen|@|QA-MED/.test(preview), `[${lang}] 12-17: signed-out link shows club + first name only`);
  await shot(anon.page, `${lang}-teen-01-revoke-link`);
  await anon.page.locator('[data-testid="token-revoke"]').click();
  await anon.page.waitForFunction(() => !document.querySelector('[data-testid="token-revoke"]'), null, { timeout: 20000 }).catch(() => null);
  check(status(ATH.teen) === "revoked", `[${lang}] 12-17: revoke from the e-mail link while signed out -> revoked`);
  check(sql(`select count(*) from auth.sessions s join public.athletes a on a.player_profile_id = s.user_id where a.id = '${ATH.teen}'`) === "0", `[${lang}] 12-17: the child's sessions are deleted`);
  await shot(anon.page, `${lang}-teen-02-revoked`);
  // Re-using the link: no second action, neutral page.
  await goto(anon.page, `/consent/player/${token}`);
  check(!(await anon.page.locator('[data-testid="token-revoke"]').count()), `[${lang}] 12-17: the revoke link is single use`);

  // The child's phone: the old tab shows "paused" (session gone -> login, or the revoked screen).
  await goto(t.page, "/player/home");
  const paused = (await t.page.locator('[data-testid="player-state-revoked"]').count()) > 0 || /\/login/.test(t.page.url());
  check(paused, `[${lang}] 12-17: child's app is paused (${new URL(t.page.url()).pathname})`);
  forgetSession(U.teen);
  await signIn(t.page, U.teen).catch(() => null);
  await goto(t.page, "/player/home");
  check(await t.page.locator('[data-testid="player-state-revoked"]').isVisible(), `[${lang}] 12-17: signing in again shows the paused screen`);
  await shot(t.page, `${lang}-teen-03-child-paused`);

  // Guardian 2 cannot undo (UI + RPC); the revoking guardian (token = guardian 1) and an admin can.
  const g2 = await actor(lang, U.g2);
  await goto(g2.page, `/parent/children/${ATH.teen}/player`);
  check(!(await g2.page.locator(`[data-testid="approve-${ATH.teen}"]`).count()), `[${lang}] 12-17: second guardian gets no restore button`);
  await shot(g2.page, `${lang}-teen-04-guardian2`);
  const r2 = rpcAs(U.g2, `public.player_account_approve('${ATH.teen}')`);
  check(r2.startsWith("ERR") && status(ATH.teen) === "revoked", `[${lang}] 12-17: second guardian's approve RPC refused (${r2.slice(4, 60)})`);
  const ra = rpcAs(U.admin, `public.player_account_approve('${ATH.teen}')`);
  // Since 109860 an admin restores only through the assisted form naming the revoking
  // guardian (covered by e2e/player-admin-assisted.mjs); a plain admin approve is refused.
  check(ra.includes("ASSISTED_FORM_REQUIRED") && status(ATH.teen) === "revoked", `[${lang}] 12-17: plain admin restore refused, pause kept (${ra.slice(0, 40)})`);
  for (const a of [t, anon, g2]) await a.ctx.close();
}

const FLOWS = { pairing, under12, teen };
export { FLOWS, actor, rpcAs, shot, L };

if (process.env.E2E_NO_RUN !== "1") {
  const extra = await import("./player-portal-real-2.mjs");
  Object.assign(FLOWS, extra.flows({ actor, rpcAs, shot, L, status }));
  const selfpay = await import("./player-portal-real-3.mjs");
  Object.assign(FLOWS, selfpay.flows({ actor, rpcAs, shot, L, status }));
  try {
    for (const name of Object.keys(FLOWS)) {
      if (ONLY.length && !ONLY.includes(name)) continue;
      for (const lang of LANGS) {
        console.log(`\n== ${name} [${lang}]`);
        try { await FLOWS[name](lang); } catch (e) { check(false, `[${lang}] ${name}: unexpected error ${String(e?.message ?? e).split("\n")[0].slice(0, 200)}`); }
      }
    }
  } finally {
    await browser.close();
    seed("none");
  }
  process.exit(summary(`${OUT}/results.json`) ? 1 : 0);
}
void BASE; void CAMP; void FAMILY; void ORG; void PT_SERVICE; void TEAM; void noMoney; void note;
