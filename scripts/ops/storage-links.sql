-- Storage links that point at ANOTHER Supabase project (e.g. production
-- images still loading from staging). Run in the SQL editor of the project
-- you are fixing.
--
-- Step 1 (read-only): list every text / jsonb value in the public schema
-- that contains a "*.supabase.co/storage/" URL. Nothing is changed.
--   select * from pg_temp.foreign_storage_links('<this project ref>');
--
-- Step 2: copy the listed objects into this project's storage with
--   node scripts/ops/copy-storage-objects.mjs  (see that file)
--
-- Step 3 (writes, only after step 2 and a backup): rewrite the host.
--   select * from pg_temp.rewrite_storage_host('<old ref>', '<this ref>', dry_run => true);   -- shows what would change
--   select * from pg_temp.rewrite_storage_host('<old ref>', '<this ref>', dry_run => false);  -- changes it
--
-- The functions live in pg_temp: they disappear when the session ends and
-- leave nothing behind in the database. No rows are deleted.

create or replace function pg_temp.foreign_storage_links(p_own_ref text)
returns table (table_name text, column_name text, row_key text, url text)
language plpgsql as $$
declare c record; r record;
begin
  for c in
    select cl.table_name, cl.column_name, cl.data_type
      from information_schema.columns cl
      join information_schema.tables tb on tb.table_schema = cl.table_schema and tb.table_name = cl.table_name and tb.table_type = 'BASE TABLE'
     where cl.table_schema = 'public' and cl.data_type in ('text', 'character varying', 'jsonb', 'json')
  loop
    for r in execute format(
      $q$select coalesce((to_jsonb(t) ->> 'id'), (to_jsonb(t) ->> 'org_id'), '?') as k, m[1] as u
           from public.%I t, regexp_matches(t.%I::text, '(https://[a-z0-9]+\.supabase\.co/storage/v1/object/[^"\s)]+)', 'g') as m
          where t.%I::text like '%%.supabase.co/storage/%%'$q$, c.table_name, c.column_name, c.column_name)
    loop
      if position(p_own_ref || '.supabase.co' in r.u) = 0 then
        table_name := c.table_name; column_name := c.column_name; row_key := r.k; url := r.u;
        return next;
      end if;
    end loop;
  end loop;
end $$;

create or replace function pg_temp.rewrite_storage_host(p_old_ref text, p_new_ref text, dry_run boolean default true)
returns table (table_name text, column_name text, rows_changed bigint)
language plpgsql as $$
declare c record; n bigint; v_old text := 'https://' || p_old_ref || '.supabase.co/storage/'; v_new text := 'https://' || p_new_ref || '.supabase.co/storage/';
begin
  if p_old_ref !~ '^[a-z0-9]{20}$' or p_new_ref !~ '^[a-z0-9]{20}$' or p_old_ref = p_new_ref then
    raise exception 'Give two different 20-character project refs';
  end if;
  for c in
    select cl.table_name, cl.column_name, cl.data_type
      from information_schema.columns cl
      join information_schema.tables tb on tb.table_schema = cl.table_schema and tb.table_name = cl.table_name and tb.table_type = 'BASE TABLE'
     where cl.table_schema = 'public' and cl.data_type in ('text', 'character varying', 'jsonb', 'json')
  loop
    execute format('select count(*) from public.%I where %I::text like %L', c.table_name, c.column_name, '%' || v_old || '%') into n;
    if n = 0 then continue; end if;
    if not dry_run then
      if c.data_type in ('jsonb', 'json') then
        execute format('update public.%I set %I = replace(%I::text, %L, %L)::%s where %I::text like %L',
          c.table_name, c.column_name, c.column_name, v_old, v_new, c.data_type, c.column_name, '%' || v_old || '%');
      else
        execute format('update public.%I set %I = replace(%I, %L, %L) where %I like %L',
          c.table_name, c.column_name, c.column_name, v_old, v_new, c.column_name, '%' || v_old || '%');
      end if;
    end if;
    table_name := c.table_name; column_name := c.column_name; rows_changed := n;
    return next;
  end loop;
end $$;
