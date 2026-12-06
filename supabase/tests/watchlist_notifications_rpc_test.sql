-- Isolated end-to-end RPC behavior and ownership checks.
begin;
insert into auth.users(id) values
 ('a1111111-1111-4111-8111-111111111111'),
 ('b2222222-2222-4222-8222-222222222222');
insert into public.instruments(id,market,symbol,company_name,asset_type,currency,is_active)
values ('c3333333-3333-4333-8333-333333333333','BIST100','RPC_TEST_FIXTURE','RPC test fixture','stock','TRY',true);
select set_config('request.jwt.claim.sub','a1111111-1111-4111-8111-111111111111',true);
set local role authenticated;
do $$
declare r record; prefs jsonb; device uuid;
begin
 select * into r from public.set_my_watchlist_item('c3333333-3333-4333-8333-333333333333',true);
 if r.was_changed is distinct from true then raise exception 'watchlist insert failed'; end if;
 select * into r from public.set_my_watchlist_item('c3333333-3333-4333-8333-333333333333',true);
 if r.was_changed is distinct from false then raise exception 'watchlist repeat was not idempotent'; end if;
 if (select count(*) from public.get_my_watchlist()) <> 1 then raise exception 'watchlist read failed'; end if;
 begin
   perform public.get_my_watchlist(0,0); raise exception 'invalid limit accepted';
 exception when raise_exception then if sqlerrm <> 'watchlist_limit_out_of_range' then raise; end if; end;
 perform public.set_notification_preferences('Europe/Istanbul',true,false,true,true,array['TR'],2);
 prefs := public.get_notification_preferences();
 if (prefs->>'macro_morning')::boolean is distinct from false then raise exception 'legacy preferences failed'; end if;
 perform public.set_notification_preferences_v2('Europe/Istanbul',true,true,true,false,true,true,false,array['US'],3);
 prefs := public.get_notification_preferences_v2();
 if (prefs->>'economic_reminders')::boolean is distinct from true
    or (prefs->>'watchlist_earnings')::boolean is distinct from false then
   raise exception 'v2 preferences failed';
 end if;
 begin
   perform public.set_notification_preferences('Invalid/Zone',true,true,true,true,array['TR'],1);
   raise exception 'invalid timezone accepted';
 exception when raise_exception then if sqlerrm <> 'notification_invalid_preferences' then raise; end if; end;
 device := public.register_push_device('d4444444-4444-4444-8444-444444444444','e5555555-5555-4555-8555-555555555555','development','ExpoPushToken[abcdefghijklmnopqrstuv]');
 if device is null then raise exception 'device registration failed'; end if;
 perform set_config('test.device',device::text,true);
end $$;
select set_config('request.jwt.claim.sub','b2222222-2222-4222-8222-222222222222',true);
do $$
begin
 if exists(select 1 from public.get_my_watchlist()) then raise exception 'watchlist leaked between users'; end if;
 perform public.unregister_push_device(current_setting('test.device')::uuid);
end $$;
reset role;
do $$ begin
 if not exists(select 1 from notifications.devices where id=current_setting('test.device')::uuid) then
   raise exception 'another user unregistered the device';
 end if;
end $$;
select set_config('request.jwt.claim.sub','a1111111-1111-4111-8111-111111111111',true);
set local role authenticated;
do $$ begin
 perform public.unregister_push_device(current_setting('test.device')::uuid);
 perform public.set_my_watchlist_item('c3333333-3333-4333-8333-333333333333',false);
 if exists(select 1 from public.get_my_watchlist()) then raise exception 'watchlist removal failed'; end if;
end $$;
reset role;
do $$ begin
 if exists(select 1 from notifications.devices where id=current_setting('test.device')::uuid) then raise exception 'device removal failed'; end if;
end $$;
rollback;
