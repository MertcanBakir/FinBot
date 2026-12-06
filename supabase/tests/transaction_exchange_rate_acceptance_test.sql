-- Local acceptance tests. All fixtures and quote changes are rolled back.
-- Run with psql -v ON_ERROR_STOP=1; these tests may expose unfinished behavior.
begin;
do $$
declare
 u uuid := gen_random_uuid(); other_user uuid := gen_random_uuid();
 p uuid := gen_random_uuid(); a uuid := gen_random_uuid(); b uuid := gen_random_uuid();
 old_asset uuid := gen_random_uuid(); fx uuid; req uuid := gen_random_uuid();
 first_id uuid; sale_id uuid; r jsonb; s record; t timestamptz := now() - interval '1 minute';
 n bigint; r_val numeric; r_ver integer; r_missing_fx boolean; r_partial boolean;
begin
 insert into auth.users(id) values (u),(other_user);
 insert into public.portfolios(id,user_id,name,base_currency,is_default) values(p,u,'FX acceptance','TRY',false);
 insert into public.instruments(id,market,symbol,company_name,asset_type,currency) values
 (a,'BIST100','FXA_'||replace(a::text,'-',''),'TRY asset','stock','TRY'),
 (b,'NASDAQ100','FXB_'||replace(b::text,'-',''),'USD asset','stock','USD'),
 (old_asset,'BIST100','FXO_'||replace(old_asset::text,'-',''),'Old asset','stock','TRY');
 insert into jobs.data_providers(code,name,provider_type) values('TEST_FX_ACCEPT','FX acceptance','market') on conflict(code) do nothing;
 insert into public.instruments(market,symbol,company_name,asset_type,currency,is_active)
 values('FX','USDTRY','USD/TRY','fx','TRY',true)
 on conflict(market,symbol) do update set asset_type='fx',currency='TRY',is_active=true returning id into fx;
 insert into public.instrument_latest_prices(instrument_id,price,currency,price_at,provider_code,is_stale)
 values(fx,20,'TRY',now(),'TEST_FX_ACCEPT',false)
 on conflict(instrument_id) do update set price=20,price_at=now(),is_stale=false;
 perform set_config('request.jwt.claim.sub',u::text,true);
 r:=public.record_portfolio_transaction(p,a,'BUY',10,100,'TRY',t,req,null);
 first_id:=(r->>'transaction_id')::uuid;
 update public.instrument_latest_prices set price=30 where instrument_id=fx;
 r:=public.record_portfolio_transaction(p,a,'BUY',10,100,'TRY',t,req,null);
 if (r->>'was_replayed')::boolean is distinct from true or (r->>'transaction_id')::uuid is distinct from first_id then raise exception 'Idempotent retry failed'; end if;
 if (select usd_try_rate from public.portfolio_transactions where id=first_id) is distinct from 20 then raise exception 'Retry changed rate'; end if;
 perform public.record_portfolio_transaction(p,a,'BUY',10,150,'TRY',t+interval '1 second',gen_random_uuid(),null);
 select * into s from private.get_portfolio_currency_cost_at(p,a,'infinity');
 if s.quantity is distinct from 20 or s.cost_try is distinct from 2500 or s.cost_usd is distinct from 100 then raise exception 'TRY buys incorrect: %',row_to_json(s); end if;
 update public.instrument_latest_prices set price=40 where instrument_id=fx;
 r:=public.record_portfolio_transaction(p,a,'SELL',10,200,'TRY',t+interval '2 seconds',gen_random_uuid(),null);
 sale_id:=(r->>'transaction_id')::uuid;
 select * into s from private.get_portfolio_currency_cost_at(p,a,'infinity');
 if s.quantity is distinct from 10 or s.cost_try is distinct from 1250 or s.cost_usd is distinct from 50 or s.realized_try is distinct from 750 or s.realized_usd is distinct from 0 then raise exception 'Partial sale incorrect: %',row_to_json(s); end if;
 perform public.reverse_portfolio_transaction(sale_id,gen_random_uuid(),'acceptance test');
 select * into s from private.get_portfolio_currency_cost_at(p,a,'infinity');
 if s.quantity is distinct from 20 or s.cost_try is distinct from 2500 or s.cost_usd is distinct from 100 or s.realized_try is distinct from 0 or s.realized_usd is distinct from 0 then raise exception 'Reversal incorrect: %',row_to_json(s); end if;
 perform public.record_portfolio_transaction(p,a,'SELL',20,200,'TRY',t+interval '3 seconds',gen_random_uuid(),null);
 select * into s from private.get_portfolio_currency_cost_at(p,a,'infinity');
 if s.quantity is distinct from 0 or s.cost_try is distinct from 0 or s.cost_usd is distinct from 0 or s.realized_try is distinct from 1500 or s.realized_usd is distinct from 0 then raise exception 'Full sale incorrect: %',row_to_json(s); end if;
 -- USD instrument: each purchase and sale uses its own quote.
 update public.instrument_latest_prices set price=20 where instrument_id=fx;
 perform public.record_portfolio_transaction(p,b,'BUY',2,10,'USD',t,gen_random_uuid(),null);
 update public.instrument_latest_prices set price=30 where instrument_id=fx;
 perform public.record_portfolio_transaction(p,b,'BUY',2,10,'USD',t+interval '1 second',gen_random_uuid(),null);
 update public.instrument_latest_prices set price=40 where instrument_id=fx;
 perform public.record_portfolio_transaction(p,b,'SELL',2,15,'USD',t+interval '2 seconds',gen_random_uuid(),null);
 select * into s from private.get_portfolio_currency_cost_at(p,b,'infinity');
 if s.quantity is distinct from 2 or s.cost_try is distinct from 500 or s.cost_usd is distinct from 20 or s.realized_try is distinct from 700 or s.realized_usd is distinct from 10 then raise exception 'USD trades incorrect: %',row_to_json(s); end if;
 -- A pre-existing row without a quote must remain unknown in its converted currency.
 perform public.record_portfolio_transaction(p,old_asset,'BUY',1,100,'TRY',t,gen_random_uuid(),null);
 update public.portfolio_transactions set usd_try_rate=null,usd_try_rate_at=null where portfolio_id=p and instrument_id=old_asset;
 select * into s from private.get_portfolio_currency_cost_at(p,old_asset,'infinity');
 if s.cost_try is distinct from 100 or s.cost_usd is not null then raise exception 'Missing historical FX was fabricated: %',row_to_json(s); end if;
 -- A provider-marked stale quote is still captured; invalid quotes are rejected atomically.
 update public.instrument_latest_prices set is_stale=true where instrument_id=fx;
 r:=public.record_portfolio_transaction(p,b,'BUY',1,10,'USD',t+interval '3 seconds',gen_random_uuid(),null);
 if (select usd_try_rate from public.portfolio_transactions where id=(r->>'transaction_id')::uuid) is distinct from 40 then raise exception 'Stale FX not recorded'; end if;
 r:=public.record_portfolio_transaction(p,b,'SELL',1,10,'USD',t+interval '4 seconds',gen_random_uuid(),null);
 if (select usd_try_rate from public.portfolio_transactions where id=(r->>'transaction_id')::uuid) is distinct from 40 then raise exception 'Stale FX sale not recorded'; end if;
 update public.instrument_latest_prices set price_at=now()+interval '1 hour' where instrument_id=fx;
 select count(*) into n from public.portfolio_transactions where portfolio_id=p;
 begin
  perform public.record_portfolio_transaction(p,b,'BUY',1,10,'USD',t,gen_random_uuid(),null);
  raise exception 'Invalid future FX accepted';
 exception when raise_exception then if sqlerrm<>'portfolio_fx_price_missing' then raise; end if; end;
 if (select count(*) from public.portfolio_transactions where portfolio_id=p) is distinct from n then raise exception 'Failed transaction left a row'; end if;

 -- Verify public RPCs and v3 snapshot/chart integration on the plan's exact example.
 delete from public.portfolio_transactions where portfolio_id=p;
 delete from public.portfolio_instruments where portfolio_id=p;
 delete from public.portfolio_snapshots where portfolio_id=p;
 update public.instrument_latest_prices set price=20,is_stale=false,price_at=now() where instrument_id=fx;
 insert into public.instrument_latest_prices(instrument_id,price,currency,price_at,provider_code,is_stale)
 values(a,1200,'TRY',now(),'TEST_FX_ACCEPT',false)
 on conflict(instrument_id) do update set price=1200,price_at=now(),is_stale=false;
 perform public.record_portfolio_transaction(p,a,'BUY',1,1000,'TRY',t,gen_random_uuid(),null);
 update public.instrument_latest_prices set price=30,is_stale=false where instrument_id=fx;
 select * into s from public.get_portfolio_positions(p) where instrument_id=a;
 if s.remaining_cost_try is distinct from 1000 or s.remaining_cost_usd is distinct from 50 or s.average_cost_try is distinct from 1000 or s.average_cost_usd is distinct from 50 then
  raise exception 'get_portfolio_positions currency cost incorrect: %', row_to_json(s);
 end if;
 perform public.refresh_portfolio_chart(p);
 select value,calculation_version into r_val,r_ver from public.get_portfolio_chart(p,'1W','ALL','TRY','PNL') order by snapshot_date desc limit 1;
 if r_ver is distinct from 3 or r_val is distinct from 200 then raise exception 'v3 TRY PNL chart incorrect: ver=%, val=%', r_ver, r_val; end if;
 select value,calculation_version into r_val,r_ver from public.get_portfolio_chart(p,'1W','ALL','USD','PNL') order by snapshot_date desc limit 1;
 if r_ver is distinct from 3 or r_val is distinct from -10 then raise exception 'v3 USD PNL chart incorrect: ver=%, val=%', r_ver, r_val; end if;
 select value into r_val from public.get_portfolio_chart(p,'1W','BIST100','USD','PNL') order by snapshot_date desc limit 1;
 if r_val is distinct from -10 then raise exception 'v3 market USD PNL chart incorrect: %', r_val; end if;

 -- A 97-hour quote remains valid for both a trade and its snapshot valuation.
 update public.instrument_latest_prices set is_stale=false,price_at=now()-interval '97 hours' where instrument_id=fx;
 r:=public.record_portfolio_transaction(p,b,'BUY',1,10,'USD',t,gen_random_uuid(),null);
 perform public.reverse_portfolio_transaction((r->>'transaction_id')::uuid,gen_random_uuid(),'98-hour threshold test');
 perform public.refresh_portfolio_chart(p);
 select value into r_val from public.get_portfolio_chart(p,'1W','ALL','USD','PNL') order by snapshot_date desc limit 1;
 if r_val is distinct from -10 then raise exception 'Snapshot rejected 97-hour FX: %', r_val; end if;

 -- An aged quote remains usable but is marked partial in the chart.
 update public.instrument_latest_prices set is_stale=false,price_at=now()-interval '99 hours' where instrument_id=fx;
 r:=public.record_portfolio_transaction(p,b,'BUY',1,10,'USD',t+interval '4 seconds',gen_random_uuid(),null);
 perform public.reverse_portfolio_transaction((r->>'transaction_id')::uuid,gen_random_uuid(),'stale quote test');
 perform public.refresh_portfolio_chart(p);
 select value,missing_fx,is_partial into r_val,r_missing_fx,r_partial from public.get_portfolio_chart(p,'1W','ALL','USD','PNL') order by snapshot_date desc limit 1;
 if r_val is distinct from -10 or r_missing_fx is distinct from false or r_partial is distinct from true then raise exception 'Stale FX chart result incorrect: val=%, missing=%, partial=%', r_val, r_missing_fx, r_partial; end if;
 update public.instrument_latest_prices set is_stale=true,price_at=now() where instrument_id=fx;
 perform public.refresh_portfolio_chart(p);
 select value,is_partial into r_val,r_partial from public.get_portfolio_chart(p,'1W','ALL','USD','PNL') order by snapshot_date desc limit 1;
 if r_val is distinct from -10 or r_partial is distinct from true then raise exception 'Provider-stale FX chart result incorrect: val=%, partial=%', r_val, r_partial; end if;
 update public.instrument_latest_prices set is_stale=false,price_at=now()+interval '1 hour' where instrument_id=fx;
 begin
  perform public.record_portfolio_transaction(p,b,'BUY',1,10,'USD',t,gen_random_uuid(),null);
  raise exception 'Future-dated FX accepted';
 exception when raise_exception then if sqlerrm<>'portfolio_fx_price_missing' then raise; end if; end;
 update public.instrument_latest_prices set is_stale=false,price_at=now() where instrument_id=fx;
 begin
  perform public.record_portfolio_transaction(p,b,'BUY',1,10,'USD',now()-interval '10 minutes',gen_random_uuid(),null);
  raise exception 'Backdated trade accepted';
 exception when raise_exception then if sqlerrm<>'portfolio_backdated_transaction_not_allowed' then raise; end if; end;

 -- Legacy row without FX: total_usd_pnl and USD chart PNL must remain null (never 0).
 perform public.record_portfolio_transaction(p,old_asset,'BUY',1,100,'TRY',t,gen_random_uuid(),null);
 update public.portfolio_transactions set usd_try_rate=null,usd_try_rate_at=null where portfolio_id=p and instrument_id=old_asset;
 perform public.record_portfolio_transaction(p,old_asset,'SELL',1,120,'TRY',t+interval '1 second',gen_random_uuid(),null);
 if (public.get_portfolio_realized_pnl(p)->>'total_try_pnl')::numeric is distinct from 20 or (public.get_portfolio_realized_pnl(p)->>'total_usd_pnl') is not null then
  raise exception 'get_portfolio_realized_pnl fabricated USD for missing FX: %', public.get_portfolio_realized_pnl(p);
 end if;
 perform public.refresh_portfolio_chart(p);
 select value,missing_fx into r_val,r_missing_fx from public.get_portfolio_chart(p,'1W','ALL','USD','PNL') order by snapshot_date desc limit 1;
 if r_val is not null or r_missing_fx is distinct from true then raise exception 'v3 USD PNL chart fabricated missing FX: val=%, missing=%', r_val, r_missing_fx; end if;

 perform set_config('request.jwt.claim.sub',other_user::text,true);
 begin
  perform public.record_portfolio_transaction(p,b,'BUY',1,10,'USD',t,gen_random_uuid(),null);
  raise exception 'Cross-user trade accepted';
 exception when raise_exception then if sqlerrm<>'portfolio_not_found_or_forbidden' then raise; end if; end;
end $$;
rollback;
