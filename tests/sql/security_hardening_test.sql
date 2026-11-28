\set ON_ERROR_STOP on
begin;

do $test$
declare
    v_name text;
    v_policy text;
begin
    foreach v_name in array array[
        'private.portfolio_request_keys',
        'private.investment_reset_requests'
    ] loop
        if not (select relrowsecurity from pg_catalog.pg_class
                where oid = v_name::regclass) then
            raise exception 'RLS disabled on %', v_name;
        end if;
        if pg_catalog.has_table_privilege('anon', v_name, 'SELECT')
           or pg_catalog.has_table_privilege('authenticated', v_name, 'SELECT') then
            raise exception 'Client can read %', v_name;
        end if;
    end loop;

    if pg_catalog.to_regprocedure('public.rls_auto_enable()') is not null
       and (pg_catalog.has_function_privilege('anon', 'public.rls_auto_enable()', 'EXECUTE')
            or pg_catalog.has_function_privilege('authenticated', 'public.rls_auto_enable()', 'EXECUTE')) then
        raise exception 'RLS event trigger is client executable';
    end if;

    foreach v_name in array array[
        'public.set_updated_at()',
        'analysis_backend.check_job_bindings()',
        'analysis_backend.immutable_connection_identity()',
        'analysis_backend.immutable_job_configuration()',
        'analysis_backend.immutable_binding()'
    ] loop
        if not exists (
            select 1 from pg_catalog.pg_proc
             where oid = v_name::regprocedure
               and 'search_path=""' = any(proconfig)
        ) then
            raise exception 'Mutable search_path on %', v_name;
        end if;
    end loop;

    select pg_catalog.pg_get_expr(p.polqual, p.polrelid) into v_policy
      from pg_catalog.pg_policy p
     where p.polrelid = 'public.portfolio_cash_accounts'::regclass
       and p.polname = 'Users can read own portfolio cash accounts';
    if v_policy is null or v_policy not like '%SELECT auth.uid()%'
    then
        raise exception 'Cash policy lacks a cached auth.uid() call';
    end if;
end;
$test$;

rollback;
