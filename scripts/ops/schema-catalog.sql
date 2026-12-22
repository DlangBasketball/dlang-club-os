-- Public-schema catalog fingerprint used for schema-drift checks (SEC-03).
-- Run read-only on production and on a fresh apply of supabase/migrations, then diff the
-- (kind, key, detail) rows. Function detail = md5(prosrc)|security definer|result type;
-- trigger/policy/index/constraint detail = md5 of the deparsed definition.
-- Note: Postgres 16 and 17 deparse some CHECK expressions with different parentheses.
with x as (
select 'table'::text kind, c.relname::text key, c.relkind::text detail from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind in ('r','p','v','m')
union all
select 'column', table_name||'.'||column_name, data_type||'|'||is_nullable||'|'||coalesce(column_default,'') from information_schema.columns where table_schema='public'
union all
select 'function', p.proname||'('||pg_get_function_identity_arguments(p.oid)||')', md5(coalesce(p.prosrc,''))||'|'||p.prosecdef::text||'|'||pg_get_function_result(p.oid)
  from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='public' and not exists (select 1 from pg_depend d where d.classid='pg_proc'::regclass and d.objid=p.oid and d.deptype='e')
union all
select 'trigger', c.relname||'.'||t.tgname, md5(pg_get_triggerdef(t.oid)) from pg_trigger t join pg_class c on c.oid=t.tgrelid join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and not t.tgisinternal
union all
select 'policy', tablename||'.'||policyname, md5(cmd||'|'||array_to_string(roles,',')||'|'||coalesce(qual,'')||'|'||coalesce(with_check,'')) from pg_policies where schemaname='public'
union all
select 'index', tablename||'.'||indexname, md5(indexdef) from pg_indexes where schemaname='public'
union all
select 'constraint', cl.relname||'.'||co.conname, md5(pg_get_constraintdef(co.oid)) from pg_constraint co join pg_class cl on cl.oid=co.conrelid join pg_namespace n on n.oid=cl.relnamespace where n.nspname='public'
union all
select 'enum', t.typname||'.'||e.enumlabel, '' from pg_enum e join pg_type t on t.oid=e.enumtypid join pg_namespace n on n.oid=t.typnamespace where n.nspname='public'
union all
select 'rls', c.relname, c.relrowsecurity::text from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind in ('r','p')
)
select kind, key, detail from x order by 1,2
;
