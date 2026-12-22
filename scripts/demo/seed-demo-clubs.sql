-- ============================================================================
-- Demo sandbox clubs (roadmap N21). SYNTHETIC DATA ONLY. Staging / demo
-- projects only: never run this on production.
--
--   psql "$DEMO_DB_URL" -v ON_ERROR_STOP=1 -f scripts/demo/seed-demo-clubs.sql
--
-- Needs migration 20250420109500_demo_orgs_and_dunning_claims.sql (is_demo,
-- demo_logins, platform_demo_wipe). Idempotent: run it as often as you like;
-- every run rebuilds the four demo clubs from scratch, dated around today.
--
-- What it installs
--   public.demo_id(slot, kind, n)   fixed UUIDs in the reserved demo range:
--                                   0de3<slot><kind:3 hex>-0000-4000-a000-<n:12>
--                                   (org id = kind 0, n 0; see
--                                   public.is_reserved_demo_org_id)
--   public.demo_club_spec(slot)     names, language, sport pack, colours
--   public.demo_seed_org(slot, today) inserts one club's data (after a wipe)
--   public.demo_reset_org(org)      ONE transaction: wipe (only is_demo orgs in
--                                   the reserved range) + re-seed + re-link the
--                                   demo logins. Called nightly by
--                                   /api/platform/cron/demo-reset.
--
-- The four clubs (slot: slug, sport, language, currency)
--   1: demo-basket     basketball youth academy   French    CHF
--   2: demo-fussball   football club              German    CHF
--   3: demo-volley     volleyball school programme Italian  CHF
--   4: demo-tennis     tennis academy (lessons + bookings) English CHF
--
-- People are obviously fictional (surnames such as "Exemple", "Muster",
-- "Esempio", "Sample"); e-mails use the reserved example.com domain; phone
-- numbers use the unassigned +41 00 pattern; no photos (initials only).
-- Demo LOGINS are not created here: run scripts/demo/create-demo-logins.mjs
-- (passwords generated at run time, printed once to the operator's console).
-- ============================================================================

\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------------
-- Fixed ids
-- ---------------------------------------------------------------------------
create or replace function public.demo_id(p_slot int, p_kind int, p_n int)
returns uuid
language sql
immutable
set search_path = public
as $$
  select format('0de3%s%s-0000-4000-a000-%s', p_slot, lpad(to_hex(p_kind), 3, '0'), lpad(p_n::text, 12, '0'))::uuid;
$$;
revoke all on function public.demo_id(int, int, int) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Club specs
-- ---------------------------------------------------------------------------
create or replace function public.demo_club_spec(p_slot int)
returns jsonb
language sql
immutable
set search_path = public
as $$
  select case p_slot
  when 1 then jsonb_build_object(
    'name', 'Académie Démo Basket du Lac', 'slug', 'demo-basket', 'sport', 'basketball', 'pack', 'basketball',
    'locale', 'fr-CH', 'locales', array['fr-CH', 'en'], 'app_locale', 'fr', 'app_locales', array['fr', 'en'], 'currency', 'CHF',
    'city', 'Lausanne', 'zip', '1000', 'prefix', 'ADB',
    'colors', jsonb_build_object('primary', '#E2631B', 'primaryDark', '#A6460F', 'accent', '#1E3A8A', 'background', '#0B1220', 'surface', '#16213A', 'text', '#F3F4F6'),
    'dark', true,
    'terms', jsonb_build_object('athlete', jsonb_build_object('one', 'Joueur', 'other', 'Joueurs'), 'coach', jsonb_build_object('one', 'Entraîneur', 'other', 'Entraîneurs'),
                                'program', jsonb_build_object('one', 'Équipe', 'other', 'Équipes'), 'session', jsonb_build_object('one', 'Entraînement', 'other', 'Entraînements'),
                                'season', jsonb_build_object('one', 'Saison', 'other', 'Saisons'), 'family', jsonb_build_object('one', 'Famille', 'other', 'Familles'),
                                'guardian', jsonb_build_object('one', 'Parent', 'other', 'Parents')),
    'teams', array['Mini-basket U8', 'Poussins U10', 'Benjamins U12', 'Minimes U14', 'Cadets U16', 'Juniors U18', 'Seniors'],
    'team_word', 'Équipe', 'training', 'Entraînement', 'game', 'Match de championnat',
    'camps', array['Camp de Pâques', 'Camp d''été'],
    'venues', array['Salle Démo du Lac', 'Gymnase Exemple'],
    'coaches', array['Alex Exemple', 'Sam Fictif', 'Lina Démo', 'Tom Modèle'],
    'first', array['Léa', 'Hugo', 'Emma', 'Noah', 'Chloé', 'Louis', 'Inès', 'Gabriel', 'Zoé', 'Arthur', 'Lina', 'Jules', 'Mila', 'Adam', 'Jade', 'Nathan'],
    'last', array['Exemple', 'Fictif', 'Démo', 'Modèle', 'Essai', 'Témoin', 'Spécimen', 'Prototype'],
    'opponents', array['BC Exemple Morges', 'Basket Fictif Vevey', 'BBC Démo Nyon'],
    'two_entities', true)
  when 2 then jsonb_build_object(
    'name', 'FC Demo Bergtal', 'slug', 'demo-fussball', 'sport', 'football', 'pack', 'football',
    'locale', 'de-CH', 'locales', array['de-CH', 'en'], 'app_locale', 'de', 'app_locales', array['de', 'en'], 'currency', 'CHF',
    'city', 'Zürich', 'zip', '8000', 'prefix', 'FCB',
    'colors', jsonb_build_object('primary', '#0F7A3D', 'primaryDark', '#0A5A2C', 'accent', '#B8860B', 'background', '#F5F7F4', 'surface', '#FFFFFF', 'text', '#10231A'),
    'dark', false,
    'terms', jsonb_build_object('athlete', jsonb_build_object('one', 'Junior', 'other', 'Junioren'), 'coach', jsonb_build_object('one', 'Trainer', 'other', 'Trainer'),
                                'program', jsonb_build_object('one', 'Mannschaft', 'other', 'Mannschaften'), 'session', jsonb_build_object('one', 'Training', 'other', 'Trainings'),
                                'season', jsonb_build_object('one', 'Saison', 'other', 'Saisons'), 'family', jsonb_build_object('one', 'Familie', 'other', 'Familien'),
                                'guardian', jsonb_build_object('one', 'Elternteil', 'other', 'Eltern')),
    'teams', array['G-Junioren U8', 'F-Junioren U10', 'E-Junioren U12', 'D-Junioren U14', 'C-Junioren U16', 'B-Junioren U18', '1. Mannschaft'],
    'team_word', 'Mannschaft', 'training', 'Training', 'game', 'Meisterschaftsspiel',
    'camps', array['Osterlager', 'Sommer-Fussballcamp'],
    'venues', array['Sportplatz Demo', 'Kunstrasen Beispiel'],
    'coaches', array['Jonas Muster', 'Mia Beispiel', 'Luca Probe', 'Nina Demo'],
    'first', array['Lena', 'Leon', 'Mia', 'Noah', 'Lara', 'Elias', 'Anna', 'Luca', 'Sara', 'Finn', 'Nina', 'Levin', 'Laura', 'Jan', 'Elena', 'Tim'],
    'last', array['Muster', 'Beispiel', 'Probe', 'Demo', 'Platzhalter', 'Vorlage', 'Testmann', 'Modell'],
    'opponents', array['FC Beispiel Uster', 'SC Muster Wil', 'FC Probe Baden'],
    'two_entities', false)
  when 3 then jsonb_build_object(
    'name', 'Scuola Demo Pallavolo Ticino', 'slug', 'demo-volley', 'sport', 'volleyball', 'pack', 'volleyball',
    'locale', 'it-CH', 'locales', array['it-CH', 'de-CH', 'en'], 'app_locale', 'it', 'app_locales', array['it', 'de', 'en'], 'currency', 'CHF',
    'city', 'Lugano', 'zip', '6900', 'prefix', 'SDP',
    'colors', jsonb_build_object('primary', '#1D4ED8', 'primaryDark', '#1E3A8A', 'accent', '#F59E0B', 'background', '#F8FAFC', 'surface', '#FFFFFF', 'text', '#0F172A'),
    'dark', false,
    'terms', jsonb_build_object('athlete', jsonb_build_object('one', 'Allievo', 'other', 'Allievi'), 'coach', jsonb_build_object('one', 'Allenatore', 'other', 'Allenatori'),
                                'program', jsonb_build_object('one', 'Corso', 'other', 'Corsi'), 'session', jsonb_build_object('one', 'Lezione', 'other', 'Lezioni'),
                                'season', jsonb_build_object('one', 'Anno scolastico', 'other', 'Anni scolastici'), 'family', jsonb_build_object('one', 'Famiglia', 'other', 'Famiglie'),
                                'guardian', jsonb_build_object('one', 'Genitore', 'other', 'Genitori')),
    'teams', array['Minivolley U8', 'Corso U10', 'Corso U12', 'Squadra U14', 'Squadra U16', 'Squadra U18', 'Adulti'],
    'team_word', 'Corso', 'training', 'Lezione', 'game', 'Partita di campionato',
    'camps', array['Campo di Pasqua', 'Campo estivo'],
    'venues', array['Palestra Demo', 'Palazzetto Esempio'],
    'coaches', array['Marco Esempio', 'Giulia Prova', 'Luca Fittizio', 'Sara Campione'],
    'first', array['Giulia', 'Matteo', 'Sofia', 'Leonardo', 'Aurora', 'Lorenzo', 'Alice', 'Tommaso', 'Ginevra', 'Riccardo', 'Emma', 'Edoardo', 'Beatrice', 'Pietro', 'Chiara', 'Davide'],
    'last', array['Esempio', 'Prova', 'Fittizio', 'Campione', 'Modello', 'Bozza', 'Saggio', 'Demo'],
    'opponents', array['Volley Esempio Bellinzona', 'Pallavolo Prova Locarno', 'VBC Demo Mendrisio'],
    'two_entities', false)
  when 4 then jsonb_build_object(
    'name', 'Demo Lakeside Tennis Academy', 'slug', 'demo-tennis', 'sport', 'tennis', 'pack', 'tennis',
    'locale', 'en', 'locales', array['en', 'fr-CH', 'de-CH'], 'app_locale', 'en', 'app_locales', array['en', 'fr', 'de'], 'currency', 'CHF',
    'city', 'Geneva', 'zip', '1200', 'prefix', 'DLT',
    'colors', jsonb_build_object('primary', '#4D7C0F', 'primaryDark', '#365314', 'accent', '#CA8A04', 'background', '#FAFAF5', 'surface', '#FFFFFF', 'text', '#1A2E05'),
    'dark', false,
    'terms', jsonb_build_object('athlete', jsonb_build_object('one', 'Player', 'other', 'Players'), 'coach', jsonb_build_object('one', 'Coach', 'other', 'Coaches'),
                                'program', jsonb_build_object('one', 'Group', 'other', 'Groups'), 'session', jsonb_build_object('one', 'Lesson', 'other', 'Lessons'),
                                'season', jsonb_build_object('one', 'Season', 'other', 'Seasons'), 'family', jsonb_build_object('one', 'Family', 'other', 'Families'),
                                'guardian', jsonb_build_object('one', 'Parent', 'other', 'Parents')),
    'teams', array['Red Ball U8', 'Orange Ball U10', 'Green Ball U12', 'Junior Squad U14', 'Junior Performance U16', 'Junior Elite U18', 'Adult Group'],
    'team_word', 'Group', 'training', 'Group lesson', 'game', 'Interclub match',
    'camps', array['Easter Tennis Camp', 'Summer Tennis Camp'],
    'venues', array['Demo Lakeside Courts', 'Sample Indoor Hall'],
    'coaches', array['Chris Sample', 'Jordan Example', 'Taylor Placeholder', 'Robin Demo'],
    'first', array['Olivia', 'Liam', 'Ava', 'Oliver', 'Isla', 'Leo', 'Grace', 'Jack', 'Ella', 'Harry', 'Ruby', 'Oscar', 'Freya', 'Max', 'Lily', 'Sam'],
    'last', array['Sample', 'Example', 'Demo', 'Placeholder', 'Testwood', 'Mockford', 'Dummy', 'Prototype'],
    'opponents', array['TC Example Nyon', 'Sample Tennis Club Rolle', 'Demo TC Versoix'],
    'two_entities', false)
  end;
$$;
revoke all on function public.demo_club_spec(int) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Seed one club (expects an empty club: call through demo_reset_org)
-- ---------------------------------------------------------------------------
create or replace function public.demo_seed_org(p_slot int, p_today date)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  sp        jsonb := public.demo_club_spec(p_slot);
  v_org     uuid := public.demo_id(p_slot, 0, 0);
  tz        text := 'Europe/Zurich';
  cur       text := sp->>'currency';
  sy        int := extract(year from p_today)::int - case when extract(month from p_today) < 8 then 1 else 0 end;
  v_season  uuid := public.demo_id(p_slot, 3, 1);
  v_ent1    uuid := public.demo_id(p_slot, 20, 1);
  v_ent2    uuid := public.demo_id(p_slot, 20, 2);
  teams     text[] := array(select jsonb_array_elements_text(sp->'teams'));
  coaches   text[] := array(select jsonb_array_elements_text(sp->'coaches'));
  firsts    text[] := array(select jsonb_array_elements_text(sp->'first'));
  lasts     text[] := array(select jsonb_array_elements_text(sp->'last'));
  opps      text[] := array(select jsonb_array_elements_text(sp->'opponents'));
  camps     text[] := array(select jsonb_array_elements_text(sp->'camps'));
  venues    text[] := array(select jsonb_array_elements_text(sp->'venues'));
  k int; j int; i int; f int; n int;
  d date;
  wd1 int; wd2 int;
  t_start timestamptz; t_end timestamptz;
  v_ps uuid; v_ev uuid; v_as uuid;
  n_ps int := 0; n_ev int := 0; n_as int := 0; n_mark int := 0; n_inv int := 0; n_rsvp int := 0;
  v_fam_name text; v_last text;
  v_dob date;
  v_inv uuid;
  v_amount numeric;
  v_status text;
  v_due date;
  v_method text;
  v_is_game boolean;
  v_home text;
  st text;
  is_tennis boolean := (sp->>'sport') = 'tennis';
begin
  if not (public.is_service_caller() or public.is_platform_admin()) then
    raise exception 'NOT_AUTHORIZED' using errcode = 'P0001';
  end if;
  if sp is null then raise exception 'UNKNOWN_DEMO_SLOT %', p_slot using errcode = 'P0001'; end if;

  -- Settings, brand, payments ------------------------------------------------
  insert into public.app_settings (org_id, invoice_pattern, invoice_counter, currency, default_locale, enabled_locales, timezone, payment_methods, settings)
  values (v_org, (sp->>'prefix') || '-{YYYY}-{####}', 200, cur, sp->>'app_locale',
          array(select jsonb_array_elements_text(sp->'app_locales')), tz,
          '{qr_bill,twint,card,bank_transfer,manual}',
          jsonb_build_object('ai_assistant_enabled', false, 'demo', true,
            'payments', jsonb_build_object('creditor_name', (sp->>'name') || ' (Demo)', 'creditor_street', 'Demo Street', 'creditor_building', '1',
              'creditor_zip', sp->>'zip', 'creditor_city', sp->>'city', 'creditor_country', 'CH',
              'qr_iban', 'CH4431999123000889012', 'iban', '', 'twint_number', '', 'reference_type', 'QRR', 'reference_prefix', '21')))
  on conflict (org_id) do update set invoice_pattern = excluded.invoice_pattern, invoice_counter = excluded.invoice_counter,
    currency = excluded.currency, default_locale = excluded.default_locale, enabled_locales = excluded.enabled_locales,
    timezone = excluded.timezone, payment_methods = excluded.payment_methods, settings = excluded.settings;

  -- Every module, complimentary (demo, never billed; excluded from platform revenue).
  insert into public.org_feature_grants (id, org_id, feature_key, kind, status, starts_at, note)
  values (public.demo_id(p_slot, 25, 1), v_org, '*', 'complimentary_all', 'active', now() - interval '1 day', 'Demo sandbox club: every module (never billed)');

  insert into public.org_sport_packs (id, org_id, pack_code, pack_version, is_primary)
  values (public.demo_id(p_slot, 26, 1), v_org, sp->>'pack', public.sport_pack_latest_version(sp->>'pack'), true);

  -- Billing entities: the basketball academy shows entity routing (Association:
  -- QR-bill only; Sàrl: card / TWINT). The other clubs have one entity.
  insert into public.billing_entities (id, org_id, name, legal_name, street, building_number, postal_code, city, country, qr_iban, iban, is_default, is_active, accepts_online_payments)
  values (v_ent1, v_org, case when (sp->>'two_entities')::boolean then 'Association ' else '' end || (sp->>'name'),
          (sp->>'name') || ' (Demo)', 'Demo Street', '1', sp->>'zip', sp->>'city', 'CH', 'CH4431999123000889012', null, true, true,
          not (sp->>'two_entities')::boolean);
  if (sp->>'two_entities')::boolean then
    insert into public.billing_entities (id, org_id, name, legal_name, street, building_number, postal_code, city, country, iban, is_default, is_active, accepts_online_payments)
    values (v_ent2, v_org, 'Camps Démo Sàrl', 'Camps Démo Sàrl (Demo)', 'Demo Street', '2', sp->>'zip', sp->>'city', 'CH', 'CH9300762011623852957', false, true, true);
  end if;

  for i in 1..2 loop
    insert into public.venues (id, org_id, name, address, city, postal_code, country, capacity)
    values (public.demo_id(p_slot, 1, i), v_org, venues[i], 'Demo Street ' || (i * 5), sp->>'city', sp->>'zip', 'CH', 200 * i);
  end loop;

  for i in 1..4 loop
    insert into public.coaches (id, org_id, display_name, role_title, serves, bio)
    values (public.demo_id(p_slot, 2, i), v_org, coaches[i], case i when 1 then 'Head coach' when 2 then 'Youth coach' when 3 then 'Skills coach' else 'Fitness coach' end,
            '{pt,group}', 'Demo coach profile (synthetic).');
  end loop;

  insert into public.consent_forms (id, org_id, key, title, body, version, locale, is_required) values
    (public.demo_id(p_slot, 19, 1), v_org, 'media', 'Media consent', 'Photos and video may be used in club communications (demo).', 1, sp->>'app_locale', false),
    (public.demo_id(p_slot, 19, 2), v_org, 'terms', 'Terms and cancellation policy', 'I accept the club terms (demo).', 1, sp->>'app_locale', true);

  -- Season with breaks -------------------------------------------------------
  insert into public.seasons (id, org_id, name, starts_on, ends_on, is_current)
  values (v_season, v_org, (sp->'terms'->'season'->>'one') || ' ' || sy || '-' || right((sy + 1)::text, 2), make_date(sy, 8, 15), make_date(sy + 1, 6, 30), true);
  insert into public.club_training_breaks (id, org_id, season_id, label, starts_on, ends_on) values
    (public.demo_id(p_slot, 4, 1), v_org, v_season, 'Autumn break', make_date(sy, 10, 12), make_date(sy, 10, 25)),
    (public.demo_id(p_slot, 4, 2), v_org, v_season, 'Christmas break', make_date(sy, 12, 21), make_date(sy + 1, 1, 4)),
    (public.demo_id(p_slot, 4, 3), v_org, v_season, 'Sports week', make_date(sy + 1, 2, 15), make_date(sy + 1, 2, 22)),
    (public.demo_id(p_slot, 4, 4), v_org, v_season, 'Easter break', make_date(sy + 1, 4, 5), make_date(sy + 1, 4, 18));

  -- Teams U8 .. adults (one programme + one team each) --------------------------
  for k in 1..7 loop
    insert into public.programs (id, org_id, slug, name, kind, description, price_chf, currency, capacity, starts_on, ends_on, location, is_public, is_active, status, min_age, max_age)
    values (public.demo_id(p_slot, 5, k), v_org, 'team-' || k, teams[k], 'recurring_team', 'Demo ' || lower(sp->>'team_word') || ' (synthetic).',
            case when k = 7 then 400 else 300 + k * 40 end, cur, 16, make_date(sy, 8, 15), make_date(sy + 1, 6, 30), venues[1 + (k % 2)],
            k <= 2, true, 'published', case when k = 7 then 18 else 2 * k + 4 end, case when k = 7 then 99 else 2 * k + 6 end);
    insert into public.teams (id, org_id, season_id, program_id, name, sport, age_group, gender, level, color)
    values (public.demo_id(p_slot, 6, k), v_org, v_season, public.demo_id(p_slot, 5, k), teams[k], sp->>'sport',
            case when k = 7 then 'Adults' else 'U' || (2 * k + 6) end, 'mixed',
            case when k <= 2 then 'Discovery' when k <= 4 then 'Development' when k <= 6 then 'Performance' else 'Senior' end,
            sp->'colors'->>'primary');
    insert into public.team_coaches (team_id, coach_id, org_id, role)
    values (public.demo_id(p_slot, 6, k), public.demo_id(p_slot, 2, 1 + (k - 1) % 4), v_org, 'head');
    if (1 + (k - 1) % 4) <> 1 and k <= 3 then
      insert into public.team_coaches (team_id, coach_id, org_id, role)
      values (public.demo_id(p_slot, 6, k), public.demo_id(p_slot, 2, 1), v_org, 'assistant');
    end if;
  end loop;

  -- Families and players: 6 per youth team, 4 adults ---------------------------
  for f in 1..32 loop
    v_last := case when f <= 8 then lasts[f] else lasts[1 + (f - 1) % 8] || '-' || lasts[1 + ((f - 1) / 8 + f) % 8] end;
    insert into public.families (id, org_id, name, address, phone, contact_name, contact_email, postal_code, city)
    values (public.demo_id(p_slot, 7, f), v_org, v_last, 'Demo Street ' || (10 + f), '+41 00 000 ' || lpad((10 + f)::text, 2, '0') || ' ' || lpad(f::text, 2, '0'),
            firsts[1 + (f + 7) % 16] || ' ' || v_last, (sp->>'slug') || '-family' || f || '@example.com', sp->>'zip', sp->>'city');
  end loop;

  for i in 1..40 loop
    k := case when i <= 36 then 1 + (i - 1) / 6 else 7 end;
    f := case when i <= 28 then i when i <= 36 then i - 28 else i - 8 end;
    v_dob := case when k = 7 then p_today - ((24 + i - 36) * 365 + i * 11)
                  else p_today - ((2 * k + 5) * 365 + (i * 37) % 300) end;
    select name into v_last from public.families where id = public.demo_id(p_slot, 7, f);
    insert into public.athletes (id, org_id, family_id, first_name, last_name, dob, gender, status)
    values (public.demo_id(p_slot, 8, i), v_org, public.demo_id(p_slot, 7, f), firsts[1 + (i - 1) % 16], v_last, v_dob,
            case when i % 2 = 0 then 'male' else 'female' end, 'active');
    insert into public.registrations (id, org_id, athlete_id, program_id, status, created_at)
    values (public.demo_id(p_slot, 9, i), v_org, public.demo_id(p_slot, 8, i), public.demo_id(p_slot, 5, k), 'confirmed', make_date(sy, 8, 1) + (i % 10));
    insert into public.team_memberships (id, org_id, team_id, athlete_id, jersey_number, status, joined_on)
    values (public.demo_id(p_slot, 10, i), v_org, public.demo_id(p_slot, 6, k), public.demo_id(p_slot, 8, i),
            case when is_tennis then null else 3 + (i * 7) % 40 end, 'active', make_date(sy, 8, 15))
    -- A confirmed registration may already have created the membership (trigger).
    on conflict (team_id, athlete_id) do update set jersey_number = excluded.jersey_number, joined_on = excluded.joined_on, status = 'active';
  end loop;

  -- Schedule: 6 weeks back, 4 weeks ahead; trainings skip the breaks --------------
  for k in 1..7 loop
    wd1 := 1 + (k - 1) % 4;
    wd2 := wd1 + 2;
    d := p_today - 42;
    while d <= p_today + 28 loop
      if not exists (select 1 from public.club_training_breaks b where b.org_id = v_org and d between b.starts_on and b.ends_on) then
        v_is_game := false;
        if extract(isodow from d)::int in (wd1, wd2) then
          t_start := (d + (case when k = 7 then time '20:00' else time '16:30' + ((k - 1) % 4) * interval '45 minutes' end)) at time zone tz;
          t_end := t_start + interval '90 minutes';
        elsif extract(isodow from d)::int = 6 and k >= 3 and ((d - date '2000-01-01') / 7 + k) % 2 = 0 then
          v_is_game := true;
          t_start := (d + time '10:00' + ((k - 3) * interval '2 hours')) at time zone tz;
          t_end := t_start + interval '2 hours';
        else
          d := d + 1;
          continue;
        end if;
        n_ev := n_ev + 1;
        v_ev := public.demo_id(p_slot, 12, n_ev);
        v_ps := null;
        if not v_is_game then
          n_ps := n_ps + 1;
          v_ps := public.demo_id(p_slot, 11, n_ps);
          insert into public.program_sessions (id, org_id, program_id, coach_id, starts_at, ends_at, location, capacity)
          values (v_ps, v_org, public.demo_id(p_slot, 5, k), public.demo_id(p_slot, 2, 1 + (k - 1) % 4), t_start, t_end, venues[1 + (k % 2)], 16);
        end if;
        v_home := case when v_is_game then case when n_ev % 2 = 0 then 'home' else 'away' end end;
        insert into public.events (id, org_id, team_id, season_id, program_session_id, type, title, venue_id, starts_at, ends_at, opponent, home_away, status)
        values (v_ev, v_org, public.demo_id(p_slot, 6, k), v_season, v_ps,
                case when v_is_game then 'game' else 'training' end::public.team_event_type,
                case when v_is_game then sp->>'game' else sp->>'training' end,
                case when v_home = 'away' then null else public.demo_id(p_slot, 1, 1 + (k % 2)) end,
                t_start, t_end, case when v_is_game then opps[1 + n_ev % 3] end, v_home,
                case when t_end < now() then 'completed' else 'scheduled' end::public.team_event_status);
        if v_is_game and t_end < now() then
          insert into public.game_results (event_id, org_id, score_for, score_against)
          values (v_ev, v_org,
                  case sp->>'sport' when 'basketball' then 50 + n_ev % 25 when 'football' then n_ev % 4 when 'volleyball' then 3 else 2 end,
                  case sp->>'sport' when 'basketball' then 48 + (n_ev * 7) % 25 when 'football' then (n_ev * 3) % 3 when 'volleyball' then n_ev % 3 else n_ev % 2 end);
        end if;
        -- RSVPs for the coming games: four players answer.
        if v_is_game and t_start > now() and t_start < now() + interval '28 days' then
          for j in 1..4 loop
            i := case when k = 7 then 36 + j else (k - 1) * 6 + j end;
            insert into public.event_rsvps (event_id, athlete_id, org_id, status, responded_at)
            values (v_ev, public.demo_id(p_slot, 8, i), v_org,
                    (array['going', 'going', 'maybe', 'not_going'])[j]::public.rsvp_status, now() - interval '1 day');
            n_rsvp := n_rsvp + 1;
          end loop;
        end if;
        -- Attendance: submitted for past trainings, open for today's.
        if not v_is_game and (t_end < now() or d = p_today) then
          n_as := n_as + 1;
          v_as := public.demo_id(p_slot, 13, n_as);
          insert into public.attendance_sessions (id, org_id, program_id, program_session_id, coach_id, session_date, status, roster_size, submitted_at)
          values (v_as, v_org, public.demo_id(p_slot, 5, k), v_ps, public.demo_id(p_slot, 2, 1 + (k - 1) % 4), t_start,
                  case when t_end < now() then 'submitted' else 'open' end::public.attendance_session_status,
                  case when k = 7 then 4 else 6 end, case when t_end < now() then t_end + interval '10 minutes' end);
          if t_end < now() then
            for j in 1..case when k = 7 then 4 else 6 end loop
              i := case when k = 7 then 36 + j else (k - 1) * 6 + j end;
              n_mark := n_mark + 1;
              st := case (n_mark * 7 + j) % 10 when 0 then 'absent' when 1 then 'late' when 2 then 'excused' else 'present' end;
              insert into public.attendance_marks (id, org_id, attendance_session_id, athlete_id, status, marked_by)
              values (public.demo_id(p_slot, 14, n_mark), v_org, v_as, public.demo_id(p_slot, 8, i), st::public.attendance_status, public.demo_id(p_slot, 2, 1 + (k - 1) % 4));
            end loop;
          end if;
        end if;
      end if;
      d := d + 1;
    end loop;
  end loop;

  -- Camps with registrations ------------------------------------------------------
  for j in 1..2 loop
    d := case j when 1 then make_date(sy + 1, 4, 6) else make_date(sy + 1, 7, 5) end;
    if d < p_today then d := d + 365; end if;
    insert into public.programs (id, org_id, slug, name, kind, description, price_chf, currency, capacity, starts_on, ends_on, location, is_public, is_active, status, min_age, max_age)
    values (public.demo_id(p_slot, 5, 10 + j), v_org, 'camp-' || j, camps[j], 'camp', 'Demo camp: five days, lunch included (synthetic).',
            case j when 1 then 390 else 490 end, cur, 40, d, d + 4, venues[1], true, true, 'published', 6, 17);
    insert into public.camp_editions (id, org_id, program_id, name, starts_on, ends_on, venue_id, capacity, status)
    values (public.demo_id(p_slot, 18, j), v_org, public.demo_id(p_slot, 5, 10 + j), camps[j] || ' ' || extract(year from d), d, d + 4,
            public.demo_id(p_slot, 1, 1), 40, 'published');
    for i in 1..8 loop
      insert into public.registrations (id, org_id, athlete_id, program_id, camp_edition_id, status, created_at)
      values (public.demo_id(p_slot, 9, 100 * j + i), v_org, public.demo_id(p_slot, 8, (i * 4 + j) % 30 + 1), public.demo_id(p_slot, 5, 10 + j),
              public.demo_id(p_slot, 18, j),
              case when i <= 5 then 'confirmed' when i <= 7 then 'pending' else 'waitlist' end::public.registration_status,
              now() - (i || ' days')::interval);
    end loop;
  end loop;

  -- Invoices in every state (QR-bill and card) ---------------------------------------
  for f in 1..32 loop
    n_inv := n_inv + 1;
    v_inv := public.demo_id(p_slot, 15, n_inv);
    i := case when f <= 28 then f else f + 8 end;           -- first player of the family
    k := case when i <= 36 then 1 + (i - 1) / 6 else 7 end;
    v_amount := case when k = 7 then 400 else 300 + k * 40 end;
    v_status := case f % 8 when 0 then 'paid' when 1 then 'paid' when 2 then 'sent' when 3 then 'overdue'
                           when 4 then 'overdue' when 5 then 'partially_paid' when 6 then 'draft'
                           else case when f < 10 then 'cancelled' else 'paid' end end;
    v_due := case f % 8 when 2 then p_today + 20 when 3 then p_today - 21 when 4 then p_today - 9 when 6 then p_today + 30 else p_today - 40 end;
    insert into public.invoices (id, org_id, number, family_id, athlete_id, program_id, description, currency, total_chf, subtotal_amount,
                                 tax_rate, tax_amount, tax_inclusive, reverse_charge, status, due_date, issued_at, billing_entity_id, cancelled_at, cancel_reason)
    values (v_inv, v_org, (sp->>'prefix') || '-' || sy || '-' || lpad(n_inv::text, 4, '0'), public.demo_id(p_slot, 7, f), public.demo_id(p_slot, 8, i),
            public.demo_id(p_slot, 5, k), teams[k] || ' · ' || (sp->'terms'->'season'->>'one') || ' ' || sy, cur, v_amount, v_amount,
            0, 0, false, false, 'draft', v_due, case when f % 8 = 6 then now() else (v_due - 30)::timestamptz end, v_ent1, null, null);
    insert into public.invoice_items (id, org_id, invoice_id, description, quantity, unit_price_chf, amount_chf)
    values (public.demo_id(p_slot, 16, n_inv), v_org, v_inv, teams[k], 1, v_amount, v_amount);
    if v_status <> 'draft' then
      update public.invoices set status = case when v_status = 'cancelled' then 'sent' else v_status end::public.invoice_status where id = v_inv;
    end if;
    if v_status in ('paid', 'partially_paid') then
      v_method := case when f % 8 = 1 then 'card' when f % 8 = 7 then 'twint' else 'qr_bill' end;
      insert into public.payments (id, org_id, invoice_id, amount_chf, currency, method, status, paid_at, notes)
      values (public.demo_id(p_slot, 17, n_inv), v_org, v_inv, case when v_status = 'partially_paid' then round(v_amount / 2) else v_amount end, cur,
              v_method::public.payment_method, 'succeeded', (v_due - 5)::timestamptz, 'Demo payment (synthetic)');
      if v_status = 'paid' then update public.invoices set paid_at = (v_due - 5)::timestamptz where id = v_inv; end if;
    end if;
    if v_status = 'cancelled' then
      update public.invoices set status = 'cancelled', cancelled_at = now() - interval '20 days', cancel_reason = 'Demo: registration withdrawn' where id = v_inv;
    end if;
  end loop;

  -- Camp invoices (the Sàrl entity when the club has two: card / TWINT)
  for i in 1..5 loop
    n_inv := n_inv + 1;
    v_inv := public.demo_id(p_slot, 15, n_inv);
    f := (i * 4 + 1) % 30 + 1;
    f := case when f <= 28 then f else f - 28 end;
    insert into public.invoices (id, org_id, number, family_id, athlete_id, program_id, registration_id, description, currency, total_chf, subtotal_amount,
                                 tax_rate, tax_amount, tax_inclusive, reverse_charge, status, due_date, issued_at, billing_entity_id)
    values (v_inv, v_org, (sp->>'prefix') || '-' || sy || '-' || lpad(n_inv::text, 4, '0'), public.demo_id(p_slot, 7, f), public.demo_id(p_slot, 8, (i * 4 + 1) % 30 + 1),
            public.demo_id(p_slot, 5, 11), public.demo_id(p_slot, 9, 100 + i), camps[1], cur, 390, 390, 0, 0, false, false, 'draft',
            p_today + case when i <= 2 then -10 else 15 end, now() - interval '20 days',
            case when (sp->>'two_entities')::boolean then v_ent2 else v_ent1 end);
    insert into public.invoice_items (id, org_id, invoice_id, description, quantity, unit_price_chf, amount_chf)
    values (public.demo_id(p_slot, 16, n_inv), v_org, v_inv, camps[1], 1, 390, 390);
    update public.invoices set status = 'sent' where id = v_inv;
    if i <= 2 then
      insert into public.payments (id, org_id, invoice_id, amount_chf, currency, method, status, paid_at, notes)
      values (public.demo_id(p_slot, 17, n_inv), v_org, v_inv, 390, cur, case when i = 1 then 'card' else 'twint' end::public.payment_method,
              'succeeded', now() - interval '12 days', 'Demo payment (synthetic)');
      update public.invoices set status = 'paid', paid_at = now() - interval '12 days' where id = v_inv;
    end if;
  end loop;

  -- Lessons and bookings (the individual sport) ----------------------------------------
  if is_tennis then
    insert into public.training_services (id, org_id, slug, name, tagline, duration_min, price_chf, currency, credit_category, is_active, bookable_by_families)
    values (public.demo_id(p_slot, 21, 1), v_org, 'private-60', 'Private lesson (60 min)', 'One player, one coach', 60, 90, cur, 'personal', true, true),
           (public.demo_id(p_slot, 21, 2), v_org, 'semi-private-60', 'Semi-private lesson (60 min)', 'Two players, one coach', 60, 60, cur, 'personal', true, true);
    n := 0;
    for d in select generate_series(p_today - 7, p_today + 14, interval '1 day')::date loop
      continue when extract(isodow from d)::int > 5;
      for k in 1..2 loop
        for j in 0..2 loop
          n := n + 1;
          t_start := (d + time '13:00' + j * interval '1 hour') at time zone tz;
          insert into public.coach_availability (id, org_id, coach_id, starts_at, ends_at, is_booked, venue_id, service_id, capacity)
          values (public.demo_id(p_slot, 22, n), v_org, public.demo_id(p_slot, 2, k), t_start, t_start + interval '1 hour',
                  (n % 3 = 0), public.demo_id(p_slot, 1, 1), public.demo_id(p_slot, 21, 1), 1);
          if n % 3 = 0 then
            insert into public.training_bookings (id, org_id, athlete_id, service_id, coach_id, slot_start, slot_end, status, paid_with, credits_used, price_chf, currency)
            values (public.demo_id(p_slot, 23, n), v_org, public.demo_id(p_slot, 8, 1 + n % 36), public.demo_id(p_slot, 21, 1), public.demo_id(p_slot, 2, k),
                    t_start, t_start + interval '1 hour',
                    case when t_start < now() then 'completed' else 'booked' end::public.booking_status, 'card', 0, 90, cur);
          end if;
        end loop;
      end loop;
    end loop;
  end if;

  return jsonb_build_object('org_id', v_org, 'slug', sp->>'slug', 'players', 40, 'families', 32, 'events', n_ev,
                            'attendance_sessions', n_as, 'marks', n_mark, 'rsvps', n_rsvp, 'invoices', n_inv);
end;
$$;
revoke all on function public.demo_seed_org(int, date) from public, anon, authenticated;
grant execute on function public.demo_seed_org(int, date) to service_role;

-- ---------------------------------------------------------------------------
-- Reset one demo club: ONE transaction (the RPC call), only reserved demo orgs.
-- ---------------------------------------------------------------------------
create or replace function public.demo_reset_org(p_org uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_slot  int;
  sp      jsonb;
  v_today date := (now() at time zone 'Europe/Zurich')::date;
  v_wipe  jsonb;
  v_seed  jsonb;
  l       record;
  v_email text;
begin
  if not (public.is_service_caller() or public.is_platform_admin()) then
    raise exception 'NOT_AUTHORIZED' using errcode = 'P0001';
  end if;
  -- Refuses (and rolls back) anything that is not an is_demo org in the reserved range.
  v_wipe := public.platform_demo_wipe(p_org);
  v_slot := substr(p_org::text, 5, 1)::int;
  sp := public.demo_club_spec(v_slot);

  update public.organizations set
    name = sp->>'name', country = 'CH', currency = sp->>'currency', default_locale = sp->>'locale',
    supported_locales = array(select jsonb_array_elements_text(sp->'locales')), timezone = 'Europe/Zurich',
    sport = sp->>'sport', status = 'active', data_region = 'ch', suspended_at = null, suspended_reason = null,
    branding = jsonb_build_object('app_name', sp->>'name', 'logo_url', null, 'favicon_url', null, 'dark_mode', (sp->>'dark')::boolean,
                                  'colors', sp->'colors', 'fonts', jsonb_build_object('display', 'Geist', 'ui', 'Geist', 'mono', 'Geist Mono')),
    terminology = sp->'terms'
  where id = p_org;

  v_seed := public.demo_seed_org(v_slot, v_today);

  -- Re-link the demo logins (created by scripts/demo/create-demo-logins.mjs).
  for l in select dl.user_id, dl.role, u.email from public.demo_logins dl join auth.users u on u.id = dl.user_id where dl.org_id = p_org loop
    insert into public.profiles (id, org_id, full_name, email, locale, is_active, onboarding_completed_at)
    values (l.user_id, p_org, 'Demo ' || initcap(l.role), l.email, sp->>'app_locale', true, now())
    on conflict (id) do update set org_id = excluded.org_id, full_name = excluded.full_name, is_active = true,
      onboarding_completed_at = coalesce(public.profiles.onboarding_completed_at, now());
    insert into public.staff_roles (org_id, profile_id, role) values (p_org, l.user_id, l.role::public.app_role) on conflict do nothing;
    if l.role = 'coach' then
      update public.coaches set profile_id = l.user_id where id = public.demo_id(v_slot, 2, 1);
    elsif l.role = 'parent' then
      insert into public.family_members (family_id, profile_id, relation, is_primary)
      values (public.demo_id(v_slot, 7, 1), l.user_id, 'parent', true) on conflict do nothing;
      update public.families set primary_contact_id = l.user_id where id = public.demo_id(v_slot, 7, 1);
      insert into public.notifications (id, org_id, recipient_id, type, title, body) values
        (public.demo_id(v_slot, 24, 1), p_org, l.user_id, 'payment', 'Invoice reminder (demo)', 'One invoice is open. This is demo data.'),
        (public.demo_id(v_slot, 24, 2), p_org, l.user_id, 'system', 'Welcome to the demo club', 'Everything here is synthetic and resets every night.');
    end if;
  end loop;

  insert into public.platform_audit_log (actor_id, action, org_id, details)
  values (auth.uid(), 'demo_reset', p_org, jsonb_build_object('deleted', v_wipe->'deleted', 'seed', v_seed));
  return jsonb_build_object('org_id', p_org, 'today', v_today, 'deleted', v_wipe->'deleted', 'seed', v_seed);
end;
$$;
revoke all on function public.demo_reset_org(uuid) from public, anon, authenticated;
grant execute on function public.demo_reset_org(uuid) to service_role;

-- ---------------------------------------------------------------------------
-- Create (or re-flag) the four demo orgs, then build them.
-- ---------------------------------------------------------------------------
insert into public.organizations (id, name, slug, country, currency, default_locale, supported_locales, timezone, sport, plan, status, data_region, is_demo)
select public.demo_id(s, 0, 0), public.demo_club_spec(s)->>'name', public.demo_club_spec(s)->>'slug', 'CH', public.demo_club_spec(s)->>'currency',
       public.demo_club_spec(s)->>'locale', array(select jsonb_array_elements_text(public.demo_club_spec(s)->'locales')),
       'Europe/Zurich', public.demo_club_spec(s)->>'sport', 'demo', 'active', 'ch', true
  from generate_series(1, 4) s
on conflict (id) do update set is_demo = true;

select public.demo_reset_org(public.demo_id(s, 0, 0)) as result from generate_series(1, 4) s;
