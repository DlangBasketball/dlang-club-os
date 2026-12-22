// Copy of the coordinator's regression check (scratchpad e2e/), BASE from E2E_BASE_URL. Synthetic data only.
// Round 3 checks on the LOCAL app + LOCAL Supabase (synthetic data only).
import { createRequire } from "module"; const require = createRequire(import.meta.url); const { chromium, devices } = require(require.resolve("playwright", { paths: [process.env.PWROOT] }));
import { execSync } from "child_process";
const BASE = process.env.E2E_BASE_URL ?? "http://localhost:3000", SHOTS = process.env.SHOTS; let n = 0; const R = [];
const sql = (q) => execSync(`PGPASSWORD=postgres psql -h 127.0.0.1 -p 54322 -U postgres -d postgres -Atc "${q.replace(/"/g, '\\"')}"`).toString().trim();
const log = (ok, w, d = "") => { R.push(ok); console.log(`${ok ? "PASS" : "FAIL"} ${w}${d ? " — " + d : ""}`); };
const b = await chromium.launch();
async function go(p, u) { await p.goto(BASE + u); await p.waitForLoadState("networkidle").catch(() => {}); await p.waitForTimeout(300); }
async function as(email, phone) {
  const ctx = await b.newContext({ ...(phone ? devices["iPhone 13"] : { viewport: { width: 1360, height: 900 } }), locale: "en-GB" });
  await ctx.addCookies([{ name: "locale", value: "en", url: BASE }]);
  const p = await ctx.newPage(); p.on("pageerror", (e) => console.log("  [pageerror] " + e.message.slice(0, 160)));
  await go(p, "/login"); await p.fill("#email", email); await p.fill("#password", "password123"); await p.click('button[type="submit"]');
  await p.waitForURL((u) => !u.pathname.startsWith("/login"));
  await p.getByRole("button", { name: /^Necessary only$/ }).click({ timeout: 3000 }).catch(() => {});
  return { ctx, p };
}
const shot = async (p, name) => { n++; await p.waitForTimeout(250); await p.screenshot({ path: `${SHOTS}/${String(n).padStart(2, "0")}-${name}.png` }); };
const body = async (p) => (await p.locator("body").innerText()).replace(/\s+/g, " ");
const U12B = "ee000000-0000-4000-8000-000000000001";
sql("delete from invoice_items where invoice_id in (select id from invoices where activity='club_membership')");
sql("delete from payment_plan_installments where plan_id in (select id from payment_plans where invoice_id in (select id from invoices where activity='club_membership'))");
sql("delete from payment_plans where invoice_id in (select id from invoices where activity='club_membership')");
sql("delete from invoices where activity='club_membership'"); sql("delete from membership_payers"); sql("delete from memberships");
sql("update teams set season_fee=null");
sql(`delete from team_memberships where team_id='${U12B}' and athlete_id in (select id from athletes where first_name='Mia')`);
try {
  // 1. Admin sets a season fee on U12 Boys.
  let { ctx, p } = await as("admin@dlang.test", false);
  await go(p, `/admin/teams/${U12B}/edit`);
  await p.fill("#t-fee", "900"); await shot(p, "team-fee");
  await p.getByRole("button", { name: /^Save/ }).first().click();
  await p.waitForTimeout(1500);
  log(sql(`select season_fee from teams where id='${U12B}'`) === "900.00", "Team season fee saved", sql(`select season_fee from teams where id='${U12B}'`));
  log(await p.getByRole("button", { name: "Back" }).isVisible(), "Back button on admin sub-page");
  await go(p, "/admin/dashboard");
  log((await p.getByRole("button", { name: "Back" }).count()) === 0, "No back button on admin home");
  // 2. Roster sync: preview then link.
  await go(p, "/admin/memberships");
  await p.getByRole("button", { name: /Check rosters/i }).click(); await p.waitForTimeout(1500); await shot(p, "roster-preview");
  let t = await body(p);
  log(/Leo/.test(t) && /Noah/.test(t), "Preview lists the U12 Boys players");
  log(sql("select count(*) from memberships") === "0", "Preview creates nothing");
  await p.getByRole("button", { name: /^Link \d+/ }).click(); await p.waitForTimeout(2500); await shot(p, "roster-linked");
  const cnt = sql("select count(*) from memberships where kind='season_fee'");
  log(cnt === "2", "Two season memberships created", cnt);
  log(sql("select count(*) from invoices where activity='club_membership' and status='sent'") === "1", "One membership invoice (Noah); Leo's programme already billed him, so no second invoice");
  log(sql("select m.agreed_fee from memberships m join athletes a on a.id=m.athlete_id where a.first_name='Leo'") === "0.00", "Leo linked free (billed by programme)");
  log(sql("select count(*) from payments p join invoices i on i.id=p.invoice_id where i.activity='club_membership'") === "0", "No payment taken");
  await go(p, "/admin/memberships"); t = await body(p);
  log(/Leo/.test(t) && /Noah/.test(t), "Membership page lists the new members");
  // 3. Placing a player on a team with a fee creates the membership automatically.
  const mia = sql("select a.id from athletes a where a.first_name='Mia' limit 1");
  sql(`insert into team_memberships(org_id,team_id,athlete_id,status) values ('00000000-0000-0000-0000-000000000001','${U12B}','${mia}','active') on conflict do nothing`);
  log(sql(`select count(*) from memberships where athlete_id='${mia}'`) === "1", "Team placement auto-creates the membership");
  // 4. Finance shows sponsored total.
  await go(p, "/admin/finance"); await shot(p, "finance");
  t = await body(p);
  log(/Sponsored/.test(t) && /Sponsored players/.test(t), "Finance shows the Sponsored card and table");
  await ctx.close();
  // 5. Parent: Next up + one-tap RSVP, back button.
  ({ ctx, p } = await as("parent1@dlang.test", true));
  await go(p, "/parent/home"); await shot(p, "parent-home");
  t = await body(p);
  log(/Next up/i.test(t), "Parent home shows 'Next up'");
  log((await p.getByRole("button", { name: "Back" }).count()) === 0, "No back button on parent home");
  const before = Number(sql("select count(*) from event_rsvps"));
  await p.getByRole("button", { name: /^Going/ }).first().click(); await p.waitForTimeout(1500);
  log(Number(sql("select count(*) from event_rsvps")) >= before && sql("select count(*) from event_rsvps where status='going'") !== "0", "Parent tapped Going and it saved");
  await go(p, "/parent/schedule"); await shot(p, "parent-schedule");
  log(await p.getByRole("button", { name: "Back" }).isVisible(), "Back button on parent schedule");
  await p.getByRole("button", { name: "Back" }).click(); await p.waitForTimeout(1200);
  log(new URL(p.url()).pathname === "/parent/home", "Back returns to the previous page", p.url());
  await ctx.close();
  // 6. Coach home: schedule practice button.
  ({ ctx, p } = await as("derrick@dlang.test", true));
  await go(p, "/coach"); await shot(p, "coach-home");
  log(await p.getByRole("link", { name: /Schedule practice/ }).isVisible(), "Coach home has 'Schedule practice'");
  await ctx.close();
} catch (e) { log(false, "crash", e.message.slice(0, 300)); }
await b.close();
console.log(`${R.filter(Boolean).length}/${R.length} passed`);
