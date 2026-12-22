/**
 * Player portal real flows, part 3 (migration 20250420109900, founder decisions
 * 2026-12-22): self-booking and self-pay for camps AND private 1-on-1 training,
 * the per-child guardian switch ("most protective wins"), the admin assisted
 * form, the monthly limit, split approvals, "pay only my own". Loaded by
 * e2e/player-portal-real.mjs. Synthetic data only; local stack only.
 *
 * Card / TWINT checkout itself needs a Stripe test account (staging): locally
 * "Pay now" must answer with the translated "online payment unavailable"
 * message and never charge anything.
 */
import { ATH, CAMP, FAMILY, ORG, U, check, goto, note, seed, sql, text } from "./lib/pp.mjs";

const PRIVATE = "c0a0e2e0-0000-4000-8000-0000000000d2";

export function flows({ actor, rpcAs, shot, L }) {
  const notifs = (type) => sql(`select count(*) from public.notifications n join auth.users u on u.id = n.recipient_id
                                 where n.type::text = '${type}' and u.email in ('${U.g1}', '${U.g2}')`);

  // -------------------------------------------------------------------------
  // Teen (14, default on): camp day-pick + private 1-on-1 booked at once,
  // family invoice, guardians' copy, "Pay now" for his own item only.
  // -------------------------------------------------------------------------
  async function selfbook(lang) {
    seed("none");
    const t = await actor(lang, U.teen);
    await goto(t.page, "/player/book/camps");
    const card = t.page.locator('[data-testid="camp-card"]').filter({ hasText: "QA Portal Camp" });
    check(await card.locator('[data-testid="camp-book-self"]').count() === 1 && await card.locator('[data-testid="camp-ask"]').count() === 0,
      `[${lang}] camp: a 14-year-old sees "Book" (self-booking on by default from 13)`);
    await card.locator("select").selectOption({ label: "QA Pick 2 days" });
    const days = card.locator('[data-testid="camp-days"] input[type="checkbox"]');
    await days.nth(1).check({ force: true });
    await days.nth(3).check({ force: true });
    await shot(t.page, `${lang}-self-01-camp-book`);
    await card.locator('[data-testid="camp-book-self"]').click();
    await card.getByText(L(lang, "Booked. Your place is held", "Réservé. Ta place est réservée")).waitFor({ timeout: 20000 })
      .then(() => check(true, `[${lang}] camp: booked at once`), () => check(false, `[${lang}] camp: booked at once`));
    const reg = sql(`select r.status || '|' || r.guardian_consent_status || '|' || coalesce(array_length(r.camp_days, 1), 0) || '|' ||
                            coalesce(i.family_id::text, '') || '|' || coalesce(i.payer_kind, '') || '|' || i.total_chf || '|' || i.currency || '|' ||
                            (select count(*) from public.payments p where p.invoice_id = i.id) || '|' ||
                            (select count(*) from public.payment_plans pp where pp.invoice_id = i.id)
                       from public.registrations r join public.invoices i on i.id = r.invoice_id
                      where r.athlete_id = '${ATH.teen}' and r.camp_edition_id = '${CAMP.edition}' and r.status <> 'cancelled'`).split("|");
    check(reg[1] === "accepted" && reg[2] === "2", `[${lang}] camp: 2 picked days held, as for a parent booking (${reg.slice(0, 3).join(" ")})`);
    check(reg[3] === FAMILY && reg[4] === "family", `[${lang}] camp: invoice on the FAMILY account, never the minor (${reg[4]})`);
    check(Number(reg[5]) === 110 && reg[6] === "CHF", `[${lang}] camp: invoice = day-pick price, record currency (${reg[5]} ${reg[6]})`);
    check(reg[7] === "0" && reg[8] === "0", `[${lang}] camp: nothing charged automatically (payments ${reg[7]}, plans ${reg[8]})`);
    const gcr = sql(`select count(*) filter (where self_booked_at is not null and status = 'accepted' and accepted_by is null) from public.guardian_consent_requests where athlete_id = '${ATH.teen}'`);
    check(gcr === "1", `[${lang}] camp: the request is accepted by the self-booking rule (no guardian named)`);

    // Private 1-on-1 from the coach's availability.
    await goto(t.page, "/player/book/training");
    const priv = t.page.locator('[data-testid="pt-private"]').filter({ hasText: "QA Private 1-on-1" });
    check(await priv.count() === 1, `[${lang}] 1-on-1: the private service lists the coach's bookable times`);
    const slotText = await text(t.page);
    check(!/Qakid|Qaadult|Qapair/.test(slotText), `[${lang}] 1-on-1: no other player is named`);
    await shot(t.page, `${lang}-self-02-private`);
    await priv.locator('[data-testid="pt-book-self"]').first().click();
    let bk = "";
    for (let i = 0; i < 20 && !bk; i++) {
      await t.page.waitForTimeout(500);
      bk = sql(`select b.status || '|' || b.guardian_consent_status || '|' || coalesce(b.payer_id::text, 'family') from public.training_bookings b
                 join public.guardian_consent_requests c on b.id = any(c.booking_ids)
                where b.athlete_id = '${ATH.teen}' and b.service_id = '${PRIVATE}' and c.self_booked_at is not null`);
    }
    check(bk === "requested|accepted|family", `[${lang}] 1-on-1: booked, the coach confirms the time, the family pays (${bk})`);

    // Capacity: the same slot cannot be taken twice (individual service, capacity 1).
    const slot = sql(`select slot_start from public.training_bookings where athlete_id = '${ATH.teen}' and service_id = '${PRIVATE}' limit 1`);
    const again = rpcAs(U.adult, `public.player_request_training(jsonb_build_object('service_id', '${PRIVATE}', 'coach_id', '00000000-0000-0000-0000-000000000011',
                                   'starts_at', '${slot}'::timestamptz, 'token_hash', encode(sha256(random()::text::bytea), 'hex')), gen_random_uuid())`);
    check(again.startsWith("ERR") && !/TOKEN|INVALID_INPUT|syntax/.test(again), `[${lang}] 1-on-1: the coach's slot is not offered twice (${again.slice(0, 80)})`);

    // Player: own amount + Pay now (locally no Stripe: a translated "unavailable", nothing charged).
    await goto(t.page, "/player/book");
    const pay = t.page.locator('[data-testid="pay-own"]');
    check(await pay.count() === 1 && /110[.,]00/.test(await pay.first().innerText()), `[${lang}] player sees "Pay now" with the amount of his OWN booking only`);
    await shot(t.page, `${lang}-self-03-pay-now`);
    await pay.locator('[data-testid="pay-now"]').click();
    await t.page.waitForTimeout(3000);
    if (/checkout\.stripe\.com/.test(t.page.url())) check(true, `[${lang}] Pay now opens the club's Stripe checkout`);
    else {
      const msg = await pay.innerText().catch(() => "");
      check(/payment|paiement/i.test(msg), `[${lang}] Pay now without Stripe locally: translated message, nothing charged`);
      note(`[${lang}] card/TWINT checkout + webhook need staging (Stripe test mode)`);
    }
    check(sql(`select count(*) from public.payments p join public.registrations r on r.invoice_id = p.invoice_id where r.athlete_id = '${ATH.teen}'`) === "0",
      `[${lang}] no payment recorded without the checkout`);

    // Pay only my own: another family invoice of the same child is refused server-side.
    const famInv = sql(`insert into public.invoices (org_id, number, family_id, athlete_id, description, status, due_date, currency, total_chf)
                        values ('${ORG}', 'QA-SB-${lang}-' || floor(random()*1e6)::int, '${FAMILY}', '${ATH.teen}', 'QA synthetic membership', 'sent', current_date + 14, 'CHF', 99)
                        returning id`).split("\n")[0];
    const own = rpcAs(U.teen, `public.player_invoice_payable('${famInv}')`);
    check(own.startsWith("ERR") && /NOT_FOUND/.test(own), `[${lang}] pay only own: a family invoice he did not self-book is refused (${own.slice(0, 60)})`);
    const other = rpcAs(U.adult, `public.player_invoice_payable((select invoice_id from public.registrations where athlete_id = '${ATH.teen}' and camp_edition_id = '${CAMP.edition}' and status <> 'cancelled' limit 1))`);
    check(other.startsWith("ERR"), `[${lang}] pay only own: another player cannot pay the teen's booking (${other.slice(0, 60)})`);
    sql(`delete from public.invoices where id = '${famInv}'`);

    // Guardians: in-app copy (first name only) + the inbox badge.
    await t.page.waitForTimeout(3000);
    check(Number(notifs("player_self_booked")) >= 2, `[${lang}] both guardians get the self-booking copy in the app (${notifs("player_self_booked")})`);
    const body = sql(`select string_agg(n.title || ' ' || n.body, ' / ') from public.notifications n join auth.users u on u.id = n.recipient_id
                       where n.type::text = 'player_self_booked' and u.email = '${U.g1}'`);
    check(/Tom/.test(body) && !/Qateen/.test(body), `[${lang}] the copy names the first name only`);
    const g = await actor(lang, U.g1);
    await goto(g.page, "/parent/requests");
    check(await g.page.locator('[data-testid="self-booked-badge"]').count() >= 1, `[${lang}] parent inbox: "Booked by your child", no decision needed`);
    await shot(g.page, `${lang}-self-04-parent-inbox`);
    for (const a of [t, g]) await a.ctx.close();
  }

  // -------------------------------------------------------------------------
  // One guardian switches it off; the other cannot switch it back on; the
  // admin assisted form can name only the guardian who switched it off.
  // -------------------------------------------------------------------------
  async function selfoff(lang) {
    seed("none");
    const g2 = await actor(lang, U.g2);
    await goto(g2.page, `/parent/children/${ATH.teen}/player`);
    const sw = g2.page.locator('[data-testid="self-booking-switch"]');
    check(await sw.isChecked(), `[${lang}] parent child page: "Allow Tom to book and pay in the app" is on by default (14)`);
    // Controlled switch: it flips once the server answered (confirm dialog accepted by the actor).
    await sw.click();
    await g2.page.locator('[data-testid="self-booking-msg"]').filter({ hasText: /\S/ }).waitFor({ timeout: 15000 }).catch(() => null);
    check(sql(`select coalesce(allowed::text, 'null') from public.player_self_booking_permissions where athlete_id = '${ATH.teen}'`) === "false",
      `[${lang}] guardian B switches it off`);
    await shot(g2.page, `${lang}-off-01-guardian-b-off`);

    const g1 = await actor(lang, U.g1);
    await goto(g1.page, `/parent/children/${ATH.teen}/player`);
    const sw1 = g1.page.locator('[data-testid="self-booking-switch"]');
    check(!(await sw1.isChecked()) && await sw1.isDisabled(), `[${lang}] guardian A sees it off and locked`);
    check(/(another parent|autre parent)/i.test(await g1.page.locator('[data-testid="self-booking-note"]').innerText()), `[${lang}] guardian A is told another parent switched it off`);
    await shot(g1.page, `${lang}-off-02-guardian-a-locked`);
    const r = rpcAs(U.g1, `public.guardian_self_booking_set('${ATH.teen}', true)`);
    check(/SELF_BOOKING_OFF_BY_OTHER/.test(r), `[${lang}] most protective wins: guardian A cannot switch it back on (${r.slice(0, 60)})`);

    // The teen now asks again.
    const t = await actor(lang, U.teen);
    await goto(t.page, "/player/book/camps");
    const card = t.page.locator('[data-testid="camp-card"]').filter({ hasText: "QA Portal Camp" });
    check(await card.locator('[data-testid="camp-ask"]').count() === 1, `[${lang}] switched off: the teen sees "Ask my parent" again`);

    // Admin assisted form: only guardian B can be named to switch it back on.
    // (The seed re-creates the family every run; the 24 h rule of 109870 would
    // refuse both guardians: they joined "3 days ago" for this step, local only.)
    sql(`update public.family_members set created_at = now() - interval '3 days' where family_id = '${FAMILY}'`);
    const ad = await actor(lang, U.admin);
    await goto(ad.page, `/admin/athletes/${ATH.teen}`);
    const sec = ad.page.locator('[data-testid="admin-player-self-booking"]');
    await sec.locator("summary").click().catch(() => null);
    const g1Id = sql(`select id from auth.users where email = '${U.g1}'`);
    const g2Id = sql(`select id from auth.users where email = '${U.g2}'`);
    const sel = sec.locator('[data-testid="admin-self-booking-guardian"]');
    check(await sel.locator(`option[value="${g1Id}"]`).isDisabled() && !(await sel.locator(`option[value="${g2Id}"]`).isDisabled()),
      `[${lang}] admin form: only the guardian who switched it off can be named`);
    const bad = rpcAs(U.admin, `public.player_self_booking_admin_set('${ATH.teen}', '${g1Id}', true, 'phone', current_date, true)`);
    check(/SELF_BOOKING_OFF_BY_OTHER/.test(bad), `[${lang}] admin naming guardian A is refused server-side`);
    await sel.selectOption(g2Id);
    await sec.locator('[data-testid="admin-self-booking-check"]').check();
    await shot(ad.page, `${lang}-off-03-admin-form`);
    await sec.locator('[data-testid="admin-self-booking-submit"]').click();
    await ad.page.waitForTimeout(2500);
    check(sql(`select allowed || '|' || set_via || '|' || (recorded_by is not null) from public.player_self_booking_permissions where athlete_id = '${ATH.teen}'`) === "true|admin_assisted|true",
      `[${lang}] admin + guardian B's confirmation switches it back on (who / how recorded)`);
    check(sql(`select count(*) from public.audit_logs where action like 'player.self_booking.%' and target_id = '${ATH.teen}' and created_at > now() - interval '5 minutes'`) !== "0",
      `[${lang}] every change is audit-logged`);
    for (const a of [g2, g1, t, ad]) await a.ctx.close();
  }

  // -------------------------------------------------------------------------
  // Monthly limit: above it the request goes to the guardians; another
  // guardian cannot raise it.
  // -------------------------------------------------------------------------
  async function selflimit(lang) {
    seed("none");
    const g1 = await actor(lang, U.g1);
    await goto(g1.page, `/parent/children/${ATH.teen}/player`);
    await g1.page.fill('[data-testid="self-booking-limit"]', "100");
    await g1.page.click('[data-testid="self-booking-limit-save"]');
    await g1.page.waitForTimeout(2000);
    check(sql(`select monthly_limit from public.player_self_booking_permissions where athlete_id = '${ATH.teen}'`) === "100.00", `[${lang}] guardian A sets a 100 CHF monthly limit`);
    await shot(g1.page, `${lang}-limit-01-set`);
    const raise = rpcAs(U.g2, `public.guardian_self_booking_limit('${ATH.teen}', 1000)`);
    check(/LIMIT_SET_BY_OTHER/.test(raise), `[${lang}] guardian B cannot raise A's limit`);

    const t = await actor(lang, U.teen);
    await goto(t.page, "/player/book");
    check(await t.page.locator('[data-testid="self-limit-note"]').count() === 1 && !/100[.,]00|CHF/.test(await t.page.locator('[data-testid="self-limit-note"]').innerText()),
      `[${lang}] the teen knows there is a limit, never its amount`);
    await goto(t.page, "/player/book/camps");
    const card = t.page.locator('[data-testid="camp-card"]').filter({ hasText: "QA Portal Camp" });
    await card.locator('[data-testid="camp-book-self"]').click();   // whole week 250 > 100
    await card.getByText(L(lang, "above your monthly limit", "au-delà de ta limite mensuelle")).waitFor({ timeout: 20000 })
      .then(() => check(true, `[${lang}] above the limit: the request goes to the guardians (place held)`), () => check(false, `[${lang}] above the limit: the request goes to the guardians`));
    check(sql(`select count(*) from public.guardian_consent_requests where athlete_id = '${ATH.teen}' and status = 'pending' and self_booked_at is null`) === "1",
      `[${lang}] above the limit: pending for a guardian, no invoice yet`);
    await shot(t.page, `${lang}-limit-02-asked`);
    for (const a of [g1, t]) await a.ctx.close();
  }

  // -------------------------------------------------------------------------
  // Camp + guardian-only forms: an 18+ player without the club's required
  // forms on file gets the place held; the forms go to the family.
  // -------------------------------------------------------------------------
  async function campforms(lang) {
    seed("none");
    const missing = sql(`select count(*) from public.consent_forms f where f.org_id = '${ORG}' and f.is_active and f.is_required
                          and not exists (select 1 from public.consent_acceptances ca where ca.athlete_id = '${ATH.adult}' and ca.consent_form_id = f.id and ca.status = 'accepted')`);
    if (missing === "0") { note(`[${lang}] campforms: the adult already has every form on file in this database`); return; }
    const before = sql(`select count(*) from public.consent_acceptances where athlete_id = '${ATH.adult}'`);
    const a = await actor(lang, U.adult);
    await goto(a.page, "/player/book/camps");
    const card = a.page.locator('[data-testid="camp-card"]').filter({ hasText: "QA Portal Camp" });
    check(await card.locator('[data-testid="camp-book-self"]').count() === 1, `[${lang}] 18+: camp shows "Book"`);
    await card.locator('[data-testid="camp-book-self"]').click();
    await a.page.waitForTimeout(3000);
    const r = sql(`select r.status || '|' || r.guardian_consent_status || '|' || (r.invoice_id is null) from public.registrations r
                    where r.athlete_id = '${ATH.adult}' and r.camp_edition_id = '${CAMP.edition}' and r.status <> 'cancelled'`);
    check(r === "pending|awaiting|true", `[${lang}] forms missing: the place is held, no invoice, the family completes the forms (${r})`);
    check(sql(`select count(*) from public.consent_acceptances where athlete_id = '${ATH.adult}'`) === before, `[${lang}] the player signed nothing`);
    await shot(a.page, `${lang}-forms-01-held`);
    await a.ctx.close();
  }

  return { selfbook, selfoff, selflimit, campforms };
}
