-- Harden internal tables and trigger execution without changing mobile RPC access.
begin;

-- Supabase installs this platform event-trigger function outside our baseline.
-- Its trigger continues to fire; clients have no reason to execute it directly.
do $migration$
begin
    if pg_catalog.to_regprocedure('public.rls_auto_enable()') is not null then
        revoke execute on function public.rls_auto_enable()
            from public, anon, authenticated;
    end if;
end;
$migration$;

alter table private.portfolio_request_keys enable row level security;
alter table private.investment_reset_requests enable row level security;

-- These functions are called as triggers, not as API endpoints. Built-in
-- functions remain available through pg_catalog with an empty search_path.
alter function public.set_updated_at() set search_path = '';
alter function analysis_backend.check_job_bindings() set search_path = '';
alter function analysis_backend.immutable_connection_identity() set search_path = '';
alter function analysis_backend.immutable_job_configuration() set search_path = '';
alter function analysis_backend.immutable_binding() set search_path = '';

alter policy "Users can read own portfolio cash accounts"
    on public.portfolio_cash_accounts
    using (
        exists (
            select 1
              from public.portfolios p
             where p.id = portfolio_cash_accounts.portfolio_id
               and p.user_id = (select auth.uid())
        )
    );

commit;
