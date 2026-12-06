-- TRUNCATE bypasses row-level security, so client roles must not have it.
begin;
do $$
declare item record;
begin
  for item in
    select n.nspname, c.relname, c.oid
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname in ('public', 'private', 'jobs', 'notifications', 'analysis_backend')
      and c.relkind in ('r', 'p')
      and (has_table_privilege('anon', c.oid, 'TRUNCATE')
        or has_table_privilege('authenticated', c.oid, 'TRUNCATE'))
  loop
    raise exception 'Unexpected TRUNCATE privilege on %.%', item.nspname, item.relname;
  end loop;
end $$;
rollback;
