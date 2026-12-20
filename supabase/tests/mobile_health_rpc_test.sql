-- Health endpoint contract and access boundaries.
begin;
insert into auth.users(id) values ('f6666666-6666-4666-8666-666666666666');
select set_config('request.jwt.claim.sub','f6666666-6666-4666-8666-666666666666',true);
set local role authenticated;
do $$
begin
 if (select count(*) from public.get_mobile_system_health()) <> 12 or not exists (select from public.get_mobile_system_health() where job_code='MEMORY_EVALUATION' and sort_order=12 and category='analysis') then
   raise exception 'health job catalog changed unexpectedly';
 end if;
 if not exists(select 1 from public.get_mobile_system_health() where job_code='USDTRY_PRICE' and checked_at is not null) then
   raise exception 'health endpoint did not report FX job';
 end if;
end $$;
reset role;
set local role anon;
do $$ begin
 begin
   perform public.get_mobile_system_health();
   raise exception 'anonymous health endpoint access accepted';
 exception when insufficient_privilege then null;
 end;
end $$;
reset role;
rollback;
