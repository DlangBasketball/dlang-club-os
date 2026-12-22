#!/usr/bin/env node
/**
 * Player portal e2e seed driver (LOCAL STACK ONLY: GoTrue 127.0.0.1:54321,
 * Postgres 127.0.0.1:54322). Synthetic users and data only.
 *
 *   node scripts/e2e/seed-player-portal.mjs          # reset + seed (idempotent)
 *   node scripts/e2e/seed-player-portal.mjs undo     # remove all seeded rows and the qa.pp.* auth users
 *   SEED_REQUESTS=camp|none node scripts/e2e/seed-player-portal.mjs   # fewer pending requests (default both)
 *
 * 1. Creates the qa.pp.*@example.test auth users through the GoTrue admin API
 *    (password password123), reusing them when they exist.
 * 2. Runs scripts/e2e/seed-player-portal.sql (its undo section first).
 *    Athletes and the family are archived, not deleted, on undo: consent
 *    acceptances are immutable by design and reference them.
 * 3. Deletes the managed device logins (`.invalid`) that pairing created for
 *    the seeded athletes, and on `undo` the qa.pp.* users too.
 *
 * The service-role key is read from .env.local (or SUPABASE_SERVICE_ROLE_KEY)
 * and never printed. Refuses to run against anything but localhost; psql runs
 * inside the local db container (docker exec), as the SQL guard requires.
 */
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const MODE = process.argv[2] === "undo" ? "undo" : "seed";
const AUTH = process.env.SEED_AUTH_URL ?? "http://127.0.0.1:54321";
const PG = { host: process.env.PGHOST ?? "127.0.0.1", port: process.env.PGPORT ?? "54322", db: process.env.PGDATABASE ?? "postgres" };
if (!/^http:\/\/(127\.0\.0\.1|localhost):/.test(AUTH) || !/^(127\.0\.0\.1|localhost)$/.test(PG.host)) {
  console.error("seed-player-portal: local stack only");
  process.exit(2);
}

function serviceKey() {
  if (process.env.SUPABASE_SERVICE_ROLE_KEY) return process.env.SUPABASE_SERVICE_ROLE_KEY;
  const f = path.join(ROOT, ".env.local");
  const m = fs.existsSync(f) ? fs.readFileSync(f, "utf8").match(/^SUPABASE_SERVICE_ROLE_KEY=(.+)$/m) : null;
  if (!m) throw new Error("SUPABASE_SERVICE_ROLE_KEY not found (.env.local)");
  return m[1].trim().replace(/^["']|["']$/g, "");
}
const KEY = serviceKey();
const H = { apikey: KEY, Authorization: `Bearer ${KEY}`, "Content-Type": "application/json" };

export const QA_USERS = [
  "qa.pp.guardian1@example.test",
  "qa.pp.guardian2@example.test",
  "qa.pp.kid@example.test",
  "qa.pp.teen@example.test",
  "qa.pp.adult@example.test",
];

// psql runs INSIDE the local Supabase db container (unix socket), so the
// seed's guard (loopback / socket only) holds; it refuses any TCP connection
// from outside, including the published 54322 port.
const CONTAINER = process.env.SEED_DB_CONTAINER ?? execFileSync("docker", ["ps", "--filter", `publish=${PG.port}`, "--format", "{{.Names}}"])
  .toString().trim().split("\n")[0];
if (!CONTAINER || !/^supabase_db_[A-Za-z0-9_-]+$/.test(CONTAINER)) {
  console.error("seed-player-portal: local Supabase db container not found (docker ps --filter publish=" + PG.port + ")");
  process.exit(2);
}
const psql = (args, input) => execFileSync("docker", ["exec", "-i", CONTAINER, "psql", "-X", "-q", "-U", "postgres", "-d", PG.db, ...args],
  { input, stdio: ["pipe", "pipe", "inherit"] }).toString();
const sql = (q) => psql(["-At", "-c", q]).trim();

async function ensureUser(email) {
  const id = sql(`select id from auth.users where email = '${email}'`);
  if (id) return id;
  const r = await fetch(`${AUTH}/auth/v1/admin/users`, {
    method: "POST", headers: H,
    body: JSON.stringify({ email, password: "password123", email_confirm: true, user_metadata: { full_name: email.split("@")[0], locale: "fr" } }),
  });
  if (!r.ok) throw new Error(`create ${email}: HTTP ${r.status}`);
  return (await r.json()).id;
}
async function deleteUser(id) {
  const r = await fetch(`${AUTH}/auth/v1/admin/users/${id}`, { method: "DELETE", headers: H });
  if (!r.ok && r.status !== 404) throw new Error(`delete ${id}: HTTP ${r.status}`);
}

// Managed device logins of our athletes (linked now, or left behind by a revoke/unlink).
const managed = sql(`select distinct u.id from auth.users u
   where u.email like '%.invalid' and (
         u.id in (select profile_id from public.player_accounts where athlete_id::text like 'c0a0e2e0-%' and profile_id is not null)
      or u.id in (select player_profile_id from public.athletes where id::text like 'c0a0e2e0-%' and player_profile_id is not null)
      or u.raw_user_meta_data->>'full_name' in ('Zoe Q', 'Lina Q', 'Tom Q', 'Max Q'))`).split("\n").filter(Boolean);

if (MODE === "seed") for (const e of QA_USERS) await ensureUser(e);
process.stdout.write(psql(["-v", "local_ok=1", "-v", `mode=${MODE}`, "-v", `requests=${process.env.SEED_REQUESTS ?? "both"}`, "-f", "-"],
  fs.readFileSync(path.join(ROOT, "scripts/e2e/seed-player-portal.sql"))));
for (const id of managed) await deleteUser(id);
if (MODE === "undo") {
  for (const e of QA_USERS) {
    const id = sql(`select id from auth.users where email = '${e}'`);
    // A guardian who accepted a consent cannot be deleted (consent records are
    // immutable, their accepted_by FK cannot be nulled): such users are kept, inert.
    if (id) await deleteUser(id).catch(() => console.log(`kept ${e} (referenced by immutable consent records)`));
  }
}
console.log(`seed-player-portal ${MODE}: ok (${managed.length} managed login(s) removed)`);
