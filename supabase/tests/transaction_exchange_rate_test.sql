-- Fixtures and changes are rolled back; run only against the local test database.
begin;
do $$
declare
  u uuid := gen_random_uuid();
  p uuid := gen_random_uuid();
  asset uuid := gen_random_uuid();
  fx uuid;
  trade uuid := gen_random_uuid();
  quote_time timestamptz := date_trunc('second', now());
  stored_rate numeric;
  stored_time timestamptz;
  summary record;
begin
  insert into auth.users(id) values (u);
  insert into public.portfolios(id,user_id,name,base_currency,is_default)
    values (p,u,'FX capture test','TRY',false);
  insert into public.instruments(id,market,symbol,company_name,asset_type,currency)
    values (asset,'BIST100','FX_TEST_' || replace(asset::text,'-',''),'FX test','stock','TRY');
  insert into jobs.data_providers(code,name,provider_type)
    values ('TEST_FX_CAPTURE','FX capture fixture','market') on conflict(code) do nothing;
  insert into public.instruments(market,symbol,company_name,asset_type,currency,is_active)
    values ('FX','USDTRY','USD/TRY','fx','TRY',true)
    on conflict(market,symbol) do update set is_active=true,asset_type='fx',currency='TRY'
    returning id into fx;
  insert into public.instrument_latest_prices(instrument_id,price,currency,price_at,provider_code,is_stale)
    values (fx,35,'TRY',quote_time,'TEST_FX_CAPTURE',false)
    on conflict(instrument_id) do update set price=35,price_at=quote_time,is_stale=false;

  insert into public.portfolio_transactions(id,portfolio_id,instrument_id,transaction_type,
    quantity,unit_price,transaction_currency,transaction_at,client_request_id)
    values (trade,p,asset,'BUY',1,350,'TRY',now(),gen_random_uuid());
  update public.instrument_latest_prices set price=40 where instrument_id=fx;
  select usd_try_rate,usd_try_rate_at into stored_rate,stored_time
    from public.portfolio_transactions where id=trade;
  if stored_rate is distinct from 35::numeric or stored_time is distinct from quote_time then
    raise exception 'Transaction did not retain its original exchange rate';
  end if;

  insert into public.portfolio_transactions(portfolio_id,instrument_id,transaction_type,
    quantity,unit_price,transaction_currency,transaction_at,client_request_id)
    values (p,asset,'SELL',1,400,'TRY',now() + interval '1 second',gen_random_uuid());
  select * into summary from private.get_portfolio_currency_cost_at(p,asset,'infinity');
  if summary.quantity is distinct from 0 or summary.cost_try is distinct from 0 or summary.cost_usd is distinct from 0
    or summary.realized_try is distinct from 50 or summary.realized_usd is distinct from 0 then
    raise exception 'Incorrect currency-aware profit: %', row_to_json(summary);
  end if;

  update public.instrument_latest_prices set is_stale=true where instrument_id=fx;
  insert into public.portfolio_transactions(portfolio_id,instrument_id,transaction_type,
    quantity,unit_price,transaction_currency,transaction_at,client_request_id)
    values (p,asset,'BUY',1,350,'TRY',now(),gen_random_uuid()) returning usd_try_rate into stored_rate;
  if stored_rate is distinct from 40 then raise exception 'Stale quote was not captured'; end if;
end $$;
rollback;
