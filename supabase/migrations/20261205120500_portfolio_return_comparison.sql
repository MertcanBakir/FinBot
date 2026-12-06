-- Portfolio return summary and benchmark comparison.

-- The denominator is gross purchases, including reinvested sale proceeds.
create or replace function public.get_portfolio_chart_return(p_portfolio_id uuid, p_market text, p_currency text)
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, public, private as $$
declare
  snap public.portfolio_snapshots%rowtype;
  pnl numeric;
  invested numeric;
  missing_rate boolean;
begin
  if auth.uid() is null then raise exception 'portfolio_authentication_required'; end if;
  if not exists (select 1 from public.portfolios where id = p_portfolio_id and user_id = auth.uid() and archived_at is null) then
    raise exception 'portfolio_not_found_or_forbidden';
  end if;
  if p_market is null or p_market not in ('ALL','BIST100','NASDAQ100','CRYPTO','TEFAS','FX')
     or p_currency is null or p_currency not in ('TRY','USD') then
    raise exception 'portfolio_chart_invalid_filter';
  end if;
  select * into snap from public.portfolio_snapshots
    where portfolio_id = p_portfolio_id and snapshot_date <= (now() at time zone 'Europe/Istanbul')::date
    order by snapshot_date desc limit 1;
  if not found or snap.calculation_version < 3 or snap.captured_at is null then return null; end if;
  if p_market = 'ALL' then
    pnl := case when p_currency = 'TRY' then snap.realized_pnl_try + snap.unrealized_pnl_try
                else snap.realized_pnl_usd + snap.unrealized_pnl_usd end;
  elsif snap.market_breakdown_complete then
    select case when p_currency = 'TRY' then m.realized_pnl_try + m.unrealized_pnl_try
                else m.realized_pnl_usd + m.unrealized_pnl_usd end into pnl
      from public.portfolio_snapshot_markets m where m.snapshot_id = snap.id and m.market = p_market;
    if not found then pnl := 0; end if;
  end if;
  select coalesce(bool_or(t.transaction_currency <> p_currency and t.usd_try_rate is null), false),
    sum(case when t.transaction_currency = p_currency then t.quantity * t.unit_price
      when p_currency = 'TRY' then t.quantity * t.unit_price * t.usd_try_rate
      else t.quantity * t.unit_price / t.usd_try_rate end)
    into missing_rate, invested
    from public.portfolio_transactions t join public.instruments i on i.id = t.instrument_id
    where t.portfolio_id = p_portfolio_id and not t.is_reversed and t.transaction_type = 'BUY'
      and t.transaction_at <= snap.captured_at and t.created_at <= snap.captured_at
      and (p_market = 'ALL' or i.market = p_market);
  if missing_rate then invested := null; end if;
  return jsonb_build_object('date', snap.snapshot_date, 'capturedAt', snap.captured_at,
    'pnl', pnl, 'invested', invested, 'isPartial', snap.valuation_status = 'partial' or snap.usd_try_rate_is_stale);
end $$;
revoke all on function public.get_portfolio_chart_return(uuid, text, text) from public;
grant execute on function public.get_portfolio_chart_return(uuid, text, text) to authenticated, service_role;

create or replace function public.get_portfolio_comparison_inputs(p_portfolio_id uuid, p_market text, p_range text)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare start_date date; today date := (now() at time zone 'Europe/Istanbul')::date;
begin
 if auth.uid() is null then raise exception 'portfolio_authentication_required'; end if;
 if not exists(select 1 from public.portfolios where id=p_portfolio_id and user_id=auth.uid() and archived_at is null) then raise exception 'portfolio_not_found_or_forbidden'; end if;
 if p_market is null or p_market not in ('ALL','BIST100','NASDAQ100','CRYPTO','TEFAS','FX') or p_range is null or p_range not in ('1W','1M','3M','6M','1Y','ALL') then raise exception 'portfolio_chart_invalid_filter'; end if;
 start_date := case p_range when '1W' then today-6 when '1M' then (today-interval '1 month')::date when '3M' then (today-interval '3 months')::date when '6M' then (today-interval '6 months')::date when '1Y' then (today-interval '1 year')::date else coalesce((select min(snapshot_date) from public.portfolio_snapshots where portfolio_id=p_portfolio_id), today) end;
 if (select count(*) from public.portfolio_snapshots where portfolio_id=p_portfolio_id and snapshot_date between start_date and today) > 2500
    or (select count(*) from public.portfolio_transactions t join public.instruments i on i.id=t.instrument_id where t.portfolio_id=p_portfolio_id and (p_market='ALL' or i.market=p_market) and t.transaction_at >= (start_date::timestamp at time zone 'Europe/Istanbul')) > 20000
    or (select count(*) from public.market_benchmark_daily where price_date between start_date-7 and today) > 20000 then
    raise exception 'portfolio_comparison_range_too_large';
 end if;
 return jsonb_build_object(
 'snapshots', (select coalesce(jsonb_agg(jsonb_build_object('date',h.snapshot_date,'at',h.captured_at,'currency',h.base_currency,'fx',h.usd_try_rate,'partial', (h.valuation_status <> 'success' or exists (select 1 from public.portfolio_transactions rt join public.instruments ri on ri.id=rt.instrument_id where rt.portfolio_id=p_portfolio_id and rt.is_reversed and (p_market='ALL' or ri.market=p_market) and rt.transaction_at <= h.captured_at and rt.reversed_at > h.captured_at)),'value',case when p_market='ALL' then h.holdings_value_base when h.market_breakdown_complete then coalesce(m.holdings_value_base,0) else null end) order by h.snapshot_date),'[]'::jsonb) from public.portfolio_snapshots h left join public.portfolio_snapshot_markets m on m.snapshot_id=h.id and m.market=p_market where h.portfolio_id=p_portfolio_id and h.snapshot_date between start_date and today),
 'flows', (select coalesce(jsonb_agg(jsonb_build_object('at',t.transaction_at,'amount',t.quantity*t.unit_price,'currency',t.transaction_currency,'fx',t.usd_try_rate,'type',t.transaction_type) order by t.transaction_at,t.created_at,t.id),'[]'::jsonb) from public.portfolio_transactions t join public.instruments i on i.id=t.instrument_id where t.portfolio_id=p_portfolio_id and not t.is_reversed and (p_market='ALL' or i.market=p_market) and t.transaction_at >= (start_date::timestamp at time zone 'Europe/Istanbul')),
 'market', (select coalesce(jsonb_agg(jsonb_build_object('date',price_date,'series',series_code,'value',close_value) order by price_date),'[]'::jsonb) from public.market_benchmark_daily where price_date between start_date-7 and today),
 'inflation', (select coalesce(jsonb_agg(jsonb_build_object('month',reference_month,'series',series_code,'value',index_value,'base',base_period) order by reference_month, series_code),'[]'::jsonb) from public.inflation_benchmark_monthly where reference_month < date_trunc('month', today::timestamp)::date)
 );
end $$;
revoke all on function public.get_portfolio_comparison_inputs(uuid,text,text) from public;
grant execute on function public.get_portfolio_comparison_inputs(uuid,text,text) to authenticated, service_role;
