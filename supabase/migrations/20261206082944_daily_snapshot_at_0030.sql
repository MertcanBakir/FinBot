-- Build the previous day’s report at 00:30 using values observed at capture time.
CREATE OR REPLACE FUNCTION "private"."build_daily_portfolio_snapshot"("p_portfolio_id" "uuid", "p_snapshot_date" "date") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'public', 'private'
    AS $$
declare
  v_portfolio public.portfolios%rowtype;
  v_cutoff timestamp with time zone;
  v_fx_quote_price numeric;
  v_fx_quote_at timestamp with time zone;
  v_fx_quote_stale boolean := true;
  v_fx_quote_expired boolean := true;
  v_fx_price numeric;
  v_fx_price_at timestamp with time zone;
  v_fx_is_stale boolean := false;
  v_live_usd_try numeric;
  v_needs_fx boolean := false;
  v_cash_try numeric;
  v_cash_usd numeric;
  v_cash_base numeric := 0;
  v_holdings_base numeric := 0;
  v_cost_base numeric := 0;
  v_realized_base numeric := 0;
  v_unrealized_base numeric := 0;
  v_cost_try numeric := 0;
  v_cost_usd numeric := 0;
  v_unrealized_try numeric := 0;
  v_unrealized_usd numeric := 0;
  v_realized_try numeric := 0;
  v_realized_usd numeric := 0;
  v_has_null_cost_try boolean := false;
  v_has_null_cost_usd boolean := false;
  v_has_null_unrealized_try boolean := false;
  v_has_null_unrealized_usd boolean := false;
  v_total_base numeric;
  v_absolute_pnl_base numeric;
  v_snapshot_id uuid;
  v_market record;
  v_status text := 'success';
  v_warnings jsonb := '[]'::jsonb;
  v_position record;
  v_fx_rate numeric;
  v_market_value_base numeric;
  v_cost_basis_base numeric;
  v_pos_val_try numeric;
  v_pos_val_usd numeric;
  v_pos_unrealized_try numeric;
  v_pos_unrealized_usd numeric;
begin
  if p_snapshot_date is null
     or p_snapshot_date <> (now() at time zone 'Europe/Istanbul')::date - 1 then
    raise exception using errcode = 'P0001', message = 'portfolio_invalid_snapshot_date';
  end if;

  select * into v_portfolio
  from public.portfolios p
  where p.id = p_portfolio_id and p.archived_at is null
  for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'portfolio_snapshot_portfolio_not_found';
  end if;

  v_cutoff := clock_timestamp();
  select coalesce(sum(current_balance), 0) into v_cash_try
  from public.portfolio_cash_accounts where portfolio_id = p_portfolio_id and currency = 'TRY';
  select coalesce(sum(current_balance), 0) into v_cash_usd
  from public.portfolio_cash_accounts where portfolio_id = p_portfolio_id and currency = 'USD';

  select exists (
    select 1
    from public.portfolio_instruments pi
    join public.instruments i on i.id = pi.instrument_id
    cross join lateral private.get_portfolio_position_summary_at(
      p_portfolio_id, i.id, v_cutoff
    ) s
    where pi.portfolio_id = p_portfolio_id
      and (s.current_quantity > 0 or s.realized_pnl <> 0)
      and i.currency <> v_portfolio.base_currency
  ) or (v_portfolio.base_currency = 'TRY' and v_cash_usd <> 0)
    or (v_portfolio.base_currency = 'USD' and v_cash_try <> 0)
  into v_needs_fx;

  select
    lp.price,
    lp.price_at,
    (coalesce(lp.is_stale, true) or lp.price_at < now() - interval '98 hours'),
    (lp.price_at is null
     or lp.price_at > now() + interval '5 minutes')
  into v_fx_quote_price, v_fx_quote_at, v_fx_quote_stale, v_fx_quote_expired
  from public.instrument_latest_prices lp
  join public.instruments i on i.id = lp.instrument_id
  where i.market = 'FX' and i.symbol = 'USDTRY'
    and i.asset_type = 'fx' and i.is_active = true
  limit 1;

  if not coalesce(v_fx_quote_expired, true)
     and v_fx_quote_price is not null and v_fx_quote_price > 0
     and v_fx_quote_price not in ('NaN'::numeric, 'Infinity'::numeric, '-Infinity'::numeric) then
    v_live_usd_try := v_fx_quote_price;
  else
    v_live_usd_try := null;
  end if;

  if v_needs_fx then
    if v_live_usd_try is null then
      raise exception using errcode = 'P0001', message = 'portfolio_fx_price_missing';
    end if;
    v_fx_price := v_live_usd_try;
    v_fx_price_at := v_fx_quote_at;
    v_fx_is_stale := v_fx_quote_stale;
    if v_fx_is_stale then
      v_status := 'partial';
      v_warnings := v_warnings || jsonb_build_array('USDTRY price is stale');
    end if;
  else
    v_fx_price := 1;
    v_fx_price_at := null;
  end if;

  v_cash_base := case v_portfolio.base_currency
    when 'TRY' then v_cash_try + v_cash_usd * v_fx_price
    else v_cash_usd + v_cash_try / v_fx_price
  end;

  insert into public.portfolio_snapshots (
    portfolio_id, snapshot_date, base_currency,
    cash_value_base, holdings_value_base, total_value_base,
    total_cost_base, realized_pnl_base, unrealized_pnl_base,
    absolute_pnl_base, valuation_status, warnings,
    calculation_version
  ) values (
    p_portfolio_id, p_snapshot_date, v_portfolio.base_currency,
    0, 0, 0, 0, 0, 0, 0,
    v_status, v_warnings, 3
  )
  on conflict (portfolio_id, snapshot_date) do update
  set base_currency = excluded.base_currency,
      calculation_version = excluded.calculation_version
  returning id into v_snapshot_id;

  delete from public.portfolio_snapshot_positions where snapshot_id = v_snapshot_id;

  for v_position in
    select
      i.id as instrument_id,
      i.currency,
      s.current_quantity as quantity,
      s.remaining_cost_basis,
      s.realized_pnl,
      cc.cost_try,
      cc.cost_usd,
      lp.price,
      lp.price_at,
      lp.provider_code,
      lp.is_stale,
      lp.stale_reason
    from public.portfolio_instruments pi
    join public.instruments i on i.id = pi.instrument_id
    cross join lateral private.get_portfolio_position_summary_at(
      p_portfolio_id, i.id, v_cutoff
    ) s
    cross join lateral private.get_portfolio_currency_cost_at(
      p_portfolio_id, i.id, v_cutoff
    ) cc
    left join public.instrument_latest_prices lp on lp.instrument_id = i.id
    where pi.portfolio_id = p_portfolio_id
      and s.current_quantity > 0
    order by i.id
  loop
    if v_position.price is null then
      raise exception using
        errcode = 'P0001',
        message = 'portfolio_instrument_price_missing';
    end if;

    v_fx_rate := case
      when v_position.currency = v_portfolio.base_currency then 1
      when v_portfolio.base_currency = 'TRY' then v_fx_price
      else 1 / v_fx_price
    end;
    v_market_value_base := v_position.quantity * v_position.price * v_fx_rate;
    v_cost_basis_base := v_position.remaining_cost_basis * v_fx_rate;

    v_holdings_base := v_holdings_base + v_market_value_base;
    v_cost_base := v_cost_base + v_cost_basis_base;
    v_unrealized_base := v_unrealized_base + v_market_value_base - v_cost_basis_base;

    v_pos_val_try := case
      when v_position.currency = 'TRY' then v_position.quantity * v_position.price
      when v_live_usd_try is not null then v_position.quantity * v_position.price * v_live_usd_try
      else null
    end;
    v_pos_val_usd := case
      when v_position.currency = 'USD' then v_position.quantity * v_position.price
      when v_live_usd_try is not null then v_position.quantity * v_position.price / v_live_usd_try
      else null
    end;
    v_pos_unrealized_try := case
      when v_pos_val_try is not null and v_position.cost_try is not null
        then v_pos_val_try - v_position.cost_try
      else null
    end;
    v_pos_unrealized_usd := case
      when v_pos_val_usd is not null and v_position.cost_usd is not null
        then v_pos_val_usd - v_position.cost_usd
      else null
    end;

    if v_position.cost_try is null then v_has_null_cost_try := true; else v_cost_try := v_cost_try + v_position.cost_try; end if;
    if v_position.cost_usd is null then v_has_null_cost_usd := true; else v_cost_usd := v_cost_usd + v_position.cost_usd; end if;
    if v_pos_unrealized_try is null then v_has_null_unrealized_try := true; else v_unrealized_try := v_unrealized_try + v_pos_unrealized_try; end if;
    if v_pos_unrealized_usd is null then v_has_null_unrealized_usd := true; else v_unrealized_usd := v_unrealized_usd + v_pos_unrealized_usd; end if;

    if v_position.is_stale then
      v_status := 'partial';
      v_warnings := v_warnings || jsonb_build_array(
        format('Stale instrument price: %s', v_position.instrument_id)
      );
    end if;

    insert into public.portfolio_snapshot_positions (
      snapshot_id, instrument_id, quantity, price, price_currency,
      price_at, provider_code, fx_rate, fx_rate_at,
      market_value_base, cost_basis_base, unrealized_pnl_base,
      price_is_stale, price_stale_reason
    ) values (
      v_snapshot_id, v_position.instrument_id, v_position.quantity,
      v_position.price, v_position.currency, v_position.price_at,
      v_position.provider_code, v_fx_rate,
      case when v_fx_rate = 1 then null else v_fx_price_at end,
      v_market_value_base, v_cost_basis_base,
      v_market_value_base - v_cost_basis_base,
      v_position.is_stale, v_position.stale_reason
    );
  end loop;

  delete from public.portfolio_snapshot_markets where snapshot_id = v_snapshot_id;
  for v_market in
    select
      i.market,
      sum(case when i.currency = v_portfolio.base_currency then s.realized_pnl
               when v_portfolio.base_currency = 'TRY' then s.realized_pnl * v_fx_price
               else s.realized_pnl / v_fx_price end) as realized_base,
      case when bool_or(cc.realized_try is null) then null else coalesce(sum(cc.realized_try), 0) end as realized_try,
      case when bool_or(cc.realized_usd is null) then null else coalesce(sum(cc.realized_usd), 0) end as realized_usd,
      case when bool_or(cc.quantity > 0 and cc.cost_try is null) then null else coalesce(sum(cc.cost_try) filter (where cc.quantity > 0), 0) end as cost_try,
      case when bool_or(cc.quantity > 0 and cc.cost_usd is null) then null else coalesce(sum(cc.cost_usd) filter (where cc.quantity > 0), 0) end as cost_usd,
      case
        when bool_or(cc.quantity > 0 and (
          cc.cost_try is null
          or (i.currency <> 'TRY' and v_live_usd_try is null)
        )) then null
        else coalesce(sum(
          case
            when cc.quantity > 0 then
              (case when i.currency = 'TRY' then cc.quantity * lp.price else cc.quantity * lp.price * v_live_usd_try end) - cc.cost_try
            else 0
          end
        ), 0)
      end as unrealized_try,
      case
        when bool_or(cc.quantity > 0 and (
          cc.cost_usd is null
          or (i.currency <> 'USD' and v_live_usd_try is null)
        )) then null
        else coalesce(sum(
          case
            when cc.quantity > 0 then
              (case when i.currency = 'USD' then cc.quantity * lp.price else cc.quantity * lp.price / v_live_usd_try end) - cc.cost_usd
            else 0
          end
        ), 0)
      end as unrealized_usd
    from public.portfolio_instruments pi
    join public.instruments i on i.id = pi.instrument_id
    cross join lateral private.get_portfolio_position_summary_at(p_portfolio_id, i.id, v_cutoff) s
    cross join lateral private.get_portfolio_currency_cost_at(p_portfolio_id, i.id, v_cutoff) cc
    left join public.instrument_latest_prices lp on lp.instrument_id = i.id
    where pi.portfolio_id = p_portfolio_id
    group by i.market
  loop
    insert into public.portfolio_snapshot_markets (
      snapshot_id, market, holdings_value_base, unrealized_pnl_base, realized_pnl_base,
      cost_try, cost_usd, unrealized_pnl_try, unrealized_pnl_usd, realized_pnl_try, realized_pnl_usd
    )
    select
      v_snapshot_id,
      v_market.market,
      coalesce(sum(sp.market_value_base), 0),
      coalesce(sum(sp.unrealized_pnl_base), 0),
      v_market.realized_base,
      v_market.cost_try,
      v_market.cost_usd,
      v_market.unrealized_try,
      v_market.unrealized_usd,
      v_market.realized_try,
      v_market.realized_usd
    from public.portfolio_snapshot_positions sp
    join public.instruments i on i.id = sp.instrument_id
    where sp.snapshot_id = v_snapshot_id and i.market = v_market.market;
  end loop;

  select
    coalesce(sum(s.realized_pnl * case
      when i.currency = v_portfolio.base_currency then 1
      when v_portfolio.base_currency = 'TRY' then v_fx_price else 1 / v_fx_price end), 0),
    case when bool_or(cc.realized_try is null) then null else coalesce(sum(cc.realized_try), 0) end,
    case when bool_or(cc.realized_usd is null) then null else coalesce(sum(cc.realized_usd), 0) end
  into v_realized_base, v_realized_try, v_realized_usd
  from public.portfolio_instruments pi
  join public.instruments i on i.id = pi.instrument_id
  cross join lateral private.get_portfolio_position_summary_at(p_portfolio_id, i.id, v_cutoff) s
  cross join lateral private.get_portfolio_currency_cost_at(p_portfolio_id, i.id, v_cutoff) cc
  where pi.portfolio_id = p_portfolio_id;

  v_total_base := v_cash_base + v_holdings_base;
  v_absolute_pnl_base := v_realized_base + v_unrealized_base;

  update public.portfolio_snapshots
  set cash_value_base = v_cash_base,
      holdings_value_base = v_holdings_base,
      total_value_base = v_total_base,
      total_cost_base = v_cost_base,
      realized_pnl_base = v_realized_base,
      unrealized_pnl_base = v_unrealized_base,
      absolute_pnl_base = v_absolute_pnl_base,
      total_cost_try = case when v_has_null_cost_try then null else v_cost_try end,
      total_cost_usd = case when v_has_null_cost_usd then null else v_cost_usd end,
      unrealized_pnl_try = case when v_has_null_unrealized_try then null else v_unrealized_try end,
      unrealized_pnl_usd = case when v_has_null_unrealized_usd then null else v_unrealized_usd end,
      realized_pnl_try = v_realized_try,
      realized_pnl_usd = v_realized_usd,
      valuation_status = v_status,
      warnings = v_warnings,
      usd_try_rate = case when v_needs_fx then v_fx_price else v_live_usd_try end,
      usd_try_rate_at = case when v_needs_fx then v_fx_price_at else case when v_live_usd_try is not null then v_fx_quote_at else null end end,
      usd_try_rate_is_stale = case when v_needs_fx then coalesce(v_fx_is_stale, true) else case when v_live_usd_try is not null then coalesce(v_fx_quote_stale, true) else true end end,
      captured_at = clock_timestamp(),
      market_breakdown_complete = true,
      calculation_version = 3
  where id = v_snapshot_id;

  return jsonb_build_object(
    'snapshot_id', v_snapshot_id,
    'portfolio_id', p_portfolio_id,
    'snapshot_date', p_snapshot_date,
    'valuation_status', v_status,
    'position_count', (
      select count(*) from public.portfolio_snapshot_positions
      where snapshot_id = v_snapshot_id
    ),
    'total_value_base', v_total_base::text,
    'warnings', v_warnings
  );
end;
$$;
REVOKE ALL ON FUNCTION private.build_daily_portfolio_snapshot(uuid,date) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.resolve_daily_portfolio_snapshot(p_portfolio_id uuid, p_snapshot_date date)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
declare
 v_today date := (pg_catalog.now() at time zone 'Europe/Istanbul')::date;
 v_local_time time := (pg_catalog.now() at time zone 'Europe/Istanbul')::time;
 v_snapshot public.portfolio_snapshots%rowtype;
begin
 if p_snapshot_date is null or p_snapshot_date > v_today then
   raise exception using errcode='P0001', message='portfolio_invalid_snapshot_date';
 end if;
 perform 1 from public.portfolios where id=p_portfolio_id and archived_at is null for update;
 if not found then raise exception using errcode='P0001', message='portfolio_snapshot_portfolio_not_found'; end if;
 if p_snapshot_date = v_today then
   return private.build_portfolio_snapshot(p_portfolio_id,p_snapshot_date) || pg_catalog.jsonb_build_object('reused',false);
 end if;
 select * into v_snapshot from public.portfolio_snapshots
 where portfolio_id=p_portfolio_id and snapshot_date=p_snapshot_date and calculation_version in (2,3)
 and ((captured_at >= (p_snapshot_date::timestamp at time zone 'Europe/Istanbul') and captured_at < ((p_snapshot_date+1)::timestamp at time zone 'Europe/Istanbul'))
 or (calculation_version=3 and captured_at >= ((p_snapshot_date+1)::timestamp at time zone 'Europe/Istanbul') and captured_at < (((p_snapshot_date+1)::timestamp + interval '2 hours') at time zone 'Europe/Istanbul')));
 if found and (p_snapshot_date <> v_today-1 or v_snapshot.captured_at >= (v_today::timestamp at time zone 'Europe/Istanbul')) then
  return pg_catalog.jsonb_build_object('snapshot_id',v_snapshot.id,'snapshot_date',v_snapshot.snapshot_date,'valuation_status',v_snapshot.valuation_status,'total_value_base',v_snapshot.total_value_base::text,'warnings',v_snapshot.warnings,'captured_at',v_snapshot.captured_at,'reused',true);
 end if;
 if p_snapshot_date = v_today-1 and v_local_time >= time '00:30' and v_local_time < time '02:00' then
  return private.build_daily_portfolio_snapshot(p_portfolio_id,p_snapshot_date) || pg_catalog.jsonb_build_object('reused',false);
 end if;
 return pg_catalog.jsonb_build_object('valuation_status','missing','reused',false,'warnings',pg_catalog.jsonb_build_array('portfolio_snapshot_not_captured'));
end $$;
