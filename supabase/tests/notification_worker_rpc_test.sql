-- Exercise every worker RPC under its actual database role, then roll back.
begin;
set local role service_role;
do $$
declare sql_text text; run_id uuid; ok boolean;
begin
 foreach sql_text in array array[
  'select public.notification_worker_prepare(null,null,null)',
  'select public.notification_worker_persist(null,null,null,null,null)',
  'select public.notification_worker_due(null,null,null)',
  'select public.notification_worker_claim(null,null,null,null)',
  'select public.notification_worker_finish(null,null,null,null,null,null,null,null,null,null)',
  'select public.notification_worker_start_tracking(null,null)',
  'select public.notification_worker_finish_tracking(null,null,null,null,null)'
 ] loop
   begin
     execute sql_text;
     raise exception 'worker accepted invalid input: %',sql_text;
   exception when invalid_parameter_value then null;
   end;
 end loop;
 run_id := public.notification_worker_start_tracking(now(),0);
 if run_id is null then raise exception 'worker tracking did not start'; end if;
 ok := public.notification_worker_finish_tracking(run_id,now(),'success','{}'::jsonb,null);
 if ok is distinct from true then raise exception 'worker tracking did not finish'; end if;
end $$;
reset role;
set local role authenticated;
do $$ begin
 begin
  perform public.notification_worker_prepare(now(),gen_random_uuid(),'development');
  raise exception 'authenticated user executed worker RPC';
 exception when insufficient_privilege then null;
 end;
end $$;
reset role;
rollback;
