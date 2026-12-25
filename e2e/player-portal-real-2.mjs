/**
 * Player portal real flows, part 2 (requests + payer, 18+, messaging,
 * privacy, cross-tenant, flag off). Loaded by e2e/player-portal-real.mjs.
 */
import {
  ATH, BASE, CAMP, FAMILY, ORG, PT_SERVICE, TEAM, U, check, goto, noMoney, note, seed, sql, text,
} from "./lib/pp.mjs";

export function flows({ actor, rpcAs, shot, L }) {
  // -------------------------------------------------------------------------
  // S5/S6: the minor asks; the guardian approves and pays / declines with a note
  // -------------------------------------------------------------------------
  async function requests(lang) {
    seed("none");
    // Founder decision 2026-12-22: a 14-year-old books himself by default (13+).
    // This flow is the "ask my parent" path: guardian A switches self-booking off first.
    const off = rpcAs(U.g1, `public.guardian_self_booking_set('${ATH.teen}', false)`);
    check(off.startsWith("OK:") && /"allowed": false/.test(off), `[${lang}] guardian A switches self-booking off for the teen (${off.slice(0, 80)})`);
    const t = await actor(lang, U.teen);
    await goto(t.page, "/player/book/camps");
    const card = t.page.locator('[data-testid="camp-card"]').filter({ hasText: "QA Portal Camp" });
    // Day-pick option: pick 2 days, then ask.
    await card.locator("select").selectOption({ label: "QA Pick 2 days" });
    const days = card.locator('[data-testid="camp-days"] input[type="checkbox"]');
    check(await days.count() === 5, `[${lang}] camp: day-pick option shows the 5 camp weekdays`);
    const ask = card.getByRole("button", { name: L(lang, "Ask my parent", "Demander à mon parent") });
    check(await ask.isDisabled(), `[${lang}] camp: Ask is disabled until 2 days are picked`);
    await days.nth(0).check({ force: true });
    await days.nth(2).check({ force: true });
    await shot(t.page, `${lang}-req-01-camp-daypick`);
    await ask.click();
    await card.getByText(L(lang, "Sent! Your parent has been asked.", "Envoyé ! Ton parent a été prévenu.")).waitFor({ timeout: 15000 })
      .then(() => check(true, `[${lang}] camp: Ask my parent (2 picked days) -> sent`), () => check(false, `[${lang}] camp: Ask my parent (2 picked days) -> sent`));
    const reg = sql(`select coalesce(array_length(camp_days, 1), 0) || '|' || guardian_consent_status from public.registrations
                      where athlete_id = '${ATH.teen}' and camp_edition_id = '${CAMP.edition}' and status <> 'cancelled'`);
    check(reg.startsWith("2|"), `[${lang}] camp: hold stored with the 2 picked days (${reg})`);
    check(noMoney(await text(t.page)), `[${lang}] camp: no currency string on the player screen`);
    await goto(t.page, "/player/book");
    check(noMoney(await text(t.page)), `[${lang}] book: no currency string on the player screen`);
    await shot(t.page, `${lang}-req-02-player-waiting`);

    const g = await actor(lang, U.g1);
    await goto(g.page, "/parent/requests");
    const rqId = await g.page.locator('[data-testid^="request-"]').filter({ has: g.page.locator('[data-testid="approve-request"]') }).first().getAttribute("data-testid");
    const rq = g.page.locator(`[data-testid="${rqId}"]`);
    check(/CHF/.test(await rq.innerText()), `[${lang}] guardian sees the price (Intl, record currency)`);
    await shot(g.page, `${lang}-req-03-guardian-inbox`);
    // Tick the required consents, approve.
    for (const b of await rq.locator('input[type="checkbox"]').all()) await b.check();
    await rq.locator('[data-testid="approve-request"]').click();
    await rq.locator('[data-testid="pay-invoice"]').waitFor({ timeout: 20000 }).catch(() => null);
    check(await rq.locator('[data-testid="pay-invoice"]').isVisible(), `[${lang}] approve -> "Pay the invoice"`);
    await shot(g.page, `${lang}-req-04-approved`);
    const inv = sql(`select i.id || '|' || coalesce(i.family_id::text, '') || '|' || coalesce(i.payer_profile_id::text, '') || '|' || coalesce(i.payer_kind, '')
                       || '|' || coalesce(i.billing_entity_id::text, '') || '|' || i.currency || '|' || i.total_chf || '|' || coalesce(pp.email::text, '')
                       from public.invoices i join public.registrations r on r.invoice_id = i.id
                       left join public.profiles pp on pp.id = i.payer_profile_id
                      where r.athlete_id = '${ATH.teen}' and r.camp_edition_id = '${CAMP.edition}'`).split("|");
    const teenId = sql(`select id from auth.users where email = '${U.teen}'`);
    check(inv[1] === FAMILY, `[${lang}] invoice issued to the family (${inv[1] === FAMILY ? "QA family" : inv[1]})`);
    check(inv[2] !== teenId && !/qa\.pp\.teen/.test(inv[7] ?? ""), `[${lang}] invoice payer is never the minor (payer ${inv[7] || inv[3] || "family default"})`);
    const ent = inv[4] ? sql(`select name || '|' || accepts_online_payments from public.billing_entities where id = '${inv[4]}'`) : "";
    check(ent.endsWith("|true"), `[${lang}] invoice routed to a billing entity that takes card/TWINT (${ent.split("|")[0] || "none"})`);
    check(inv[5] === "CHF" && Number(inv[6]) === 110, `[${lang}] invoice amount = day-pick option, record currency (${inv[6]} ${inv[5]})`);
    // The refresh after approval moves the request into the history: the pay link must survive it.
    await g.page.waitForLoadState("networkidle");
    await g.page.waitForTimeout(1500);
    const payBtn = rq.locator('[data-testid="pay-invoice"]');
    check(await payBtn.isVisible(), `[${lang}] after the refresh the approved request still offers "Pay the invoice"`);
    await payBtn.click({ timeout: 10000 }).catch(async (e) => {
      const info = await payBtn.evaluate((el) => { const r = el.getBoundingClientRect(); const top = document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2); return `${Math.round(r.y)} ${top?.outerHTML.slice(0, 200)}`; }).catch((x) => String(x));
      console.log(`  pay click failed: ${String(e.message).split("\n")[0]} :: ${info}`);
      throw e;
    });
    await g.page.waitForURL(/\/parent\/invoices\//, { timeout: 30000 });
    await g.page.waitForLoadState("networkidle");
    await g.page.getByText(/TWINT/i).first().waitFor({ timeout: 30000 }).catch(() => null);
    const payTxt = await text(g.page);
    check(/110[.,]00/.test(payTxt), `[${lang}] guardian opens the family invoice (balance due shown)`);
    if (/TWINT/i.test(payTxt)) check(/card|carte|Karte/i.test(payTxt), `[${lang}] invoice page offers card and TWINT`);
    else note(`[${lang}] invoice page shows no card/TWINT here: the local stack has no Stripe account (methodsForInvoice). Card/TWINT checkout + webhook need staging (Stripe test mode)`);
    await shot(g.page, `${lang}-req-05-invoice`);
    await goto(t.page, "/player/book");
    const st = await t.page.locator('[data-testid="request-list"] li').first().getAttribute("data-status");
    check(st === "awaiting_payment", `[${lang}] player sees "approved, waiting for payment" (${st})`);
    check(noMoney(await text(t.page)), `[${lang}] player: still no amount after approval`);
    await shot(t.page, `${lang}-req-06-player-approved`);

    // PT: the minor asks, the guardian declines with a note, the player sees it.
    await goto(t.page, "/player/book/training");
    await t.page.locator('[data-testid="pt-slot"] button').first().click();
    // The confirmation is shown until the refresh re-renders the slot list: assert the stored request instead.
    let held = "0";
    for (let i = 0; i < 20 && held === "0"; i++) {
      await t.page.waitForTimeout(500);
      held = sql(`select count(*) from public.training_bookings b join public.guardian_consent_requests c on b.id = any(c.booking_ids)
                   where b.athlete_id = '${ATH.teen}' and c.status = 'pending'`);
    }
    check(held === "1", `[${lang}] PT: Request -> held for the guardian`);
    // QA A / founder decision 1: the camp and the PT are two separate decisions.
    const split = sql(`select count(*) || '|' || count(*) filter (where status = 'accepted' and cardinality(registration_ids) = 1)
                          || '|' || count(*) filter (where status = 'pending' and cardinality(booking_ids) = 1)
                         from public.guardian_consent_requests where athlete_id = '${ATH.teen}'`);
    check(split === "2|1|1", `[${lang}] split: camp (approved) and PT (pending) are separate guardian requests (${split})`);
    await goto(g.page, "/parent/requests");
    const ptId = await g.page.locator('[data-testid^="request-"]').filter({ has: g.page.locator('[data-testid="decline-open"]') }).first().getAttribute("data-testid");
    const pt = g.page.locator(`[data-testid="${ptId}"]`);
    await pt.locator('[data-testid="decline-open"]').click();
    const noteTxt = L(lang, "Not this week, exams", "Pas cette semaine, examens");
    await pt.locator("textarea").fill(noteTxt);
    await pt.locator('[data-testid="decline-confirm"]').click();
    await g.page.waitForTimeout(2000);
    check(sql(`select count(*) from public.guardian_consent_requests where athlete_id = '${ATH.teen}' and status = 'declined' and decline_note = '${noteTxt.replace(/'/g, "''")}'`) === "1",
      `[${lang}] PT: guardian declines with a note`);
    check(sql(`select count(*) from public.training_bookings where athlete_id = '${ATH.teen}' and status::text not in ('cancelled', 'declined')`) === "0",
      `[${lang}] PT: decline frees the held slot`);
    await shot(g.page, `${lang}-req-07-declined`);
    await goto(t.page, "/player/book");
    const dn = t.page.locator('[data-testid="decline-note"]');
    check(await dn.count() > 0 && (await dn.first().innerText()).includes(noteTxt), `[${lang}] PT: the player sees the guardian's note`);
    await shot(t.page, `${lang}-req-08-player-note`);
    for (const a of [t, g]) await a.ctx.close();
  }

  // -------------------------------------------------------------------------
  // 18+: books directly (adult flow), never "Ask my parent"
  // -------------------------------------------------------------------------
  async function adult(lang) {
    seed("none");
    const a = await actor(lang, U.adult);
    // The seeded 20-year-old has a player-only login (not a family member): the
    // parent-app "Myself" flow is out of reach, so the family is asked (billing
    // stays with the family, spec Q5) instead of a dead "Book" link.
    await goto(a.page, "/player/book/camps");
    const card = a.page.locator('[data-testid="camp-card"]').filter({ hasText: "QA Portal Camp" });
    check(await card.count() === 1, `[${lang}] 18+: the open camp is listed`);
    const deadLinks = await a.page.locator('a[href^="/parent/"]').count();
    check(deadLinks === 0, `[${lang}] 18+ without the parent app: no link into the parent app (${deadLinks})`);
    await shot(a.page, `${lang}-adult-01-camps`);
    await goto(a.page, "/player/book/training");
    check(await a.page.locator('[data-testid="pt-slot"] a[href^="/parent/"]').count() === 0, `[${lang}] 18+ without the parent app: PT has no dead "Book" link`);
    check(await a.page.locator('[data-testid="pt-book-self"]').count() > 0 && await a.page.locator('[data-testid="pt-request"]').count() === 0,
      `[${lang}] 18+: the button says "Book", never "Request" / "Ask my parent" (QA F)`);
    await a.page.locator('[data-testid="pt-slot"] button').first().click();
    await a.page.waitForTimeout(2500);
    const b = sql(`select count(*) || '|' || coalesce(min(c.status), '') from public.guardian_consent_requests c where c.athlete_id = '${ATH.adult}'`);
    // 18+ books as an adult (109900); without the club's required consent forms on file
    // the request is held for the family to complete them (the player never signs them).
    const sb = sql(`select count(*) filter (where self_booked_at is not null) from public.guardian_consent_requests where athlete_id = '${ATH.adult}'`);
    const forms = sql(`select count(*) from public.consent_forms f where f.org_id = '${ORG}' and f.is_active and f.is_required
                        and not exists (select 1 from public.consent_acceptances ca where ca.athlete_id = '${ATH.adult}' and ca.consent_form_id = f.id and ca.status = 'accepted')`);
    check(forms === "0" ? (b.startsWith("1|accepted") && sb === "1") : b.startsWith("1|pending"),
      `[${lang}] 18+: ${forms === "0" ? "booked directly (self-booked)" : `held for the family: ${forms} required form(s) not on file`} (${b})`);
    await shot(a.page, `${lang}-adult-02-requested`);
    await goto(a.page, "/player/account");
    check(await a.page.locator('a[href^="/parent/"]').count() === 0, `[${lang}] 18+: account page has no dead parent-app link`);
    await a.ctx.close();
    // An 18+ login WITH the parent app books directly: the guardian (an adult) sees "Book" for herself in the parent app.
    note(`[${lang}] 18+ with a family membership ("Myself" in the parent app) is the existing parent flow, not re-tested here`);
  }

  // -------------------------------------------------------------------------
  // S7: messaging
  // -------------------------------------------------------------------------
  async function messaging(lang) {
    seed("none");
    const t = await actor(lang, U.teen);
    await goto(t.page, "/player/messages/new");
    const contacts = await t.page.locator('[data-testid="contact-picker"] fieldset label').allInnerTexts();
    check(contacts.length > 0 && !contacts.some((c) => /Qaguardian|parent1|Test|Mia|Leo|Noah/i.test(c)), `[${lang}] contact picker: own coach + office only (${contacts.map((c) => c.split("\n")[0]).join(", ")})`);
    check(!/@|\+41|tel:/.test(await text(t.page)), `[${lang}] contact picker: no e-mail / phone`);
    await shot(t.page, `${lang}-msg-01-picker`);
    // Write to the coach through the existing DM.
    await goto(t.page, "/player/messages");
    await t.page.locator('[data-testid="thread-list"] a').filter({ hasText: "Derrick" }).first().click();
    await t.page.waitForURL(/\/player\/messages\/.+/);
    await t.page.waitForLoadState("networkidle");
    check(await t.page.locator('[data-testid="guardians-copied"]').isVisible(), `[${lang}] DM: "your parents can read this" banner`);
    const msg = `QA ${lang} question about Monday ${Date.now() % 10000}`;
    await t.page.locator('[data-testid="composer"] textarea').fill(msg);
    await t.page.locator('[data-testid="composer"] button[type="submit"]').click();
    await t.page.getByText(msg).waitFor({ timeout: 15000 }).then(() => check(true, `[${lang}] DM: the minor messages their coach`), () => check(false, `[${lang}] DM: the minor messages their coach`));
    await shot(t.page, `${lang}-msg-02-dm`);
    const convId = new URL(t.page.url()).pathname.split("/").pop();

    // The guardian sees the thread.
    const g = await actor(lang, U.g2);
    await goto(g.page, "/parent/messages");
    const gl = g.page.locator("a").filter({ hasText: "Tom" }).filter({ hasText: "Derrick" }).first();
    check(await gl.count() > 0, `[${lang}] guardian 2 sees the coach-minor thread in the inbox`);
    await gl.click();
    await g.page.waitForURL(/\/parent\/messages\/.+/, { timeout: 30000 });
    await g.page.waitForLoadState("networkidle");
    check((await text(g.page)).includes(msg), `[${lang}] guardian 2 reads the minor's message`);
    await shot(g.page, `${lang}-msg-03-guardian-reads`);

    // Not allowed: another parent, another player (RPC), no entry point in the UI.
    const p1 = sql(`select id from auth.users where email = 'parent1@dlang.test'`);
    const pl1 = sql(`select id from auth.users where email = 'player1@dlang.test'`);
    const rp = rpcAs(U.teen, `public.msg_start_direct('${p1}', 'hi', null, null, true)`);
    const rq = rpcAs(U.teen, `public.msg_start_direct('${pl1}', 'hi', null, null, true)`);
    check(rp.includes("NOT_ALLOWED") && rq.includes("NOT_ALLOWED"), `[${lang}] minor -> other parent / other player: NOT_ALLOWED (${rp.slice(0, 22)}, ${rq.slice(0, 22)})`);

    // Quiet hours: a coach message to the minor during quiet hours defers the push (app -> DB), the in-app message still lands.
    sql(`update public.app_settings set settings = settings || '{"player_quiet_start":"00:00","player_quiet_end":"23:59"}'::jsonb where org_id = '${ORG}'`);
    try {
      const qh = sql(`select public.player_quiet_hours('${ORG}')::text`);
      const c = await actor(lang, U.coach);
      await goto(c.page, `/coach/messages/${convId}`);
      const reply = `QA coach reply in quiet hours ${Date.now() % 10000}`;
      await c.page.locator("form textarea").last().fill(reply);
      await c.page.locator("form textarea").last().press("Enter").catch(() => null);
      await c.page.locator("form").filter({ has: c.page.locator("textarea") }).last().locator('button[type="submit"]').click().catch(() => null);
      await c.page.getByText(reply).first().waitFor({ timeout: 15000 }).catch(() => null);
      await c.page.waitForTimeout(2500);
      await shot(c.page, `${lang}-msg-03b-coach-quiet`);
      const d = sql(`select count(*) || '|' || coalesce(min(deliver_after)::text, '') from public.msg_deferred_notifications dn join auth.users u on u.id = dn.profile_id
                      where dn.conversation_id = '${convId}' and u.email = '${U.teen}' and dn.delivered_at is null`).split("|");
      check(Number(d[0]) > 0, `[${lang}] quiet hours ${qh}: coach message -> the minor's push is deferred (until ${d[1] || "-"})`);
      await goto(t.page, `/player/messages/${convId}`);
      check((await text(t.page)).includes(reply), `[${lang}] quiet hours: the message is still in the player's thread (in-app)`);
      await c.ctx.close();
    } finally {
      sql(`update public.app_settings set settings = settings - 'player_quiet_start' - 'player_quiet_end' where org_id = '${ORG}'`);
    }

    // Report + block.
    await goto(t.page, `/player/messages/${convId}`);
    await t.page.getByRole("button", { name: new RegExp(L(lang, "Report the message", "Signaler le message")) }).first().click();
    const rf = t.page.locator('[data-testid="report-form"]');
    const rfText = rf.locator("textarea");
    if (await rfText.count()) await rfText.fill("QA report reason");
    await rf.locator('button[type="submit"]').click();
    await t.page.waitForTimeout(1500);
    check(Number(sql(`select count(*) from public.msg_reports where conversation_id = '${convId}'`)) > 0, `[${lang}] report: stored for the club`);
    await t.page.locator('[data-testid="block-toggle"] button, button[data-testid="block-toggle"]').first().click();
    await t.page.waitForTimeout(1500);
    check(sql(`select count(*) from public.msg_participants where conversation_id = '${convId}' and blocked_at is not null`) !== "0", `[${lang}] block: the thread is blocked`);
    const teenId = sql(`select id from auth.users where email = '${U.teen}'`);
    const rb = rpcAs(U.coach, `public.msg_start_direct('${teenId}', 'QA after block', null, null, true)`);
    check(rb.includes("BLOCKED"), `[${lang}] block: the coach gets BLOCKED (${rb.slice(0, 40)})`);
    await shot(t.page, `${lang}-msg-04-blocked`);
    for (const a of [t, g]) await a.ctx.close();
  }

  // -------------------------------------------------------------------------
  // Privacy: roster fields, no contact / medical data in any player HTML
  // -------------------------------------------------------------------------
  async function privacy(lang) {
    seed("both");
    const t = await actor(lang, U.teen);
    await goto(t.page, "/player/team");
    const rows = await t.page.locator('[data-testid="teammates"] li').allInnerTexts();
    check(rows.length >= 4 && rows.every((r) => /^[\s\S]*\b[A-ZÀ-Ý][a-zà-ÿ]+ [A-Z]\.[\s\S]*$/u.test(r) && !/Qa(kid|teen|adult|pair)/.test(r)), `[${lang}] teammates: first name + last initial (+ number, position) only`);
    await shot(t.page, `${lang}-priv-01-team`);
    const leaks = [];
    for (const p of ["/player/home", "/player/schedule", "/player/schedule?view=list", "/player/book", "/player/book/camps", "/player/book/training",
      "/player/messages", "/player/messages/new", "/player/team", "/player/account", "/player/notifications", "/player/attendance", "/player/bookings"]) {
      const html = await (await t.page.request.get(`${BASE}${p}`)).text();
      // The player's own login e-mail (account menu) and the club currency code in the locale context are expected;
      // anyone else's e-mail and any amount are not.
      for (const [re, what] of [[/QA-MED-MARKER/, "medical"], [/QA-NOTE-MARKER/, "notes"], [/\+41 00 000/, "phone"],
        [/qa\.pp\.(?!teen@)[a-z0-9]+@example\.test|@dlang\.test/, "someone else's e-mail"],
        [/Qakid|Qaadult|Qapair/, "teammate last name"], [/(CHF|EUR|€)\s?\d|\d[\d'.,]*\s?(CHF|EUR|€)/, "money amount"]]) if (re.test(html)) leaks.push(`${p}: ${what}`);
    }
    check(leaks.length === 0, `[${lang}] rendered HTML of 13 player pages: no medical, notes, phone, other people's e-mail, teammate surname or amount (${leaks.join("; ") || "clean"})`);
    await t.ctx.close();
  }

  // -------------------------------------------------------------------------
  // Cross-team / cross-tenant by URL
  // -------------------------------------------------------------------------
  async function crosstenant(lang) {
    seed("none");
    const t = await actor(lang, U.teen);
    const other = sql(`select id from public.events where org_id = '${ORG}' and team_id = 'ee000000-0000-4000-8000-000000000002' and starts_at > now() order by starts_at limit 1`);
    const foreign = sql(`select id from public.events where org_id <> '${ORG}' order by starts_at desc limit 1`);
    for (const [id, what] of [[other, "another team's event"], [foreign, "another club's event"]]) {
      if (!id) { note(`[${lang}] no ${what} in the local data`); continue; }
      const r = await t.page.request.get(`${BASE}/player/schedule/calendar.ics?event=${id}`);
      check(r.status() === 404, `[${lang}] ${what} by URL (.ics) -> ${r.status()}`);
      const rs = rpcAs(U.teen, `public.player_sees_event('${id}')`);
      check(rs === "OK:false" || rs.startsWith("ERR"), `[${lang}] ${what}: player_sees_event -> ${rs}`);
      const rv = rpcAs(U.teen, `(select count(*) from public.events where id = '${id}')`);
      check(rv === "OK:0", `[${lang}] ${what}: not readable through RLS (${rv})`);
    }
    const own = sql(`select id from public.events where team_id = '${TEAM}' and starts_at > now() order by starts_at limit 1`);
    const ro = await t.page.request.get(`${BASE}/player/schedule/calendar.ics?event=${own}`);
    check(ro.status() === 200, `[${lang}] own team's event by URL (.ics) -> ${ro.status()}`);
    await goto(t.page, `/player/messages/00000000-0000-4000-8000-00000000dead`);
    check(!/QA/.test(await text(t.page)) , `[${lang}] unknown conversation id: nothing shown`);
    await t.ctx.close();
  }

  // -------------------------------------------------------------------------
  // Club switch off: player + parent apps as before; then back on
  // -------------------------------------------------------------------------
  async function flagoff(lang) {
    seed("both");
    sql(`update public.app_settings set settings = jsonb_set(settings, '{player_portal_enabled}', 'false'::jsonb, true) where org_id = '${ORG}'`);
    try {
      const t = await actor(lang, U.teen);
      await goto(t.page, "/player/home");
      const tabs = await t.page.locator("nav[aria-label] ul a").evaluateAll((as) => as.map((a) => a.getAttribute("href")));
      check(JSON.stringify(tabs) === JSON.stringify(["/player/home", "/player/attendance", "/player/bookings", "/player/notifications"]), `[${lang}] off: player has the classic 4 tabs (${tabs.join(",")})`);
      check(!(await t.page.locator('[data-testid="week-strip"]').count()), `[${lang}] off: no portal sections on home`);
      await shot(t.page, `${lang}-off-01-player-home`);
      await goto(t.page, "/player/schedule");
      check(!(await t.page.locator('[data-testid="week-strip"]').count()), `[${lang}] off: /player/schedule is not found`);
      const k = await actor(lang, U.kid);
      await goto(k.page, "/player/home");
      check(!(await k.page.locator('[data-testid="player-state-pending"]').count()), `[${lang}] off: a pending child gets no waiting screen (portal rules off)`);
      await shot(k.page, `${lang}-off-02-kid-home`);
      const g = await actor(lang, U.g1);
      await goto(g.page, "/parent/home");
      check(!(await g.page.locator('[data-testid="player-access-home"]').count()), `[${lang}] off: no player-access card on the parent home`);
      await goto(g.page, "/parent/requests");
      check(!(await g.page.locator('[data-testid="requests-page"]').count()), `[${lang}] off: /parent/requests is not found`);
      await goto(g.page, `/parent/children/${ATH.teen}`);
      check(!(await g.page.locator('[data-testid="child-player-link"]').count()), `[${lang}] off: no "Player app" entry on the child page`);
      await shot(g.page, `${lang}-off-03-parent-child`);
      for (const a of [t, k, g]) await a.ctx.close();
    } finally {
      sql(`update public.app_settings set settings = jsonb_set(settings, '{player_portal_enabled}', 'true'::jsonb, true) where org_id = '${ORG}'`);
    }
    check(sql(`select public.player_portal_on('${ORG}')`) === "t", `[${lang}] switch restored: player_portal_on = true`);
  }

  return { requests, adult, messaging, privacy, crosstenant, flagoff };
}
