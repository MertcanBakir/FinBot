begin;
do $$
declare u uuid := gen_random_uuid(); p uuid := gen_random_uuid(); i uuid := gen_random_uuid(); fx uuid; result jsonb;
begin
  insert into auth.users(id) values (u);
  insert into public.portfolios(id,user_id,name,base_currency,is_default) values(p,u,'Return test','TRY',false);
  insert into public.instruments(id,market,symbol,company_name,asset_type,currency)
    values(i,'BIST100','RETURN_'||replace(i::text,'-',''),'Return fixture','stock','TRY');
  insert into jobs.data_providers(code,name,provider_type) values('TEST_RETURN','Return fixture','market');
  insert into public.instruments(market,symbol,company_name,asset_type,currency,is_active)
    values('FX','USDTRY','Test USD/TRY','fx','TRY',true)
    on conflict(market,symbol) do update set asset_type='fx',currency='TRY',is_active=true returning id into fx;
  insert into public.instrument_latest_prices(instrument_id,price,currency,price_at,provider_code,is_stale)
    values(fx,40,'TRY',now(),'TEST_RETURN',false)
    on conflict(instrument_id) do update set price=40,currency='TRY',price_at=now(),provider_code=excluded.provider_code,is_stale=false;
  insert into public.portfolio_transactions(portfolio_id,instrument_id,transaction_type,quantity,unit_price,transaction_currency,transaction_at,client_request_id,usd_try_rate,usd_try_rate_at)
    values(p,i,'BUY',2,100,'TRY',now()-interval '1 hour',gen_random_uuid(),40,now());
  insert into public.portfolio_snapshots(portfolio_id,snapshot_date,base_currency,cash_value_base,holdings_value_base,total_value_base,total_cost_base,realized_pnl_base,unrealized_pnl_base,absolute_pnl_base,calculation_version,captured_at,market_breakdown_complete,realized_pnl_try,unrealized_pnl_try,realized_pnl_usd,unrealized_pnl_usd)
    values(p,(now() at time zone 'Europe/Istanbul')::date,'TRY',0,220,220,200,10,10,20,3,now(),true,10,10,0.25,0.25);
  perform set_config('request.jwt.claim.sub',u::text,true);
  result := public.get_portfolio_chart_return(p,'ALL','TRY');
  if (result->>'invested')::numeric <> 200 or (result->>'pnl')::numeric <> 20 then raise exception 'TRY return incorrect: %', result; end if;
  result := public.get_portfolio_chart_return(p,'ALL','USD');
  if (result->>'invested')::numeric <> 5 or (result->>'pnl')::numeric <> 0.5 then raise exception 'USD return incorrect: %', result; end if;
  update public.portfolio_transactions set usd_try_rate=null, usd_try_rate_at=null where portfolio_id=p;
  result := public.get_portfolio_chart_return(p,'ALL','USD');
  if result->>'invested' is not null then raise exception 'Missing FX was ignored'; end if;
  update public.portfolio_transactions set is_reversed=true, reversed_at=now()+interval '1 minute',
    reversal_reason='Test', reversal_client_request_id=gen_random_uuid() where portfolio_id=p;
  result := public.get_portfolio_comparison_inputs(p,'ALL','ALL');
  if (result->'snapshots'->0->>'partial')::boolean is distinct from true then raise exception 'Reversed transaction historical snapshot was not marked incomplete'; end if;
  -- The transaction and its reversal are both between these two snapshots.
  insert into public.portfolio_snapshots(portfolio_id,snapshot_date,base_currency,cash_value_base,holdings_value_base,total_value_base,total_cost_base,realized_pnl_base,unrealized_pnl_base,absolute_pnl_base,calculation_version,captured_at,market_breakdown_complete)
    values(p,(now() at time zone 'Europe/Istanbul')::date-1,'TRY',0,0,0,0,0,0,0,3,now()-interval '2 hours',true);
  update public.portfolio_transactions set reversed_at=now()-interval '30 minutes' where portfolio_id=p;
  result := public.get_portfolio_comparison_inputs(p,'ALL','ALL');
  if exists(select 1 from jsonb_array_elements(result->'snapshots') item where (item->>'partial')::boolean) then raise exception 'Same-interval reversal incorrectly marked snapshots partial'; end if;
  -- A reversal after the latest snapshot invalidates that snapshot only.
  update public.portfolio_transactions set reversed_at=now()+interval '1 minute' where portfolio_id=p;
  result := public.get_portfolio_comparison_inputs(p,'ALL','ALL');
  if (result->'snapshots'->0->>'partial')::boolean is distinct from false or (result->'snapshots'->1->>'partial')::boolean is distinct from true then raise exception 'Reversal snapshot boundaries incorrect'; end if;

  insert into public.inflation_benchmark_monthly(series_code,reference_month,index_value,base_period,provider_code,first_observed_at)
    values('TR_CPI',(date_trunc('month',now() at time zone 'Europe/Istanbul') - interval '2 months')::date, 123, 'TEST', 'TUIK', now()+interval '1 year')
    on conflict(series_code,reference_month) do update set index_value=excluded.index_value,base_period=excluded.base_period,first_observed_at=excluded.first_observed_at;
  insert into public.market_benchmark_daily(series_code,price_date,close_value,currency,provider_code,fetched_at)
    values('BIST100',(now() at time zone 'Europe/Istanbul')::date-1,1234,'TRY','YAHOO_FINANCE',now()+interval '1 year')
    on conflict(series_code,price_date) do update set close_value=excluded.close_value,fetched_at=excluded.fetched_at;
  result := public.get_portfolio_comparison_inputs(p,'ALL','ALL');
  if not exists(select 1 from jsonb_array_elements(result->'inflation') item where item->>'series'='TR_CPI' and (item->>'value')::numeric=123 and item->>'base'='TEST') then raise exception 'Inflation reference month was filtered by insertion time'; end if;
  if not exists(select 1 from jsonb_array_elements(result->'market') item where item->>'series'='BIST100' and (item->>'value')::numeric=1234) then raise exception 'Benchmark price date was filtered by insertion time'; end if;
  perform set_config('request.jwt.claim.sub',gen_random_uuid()::text,true);
  begin perform public.get_portfolio_chart_return(p,'ALL','TRY'); raise exception 'Cross-user return accepted';
  exception when raise_exception then if sqlerrm <> 'portfolio_not_found_or_forbidden' then raise; end if; end;
end $$;
rollback;
