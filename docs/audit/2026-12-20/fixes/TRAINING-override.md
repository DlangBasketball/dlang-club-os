# TRAINING-override: book practices outside the season dates or in a club break

Founder request (2026-12-20): coaches and admins must be able to book practices that fall outside the season's training dates or inside a club break.

Production symptom: "Add session" for U12, Tue+Wed 17:00-18:30, 21-23 Dec 2026, said "No training can be scheduled outside the season's training dates." The season window was 2026-08-17 to 2027-06-18, so that message was wrong; the real reason was the club "Christmas break" (2026-12-21 to 2027-01-08). `planWeeklySeries` skipped every date, and `addSessions` and `saveEvent` returned TRAINING_OUTSIDE_SEASON_WINDOW whatever the reason.

Revision 2 (2026-12-21) addresses the security review: S1 doc and rollout, S2 flag integrity and trigger audit, S3 org/team-scoped role check.

## Changes

### Database: `supabase/migrations/20250420108300_training_rules_override.sql` (additive, idempotent; not yet applied on prod)
- New column `events.rules_override boolean not null default false` (`add column if not exists`).
- `events_training_window_guard()` is replaced. Base: the prod definition (see drift check below).
  - **Turning the flag on** (INSERT with true, or UPDATE false -> true) requires either `public.is_service_caller()`, or `new.org_id = public.current_org_id() and (public.is_admin() or public.coach_coaches_team(new.team_id))`. Anyone else gets `NOT_AUTHORIZED` (S3).
  - **Flag integrity** (S2): `rules_override` is kept only when the row really breaks a rule: a training outside the season window of `coalesce(season_id, team.season_id)`, or in a club break that applies to that season. Otherwise the trigger silently sets it to false and the normal checks run. This applies:
    - on INSERT;
    - on UPDATE false -> true;
    - when an override row is moved, retyped or re-teamed.
  - **Switching off**: true -> false is always allowed.
  - **Effect of the flag**: with the flag on, the window and break checks are skipped.
  - **Audit**: every turn-on writes one `audit_logs` row from the trigger: `action = 'events.rules_override'`, `target_table = 'events'`, `target_id` = the event, `actor_id = auth.uid()`, and `new_data = {op, team_id, date, reason, break_label}` (no personal data). Direct PostgREST writes are therefore audited too. The action-level audit was removed so rows are not duplicated; there is one row per event.
- `trg_events_training_window` is recreated with `update of ..., rules_override` added. Prod grants `authenticated` table-level INSERT and UPDATE on `events` and has no column grants, so the column is client-writable. The trigger is the guard for it, on top of RLS `events_write`.
- `ta_apply_break(uuid)` is replaced (base: prod definition). It never cancels events with `rules_override` and writes no `event.cancel_break` row for them. `club_training_breaks_apply()` and `training_break_save()` both go through it. Privileges are restated: service_role only.
- Role helper: `coach_coaches_team(uuid)` exists on prod and in the repo. On prod it checks `team_coaches` for `team_id = p_team` and `coach_id = current_coach_id()`. That is the same test as `team_id = any(my_coach_team_ids())`, which the prod `events_write` policy uses (`my_coach_team_ids()` aggregates `team_coaches` by `current_coach_id()`).

### Server actions: `src/lib/sportsops/actions.ts` (+ pure `src/lib/sportsops/rules-override.ts`)
- New signatures:
  - `addSessions(input, force=false, overrideRules=false, skipRuleDates=false)`
  - `saveEvent(id, input, force=false, scope="one", overrideRules=false, skipRuleDates=false)`: weekly training series path only.
- **Default (ask)**: if any date breaks a rule, the action returns `{ ok:false, error:"RulesSkipped", skipped:[{date, reason, label?, startsOn?, endsOn?}], remaining, window, message }` and saves nothing.
- **`overrideRules`**: all dates are booked, and only the affected ones get `rules_override=true`.
- **`skipRuleDates`**: the affected dates are left out (the previous behaviour). If every date is affected, the message names the real reason (break label and dates, or the season window).
- The venue and coach conflict checks run after the rules step. Flow: rules prompt, then conflicts prompt, then save.
- Review nit fixed: the `saveEvent` teams read is now filtered by `.eq("org_id", me.orgId)`.

### UI
- New component: `src/components/schedule/rules-prompt.tsx`, using the warning tokens of the conflict panel.
- It is used in `add-session-form.tsx` (coach `/coach/team/weekly`, admin `/admin/schedule/sessions/new`) and in the weekly repeat of `event-form.tsx`.
- It shows each date and its reason, plus **Create anyway** and, when other dates remain, **Skip this date / these dates**.
- i18n: 15 `weeklySchedule.rules.*` keys in en, fr, de, it and es.

## Tests (rerun 2026-12-21)
- `tests/db/training_rules_override.sql`: **65/65 PASS**.
  - **A. Admin and team coach**: override allowed in a break and outside the window; refused without it.
  - **B. Wrong roles**: guardian, player, anonymous and a coach of another team are refused, through RLS.
  - **F. Trigger alone (RLS bypassed: table owner with a JWT subject)**: guardian, coach of another team and admin of another club all get `NOT_AUTHORIZED`. Without the override, the break rule still applies.
  - **E. Flag integrity**:
    - An override on an in-rules date is stored as false.
    - **A coach flipping a normal in-rules event to true succeeds, but the flag is reset to false (not refused) and no audit row is written.**
    - false -> true while moving into a break is kept and audited (`op=update`, reason `break`, break label).
    - true -> false in a break is allowed.
    - Moving an override row to an in-rules date clears the flag.
    - There is exactly one audit row per turn-on, and each row has only the 5 keys.
  - **C. Cross-tenant**: another club's admin cannot insert into this club or its team and sees 0 of its override rows.
  - **D. Breaks**: extending the break with `training_break_save` cancels the normal trainings in range, including one switched back to normal, and no override training. A service-role re-apply cancels nothing more, and so does the direct-update trigger path. A coach cannot call `ta_apply_break`.
  - **R. Re-run with real assertions**:
    - one boolean not-null default-false column;
    - exactly one trigger, including `rules_override`;
    - the guard source contains the org/team check and the audit;
    - `ta_apply_break` skips override rows and is executable by service_role only;
    - no change in event, override or audit counts;
    - the break is still enforced and the override still works.
- Full DB suite: `PGPASSWORD=postgres PGHOST=localhost PGUSER=postgres DB_TEST_PREFIX=zzO bash scripts/db-test.sh` gave **80 suites, 6310 assertions, 112 migrations: passed**.
- `npx vitest run`: **1700/1700**. `npx tsc --noEmit`: 0 errors. `i18n:check --strict`: 0 errors / 0 warnings. The client allow-list is up to date.
- **Local Supabase** (127.0.0.1:54322):
  - The updated migration is applied.
  - Production build from a private copy of the tree, served by `next start -p 3000`.
  - Playwright as admin@dlang.test and coach2@dlang.test: **16/16 PASS**. Covered: break, then venue-conflict prompt, then Create anyway (2 override rows, 2 trigger audit rows with label "Christmas break"); the partial "Skip this date" case; coach outside the window (2 override rows, 2 audit rows with actor = coach); the coach event-form weekly repeat.
- Evidence in `docs/audit/2026-12-20/evidence/override/`: `01-admin-break-prompt.png`, `02-admin-partial-skip-prompt.png`, `03-coach-outside-window-prompt.png`, `04-admin-team-schedule.png`.

## Drift check: prod vs repo bases (S1)
Prod captures are in the scratchpad (`ovr-prod/guard.sql`, `apply0.sql`, `apply1.sql`, `prod-defs.json`; read-only, 2026-12-20). Each was compared with the latest repo definition across all migrations before 108300:

| Object | Latest repo definition | Prod vs repo |
|---|---|---|
| `events_training_window_guard()` | 20250420104000 l.2933 | body identical; header identical (plpgsql, SECURITY DEFINER, search_path public) |
| `ta_apply_break(uuid)` | 20250420104000 l.2813 | identical |
| `ta_in_break(uuid,uuid,date)` | 20250420104000 l.2790 | identical (not replaced) |
| `trg_events_training_window` | 104000 | identical: `BEFORE INSERT OR UPDATE OF starts_at, series_id, type, season_id, team_id` |

There is no drift. Note: 104000 also contains an earlier `events_training_window_guard` at l.922 (without the break check). The later definition at l.2933 is the effective one and matches prod.

Other prod facts:
- `supabase_migrations.schema_migrations` does not exist on prod (`to_regclass` returns null), so this migration will **not be recorded** there. Record it in the deploy log.
- `authenticated` has table-level INSERT/UPDATE on `events` and there are no column grants, so the trigger is what protects `rules_override`.
- Schema drift unrelated to this change: prod `events` has `rsvp_deadline` and `enable_carpool`, which no repo migration creates.

## Production rollout (founder approval required; security-reviewer sign-off first)
0. **Read-only capture**, saved with the deploy log: `pg_get_functiondef` of `events_training_window_guard()`, `ta_apply_break(uuid)` and `ta_in_break(uuid,uuid,date)`; `pg_get_triggerdef` of `trg_events_training_window`; and the `events` policies. Re-diff them against the rollback below and stop if anything changed.
1. **Dry run**: run the migration inside `begin; set local lock_timeout = '5s'; \i 20250420108300_training_rules_override.sql; <verify queries>; rollback;`, then confirm with a read-only query that nothing remains (the column is absent).
2. **Apply** in a single transaction, `begin; set local lock_timeout = '5s'; <migration>; commit;`. The `add column` with a constant default is metadata-only on PG >= 11, but it and the trigger recreation take a brief ACCESS EXCLUSIVE lock on `events`. The lock timeout aborts the transaction cleanly instead of queueing behind long readers; if that happens, retry. The migration is not recorded in `schema_migrations` (the table does not exist on prod).
3. **Verify** (read-only):
   - `select column_default, is_nullable from information_schema.columns where table_schema = 'public' and table_name = 'events' and column_name = 'rules_override'` returns `false`, `NO`.
   - `pg_get_triggerdef` of `trg_events_training_window` contains `rules_override`.
   - The `events_training_window_guard` source contains `coach_coaches_team(new.team_id)`.
   - The `ta_apply_break` source contains `e.rules_override`.
4. **Deploy the app**: actions, components and catalogs. Deploy it after the DB step, because the new app writes `rules_override`.
5. **Smoke test**: as a coach, use Add session in the Christmas break. The prompt appears; Create anyway gives sessions with `rules_override = true` and one `events.rules_override` audit row each.

## Rollback
App: revert the actions, components and catalogs. Old clients call the actions with the defaults, so with the new server they get `RulesSkipped`; ship the app and DB rollbacks together.

DB: restore the **prod** definitions below, captured read-only on 2026-12-20. Keep the column (expand/contract): the old guard ignores it. Before you drop the column, note that the old `ta_apply_break` will cancel override trainings the next time a break covering them is saved.

```sql
begin;
set local lock_timeout = '5s';
CREATE OR REPLACE FUNCTION public.events_training_window_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_season uuid; v_start date; v_end date; v_day date;
begin
  if new.series_id is null or new.type <> 'training' then return new; end if;
  if tg_op = 'UPDATE' and new.starts_at is not distinct from old.starts_at and new.series_id is not distinct from old.series_id then
    return new;
  end if;
  v_season := coalesce(new.season_id, (select t.season_id from public.teams t where t.id = new.team_id));
  select s.training_starts_on, s.training_ends_on into v_start, v_end from public.seasons s where s.id = v_season;
  v_day := (new.starts_at at time zone public.ta_tz(new.org_id))::date;
  if (v_start is not null and v_day < v_start) or (v_end is not null and v_day > v_end) then
    raise exception 'TRAINING_OUTSIDE_SEASON_WINDOW' using errcode = 'P0001';
  end if;
  if tg_op = 'INSERT' and public.ta_in_break(new.org_id, v_season, v_day) then
    raise exception 'TRAINING_IN_BREAK' using errcode = 'P0001';
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.ta_apply_break(p_break uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  b       public.club_training_breaks%rowtype;
  v_ids   uuid[];
  v_skip  uuid[];
  v_id    uuid;
begin
  select * into b from public.club_training_breaks where id = p_break;
  if not found then return jsonb_build_object('cancelled', '[]'::jsonb, 'skipped_final', '[]'::jsonb); end if;
  select coalesce(array_agg(x.event_id) filter (where x.status <> 'cancelled' and not x.has_final_sheet), '{}'),
         coalesce(array_agg(x.event_id) filter (where x.status <> 'cancelled' and x.has_final_sheet), '{}')
    into v_ids, v_skip
    from public.ta_break_events(p_break) x;
  if cardinality(v_ids) > 0 then
    update public.events set status = 'cancelled', cancel_reason = left(b.label, 500)
     where id = any(v_ids) and status <> 'cancelled';
    foreach v_id in array v_ids loop
      perform public.ca_audit(b.org_id, 'event.cancel_break', 'events', v_id,
        jsonb_build_object('break_id', b.id, 'label', b.label, 'starts_on', b.starts_on, 'ends_on', b.ends_on));
    end loop;
  end if;
  return jsonb_build_object('cancelled', to_jsonb(v_ids), 'skipped_final', to_jsonb(v_skip));
end;
$function$;

drop trigger if exists trg_events_training_window on public.events;
CREATE TRIGGER trg_events_training_window BEFORE INSERT OR UPDATE OF starts_at, series_id, type, season_id, team_id ON public.events FOR EACH ROW EXECUTE FUNCTION events_training_window_guard();
commit;
```
Optional contract step, in a later release: `alter table public.events drop column if exists rules_override;`
