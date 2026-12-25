#!/usr/bin/env node
// ============================================================================
// Demo logins for the demo sandbox clubs (roadmap N21). STAGING / DEMO ONLY.
//
//   DEMO_TARGET=staging \
//   SUPABASE_URL=https://<staging-ref>.supabase.co SUPABASE_SERVICE_ROLE_KEY=... \
//   DEMO_LOGIN_DOMAIN=example.com \
//   node scripts/demo/create-demo-logins.mjs
//
// For each demo club (organizations.is_demo, reserved id range) it creates or
// updates one admin, one coach and one parent login:
//   demo-<role>+<club slug>@<DEMO_LOGIN_DOMAIN>
// with a NEW random password each run, records them in public.demo_logins,
// then resets each club (public.demo_reset_org) so the logins are linked.
// The passwords are printed ONCE to this console and stored nowhere else:
// keep them in the founder's password manager. Run it again to rotate them.
//
// Needs scripts/demo/seed-demo-clubs.sql to have run on the same project.
// ============================================================================
import { randomBytes } from "node:crypto";
import { createClient } from "@supabase/supabase-js";

const url = process.env.SUPABASE_URL ?? process.env.NEXT_PUBLIC_SUPABASE_URL;
const key = process.env.SUPABASE_SERVICE_ROLE_KEY;
const domain = (process.env.DEMO_LOGIN_DOMAIN ?? "example.com").trim().toLowerCase();
const ROLES = ["admin", "coach", "parent"];
const RESERVED = /^0de3[1-9]000-0000-4000-a000-000000000000$/;

function fail(msg) {
  console.error(`create-demo-logins: ${msg}`);
  process.exit(1);
}

if (process.env.DEMO_TARGET !== "staging") fail("set DEMO_TARGET=staging to confirm this is a staging / demo project (never production).");
if (process.env.APP_ENV === "production") fail("APP_ENV=production: refusing.");
if (!url || !key) fail("SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are required.");
if (!/^[a-z0-9.-]+\.[a-z]{2,}$/.test(domain)) fail("DEMO_LOGIN_DOMAIN is not a domain.");

const db = createClient(url, key, { auth: { autoRefreshToken: false, persistSession: false } });
console.log(`Target: ${new URL(url).host}`);

async function findUserByEmail(email) {
  for (let page = 1; page <= 50; page++) {
    const { data, error } = await db.auth.admin.listUsers({ page, perPage: 200 });
    if (error) throw error;
    const hit = data.users.find((u) => (u.email ?? "").toLowerCase() === email);
    if (hit) return hit;
    if (data.users.length < 200) return null;
  }
  return null;
}

const { data: orgs, error: orgErr } = await db.from("organizations").select("id, slug, name").eq("is_demo", true).order("slug");
if (orgErr) fail(orgErr.message);
const demoOrgs = (orgs ?? []).filter((o) => RESERVED.test(o.id));
if (!demoOrgs.length) fail("no demo clubs found: run scripts/demo/seed-demo-clubs.sql first.");

const out = [];
for (const org of demoOrgs) {
  for (const role of ROLES) {
    const email = `demo-${role}+${org.slug}@${domain}`;
    const password = randomBytes(15).toString("base64url");
    const { data: link } = await db.from("demo_logins").select("user_id").eq("org_id", org.id).eq("role", role).maybeSingle();
    let userId = link?.user_id ?? null;
    if (userId) {
      const { error } = await db.auth.admin.updateUserById(userId, { email, password, email_confirm: true });
      if (error) fail(`${email}: ${error.message}`);
    } else {
      const created = await db.auth.admin.createUser({ email, password, email_confirm: true, user_metadata: { full_name: `Demo ${role}` } });
      if (created.error) {
        const existing = await findUserByEmail(email);
        if (!existing) fail(`${email}: ${created.error.message}`);
        userId = existing.id;
        const { error } = await db.auth.admin.updateUserById(userId, { password, email_confirm: true });
        if (error) fail(`${email}: ${error.message}`);
      } else {
        userId = created.data.user.id;
      }
      const { error } = await db.from("demo_logins").upsert({ user_id: userId, org_id: org.id, role }, { onConflict: "user_id" });
      if (error) fail(`demo_logins ${email}: ${error.message}`);
    }
    out.push({ club: org.name, role, email, password });
  }
  const { error } = await db.rpc("demo_reset_org", { p_org: org.id });
  if (error) fail(`reset ${org.slug}: ${error.message}`);
}

console.log("\nDemo logins (shown once; store them in the password manager):\n");
for (const r of out) console.log(`${r.club.padEnd(34)} ${r.role.padEnd(7)} ${r.email.padEnd(48)} ${r.password}`);
console.log("\nPassword sign-in needs NEXT_PUBLIC_AUTH_PASSWORD_LOGIN=true (staging only).");
