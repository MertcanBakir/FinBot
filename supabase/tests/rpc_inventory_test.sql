-- RPC contract and role inventory. Run against an isolated database.
-- Behavioral tests belong in the domain-specific test files as well.
begin;

do $$
declare
  expected jsonb := '{
    "get_mobile_system_health": "authenticated",
    "get_my_portfolio_activity": "authenticated",
    "get_my_watchlist": "authenticated",
    "get_notification_preferences": "authenticated",
    "get_notification_preferences_v2": "authenticated",
    "get_portfolio_cash": "authenticated",
    "get_portfolio_chart": "authenticated",
    "get_portfolio_chart_return": "authenticated",
    "get_portfolio_comparison_inputs": "authenticated",
    "get_portfolio_positions": "authenticated",
    "get_portfolio_realized_pnl": "authenticated",
    "notification_worker_claim": "service_role",
    "notification_worker_due": "service_role",
    "notification_worker_finish": "service_role",
    "notification_worker_finish_tracking": "service_role",
    "notification_worker_persist": "service_role",
    "notification_worker_prepare": "service_role",
    "notification_worker_start_tracking": "service_role",
    "prune_mobile_diagnostics": "service_role",
    "record_portfolio_transaction": "authenticated",
    "refresh_portfolio_chart": "authenticated",
    "register_push_device": "authenticated",
    "reset_my_investments": "authenticated",
    "reverse_portfolio_transaction": "authenticated",
    "set_my_watchlist_item": "authenticated",
    "set_notification_preferences": "authenticated",
    "set_notification_preferences_v2": "authenticated",
    "set_portfolio_cash": "authenticated",
    "submit_mobile_diagnostics": "authenticated",
    "unregister_push_device": "authenticated"
  }'::jsonb;
  item record;
  proc record;
  missing text;
  unexpected text;
begin
  select string_agg(e.key, ', ' order by e.key) into missing
  from jsonb_each_text(expected) e
  where not exists (
    select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname = e.key
      and p.prokind = 'f' and p.prorettype not in ('trigger'::regtype, 'event_trigger'::regtype)
  );
  if missing is not null then raise exception 'Missing RPCs: %', missing; end if;

  select string_agg(distinct p.proname, ', ' order by p.proname) into unexpected
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public' and p.prokind = 'f'
    and p.prorettype not in ('trigger'::regtype, 'event_trigger'::regtype)
    and not exists (select 1 from pg_depend d where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e')
    and (has_function_privilege('authenticated', p.oid, 'EXECUTE') or has_function_privilege('anon', p.oid, 'EXECUTE') or has_function_privilege('service_role', p.oid, 'EXECUTE'))
    and not expected ? p.proname;
  if unexpected is not null then raise exception 'Unreviewed RPCs: %', unexpected; end if;

  for item in select * from jsonb_each_text(expected) loop
    for proc in
      select p.oid::regprocedure as signature, p.oid
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'public' and p.proname = item.key and p.prokind = 'f'
    loop
      if has_function_privilege('anon', proc.oid, 'EXECUTE') then
        raise exception 'Anonymous role can execute %', proc.signature;
      end if;
      if has_function_privilege('authenticated', proc.oid, 'EXECUTE') <> (item.value = 'authenticated') then
        raise exception 'Unexpected authenticated privilege for %', proc.signature;
      end if;
      if not has_function_privilege('service_role', proc.oid, 'EXECUTE') then
        raise exception 'Service role cannot execute %', proc.signature;
      end if;
    end loop;
  end loop;
end $$;

rollback;
