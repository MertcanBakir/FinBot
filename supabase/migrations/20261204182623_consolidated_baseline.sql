-- Create the dedicated backend role before the schema dump references it.
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'lucrari_analysis_backend') THEN
    CREATE ROLE lucrari_analysis_backend NOLOGIN;
  END IF;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'lucrari_analysis_backend' AND (rolcanlogin OR rolbypassrls OR rolsuper)) THEN
    RAISE EXCEPTION 'analysis_backend_role_has_unsafe_attributes';
  END IF;
END $$;
GRANT lucrari_analysis_backend TO postgres;



SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;


CREATE SCHEMA IF NOT EXISTS "analysis_backend";


ALTER SCHEMA "analysis_backend" OWNER TO "postgres";


COMMENT ON SCHEMA "analysis_backend" IS 'TradingAgents private backend. No mobile grants. Does not participate in investment reset.';



CREATE EXTENSION IF NOT EXISTS "pg_cron" WITH SCHEMA "pg_catalog";






CREATE SCHEMA IF NOT EXISTS "jobs";


ALTER SCHEMA "jobs" OWNER TO "postgres";


CREATE EXTENSION IF NOT EXISTS "pg_net" WITH SCHEMA "extensions";






CREATE SCHEMA IF NOT EXISTS "notifications";


ALTER SCHEMA "notifications" OWNER TO "postgres";


CREATE SCHEMA IF NOT EXISTS "private";


ALTER SCHEMA "private" OWNER TO "postgres";


COMMENT ON SCHEMA "public" IS 'standard public schema';



CREATE EXTENSION IF NOT EXISTS "pg_stat_statements" WITH SCHEMA "extensions";






CREATE EXTENSION IF NOT EXISTS "pgcrypto" WITH SCHEMA "extensions";






CREATE EXTENSION IF NOT EXISTS "supabase_vault" WITH SCHEMA "vault";






CREATE EXTENSION IF NOT EXISTS "uuid-ossp" WITH SCHEMA "extensions";






CREATE OR REPLACE FUNCTION "analysis_backend"."check_job_bindings"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
DECLARE target uuid; j analysis_backend.jobs; n integer;
BEGIN
    IF TG_TABLE_NAME='jobs' THEN
        target:=CASE WHEN TG_OP='DELETE' THEN OLD.id ELSE NEW.id END;
    ELSE
        target:=CASE WHEN TG_OP='DELETE' THEN OLD.job_id ELSE NEW.job_id END;
    END IF;
    SELECT * INTO j FROM analysis_backend.jobs WHERE id=target;
    IF NOT FOUND THEN RETURN NULL; END IF;
    SELECT count(*) INTO n FROM analysis_backend.job_model_bindings WHERE job_id=target;
    IF jsonb_typeof(j.model_settings->'quick') IS DISTINCT FROM 'object'
       OR jsonb_typeof(j.model_settings->'deep') IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION 'invalid_model_snapshot' USING ERRCODE='23514';
    END IF;
    IF j.auth_type='personal_chatgpt' THEN
        IF n<>0 OR (j.model_settings->'quick'->>'provider') IS DISTINCT FROM 'chatgpt'
                OR (j.model_settings->'deep'->>'provider') IS DISTINCT FROM 'chatgpt' THEN
            RAISE EXCEPTION 'invalid_personal_bindings' USING ERRCODE='23514';
        END IF;
    ELSIF n<>2 OR EXISTS (
        SELECT 1 FROM analysis_backend.job_model_bindings b
        JOIN analysis_backend.connections c ON (c.user_id,c.id)=(b.user_id,b.connection_id)
        WHERE b.job_id=target AND (c.provider='chatgpt'
            OR c.provider IS DISTINCT FROM j.model_settings->b.tier->>'provider'
            OR jsonb_typeof(j.model_settings->b.tier->'model') IS DISTINCT FROM 'string')
    ) THEN
        RAISE EXCEPTION 'invalid_api_bindings' USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END $$;


ALTER FUNCTION "analysis_backend"."check_job_bindings"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "analysis_backend"."immutable_binding"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
BEGIN
    IF TG_OP='UPDATE' OR EXISTS (SELECT 1 FROM analysis_backend.jobs WHERE id=OLD.job_id) THEN
        RAISE EXCEPTION 'job_binding_is_immutable' USING ERRCODE='23514';
    END IF;
    RETURN OLD;
END $$;


ALTER FUNCTION "analysis_backend"."immutable_binding"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "analysis_backend"."immutable_connection_identity"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
BEGIN
    IF (NEW.id,NEW.user_id,NEW.provider) IS DISTINCT FROM (OLD.id,OLD.user_id,OLD.provider) THEN
        RAISE EXCEPTION 'connection_identity_is_immutable' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END $$;


ALTER FUNCTION "analysis_backend"."immutable_connection_identity"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "analysis_backend"."immutable_job_configuration"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
BEGIN
    IF (NEW.id,NEW.user_id,NEW.request_key,NEW.request_hash,NEW.request,NEW.model_settings,NEW.auth_type)
       IS DISTINCT FROM (OLD.id,OLD.user_id,OLD.request_key,OLD.request_hash,OLD.request,OLD.model_settings,OLD.auth_type) THEN
        RAISE EXCEPTION 'job_configuration_is_immutable' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END $$;


ALTER FUNCTION "analysis_backend"."immutable_job_configuration"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "notifications"."earnings_source_fresh"("p_day" "date", "p_now" timestamp with time zone) RETURNS boolean
    LANGUAGE "sql" STABLE
    SET "search_path" TO ''
    AS $$
 select coalesce((select r.status='success' and r.metrics->>'database_status'='success'
  and r.finished_at>=p_now-interval '36 hours' and r.finished_at<=p_now
  and r.coverage_start<=p_day and r.coverage_end>=p_day
 from jobs.refresh_runs r where r.job_name='earnings_refresh_job'
 and r.status in ('success','partial','failed')
 order by r.started_at desc,r.created_at desc,r.id desc limit 1),false)
$$;


ALTER FUNCTION "notifications"."earnings_source_fresh"("p_day" "date", "p_now" timestamp with time zone) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "notifications"."kind_enabled"("p_user" "uuid", "p_kind" "text") RETURNS boolean
    LANGUAGE "sql" STABLE
    SET "search_path" TO ''
    AS $$
 select coalesce((select case when p_kind='macro_morning' then false
 when p_kind='economic_reminder' then p.economic_reminders
 else (pg_catalog.to_jsonb(p)->>p_kind)::boolean end
 from notifications.preferences p where p.user_id=p_user),false)
$$;


ALTER FUNCTION "notifications"."kind_enabled"("p_user" "uuid", "p_kind" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "notifications"."notice_eligible"("p_id" "uuid", "p_now" timestamp with time zone) RETURNS boolean
    LANGUAGE "plpgsql" STABLE
    SET "search_path" TO ''
    AS $$
declare o notifications.outbox; ids text[]; n bigint; content text;
begin
 select * into o from notifications.outbox where id=p_id;
 if not found then return false; end if;
 if o.kind='earnings_morning' and not exists(select 1 from public.portfolios pf
  where pf.user_id=o.user_id and pf.archived_at is null) then return false; end if;
 if o.kind='daily_portfolio' then
  return exists(select 1 from public.portfolio_snapshots s join public.portfolios pf on pf.id=s.portfolio_id
   where s.id::text=o.data->>'snapshot_id' and pf.user_id=o.user_id and pf.archived_at is null
   and s.valuation_status='success' and s.calculation_version=2)
   and (select count(*) from public.portfolios pf where pf.user_id=o.user_id and pf.archived_at is null)=1;
 end if;
 if o.kind='economic_reminder' then
  return exists(select 1 from public.economic_events e
   join notifications.event_importance m on m.event_code=e.event_code
   join notifications.preferences p on p.user_id=o.user_id
   where e.id::text=o.data->>'event_id' and e.scheduled_at=(o.data->>'scheduled_at')::timestamptz
   and e.is_active and not e.is_stale and e.last_seen_at>=p_now-interval '36 hours'
   and e.scheduled_at>p_now and e.country=any(p.countries) and m.importance>=p.min_importance);
 end if;
 if o.kind not in ('earnings_morning','earnings_midday','watchlist_earnings','earnings_today','earnings_tomorrow')
 then return true; end if;
 select count(distinct e.instrument_id),array_agg(distinct e.instrument_id::text),
  pg_catalog.string_agg(distinct e.instrument_id::text||':'||i.symbol,',' order by e.instrument_id::text||':'||i.symbol)
 into n,ids,content
 from public.earnings_events e join public.instruments i on i.id=e.instrument_id
 where e.earnings_date=o.event_date and e.is_active and not e.is_stale
 and e.last_seen_at>=p_now-interval '36 hours' and i.is_active
 and i.asset_type='stock' and i.market in ('BIST100','NASDAQ100')
 and (o.kind in ('earnings_today','earnings_tomorrow')
  or (o.kind in ('earnings_morning','earnings_midday') and exists(
   select 1 from public.portfolios pf
   cross join lateral private.get_portfolio_position_summary(pf.id,e.instrument_id) s
   where pf.user_id=o.user_id and pf.archived_at is null and s.current_quantity>0))
  or (o.kind='watchlist_earnings' and exists(select 1 from public.user_watchlist_items w
   where w.user_id=o.user_id and w.instrument_id=e.instrument_id)
   and not exists(select 1 from public.portfolios pf
    cross join lateral private.get_portfolio_position_summary(pf.id,e.instrument_id) s
    join notifications.preferences p on p.user_id=o.user_id
    where pf.user_id=o.user_id and pf.archived_at is null and s.current_quantity>0 and p.earnings_midday)));
 if o.kind='earnings_midday' then return o.event_key=any(coalesce(ids,array[]::text[])); end if;
 if n=0 then
  return o.data->>'count'='0' and o.kind in ('earnings_morning','earnings_today')
   and notifications.earnings_source_fresh(o.event_date,p_now);
 end if;
 return n::text=o.data->>'count'
 and pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(content,'UTF8')),'hex')=o.data->>'content_hash'
 and not exists(
  select 1 from pg_catalog.jsonb_array_elements_text(o.data->'instrument_ids') j(value)
  where not(j.value=any(ids)));
end $$;


ALTER FUNCTION "notifications"."notice_eligible"("p_id" "uuid", "p_now" timestamp with time zone) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."build_portfolio_snapshot"("p_portfolio_id" "uuid", "p_snapshot_date" "date") RETURNS "jsonb"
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
     or p_snapshot_date <> (now() at time zone 'Europe/Istanbul')::date then
    raise exception using errcode = 'P0001', message = 'portfolio_invalid_snapshot_date';
  end if;

  select * into v_portfolio
  from public.portfolios p
  where p.id = p_portfolio_id and p.archived_at is null
  for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'portfolio_snapshot_portfolio_not_found';
  end if;

  v_cutoff := ((p_snapshot_date + 1)::timestamp at time zone 'Europe/Istanbul')
              - interval '1 microsecond';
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


ALTER FUNCTION "private"."build_portfolio_snapshot"("p_portfolio_id" "uuid", "p_snapshot_date" "date") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."capture_portfolio_chart_snapshots"() RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'public', 'private'
    AS $$
declare p record; completed integer:=0; failed integer:=0;
begin
 if not pg_try_advisory_xact_lock(hashtextextended('portfolio_chart_snapshots',0)) then return jsonb_build_object('skipped',true); end if;
 for p in select id from public.portfolios where archived_at is null and (exists(select 1 from public.portfolio_transactions t where t.portfolio_id=portfolios.id) or exists(select 1 from public.portfolio_cash_accounts c where c.portfolio_id=portfolios.id and c.current_balance<>0)) order by id loop
  begin
   perform private.build_portfolio_snapshot(p.id,(now() at time zone 'Europe/Istanbul')::date);
   completed:=completed+1;
  exception when others then
   failed:=failed+1;
   raise warning 'Portfolio snapshot failed for %: %',p.id,sqlerrm;
  end;
 end loop;
 return jsonb_build_object('completed',completed,'failed',failed);
end $$;


ALTER FUNCTION "private"."capture_portfolio_chart_snapshots"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."capture_transaction_usd_try_rate"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'public', 'private'
    AS $$
begin
  select lp.price, lp.price_at into new.usd_try_rate, new.usd_try_rate_at
  from public.instruments i
  join public.instrument_latest_prices lp on lp.instrument_id = i.id
  where i.market = 'FX' and i.symbol = 'USDTRY' and i.asset_type = 'fx' and i.is_active
    and lp.price > 0 and lp.price not in ('NaN'::numeric, 'Infinity'::numeric, '-Infinity'::numeric)
    and lp.price_at is not null and lp.price_at <= now() + interval '5 minutes';
  if new.usd_try_rate is null or new.usd_try_rate_at is null then
    raise exception using errcode = 'P0001', message = 'portfolio_fx_price_missing';
  end if;
  return new;
end;
$$;


ALTER FUNCTION "private"."capture_transaction_usd_try_rate"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."claim_portfolio_request"("p_portfolio_id" "uuid", "p_client_request_id" "uuid", "p_action" "text", "p_payload" "jsonb") RETURNS TABLE("was_replayed" boolean, "resource_id" "uuid")
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'public', 'private'
    AS $$
declare
    v_existing private.portfolio_request_keys%rowtype;
begin
    select k.* into v_existing
    from private.portfolio_request_keys as k
    where k.portfolio_id = p_portfolio_id
      and k.client_request_id = p_client_request_id
    for update;

    if found then
        if v_existing.action is distinct from p_action
           or v_existing.payload is distinct from p_payload then
            raise exception using
                errcode = 'P0001',
                message = 'portfolio_idempotency_conflict';
        end if;
        return query select true, v_existing.resource_id;
        return;
    end if;

    insert into private.portfolio_request_keys (
        portfolio_id, client_request_id, action, payload
    ) values (
        p_portfolio_id, p_client_request_id, p_action, p_payload
    );

    return query select false, null::uuid;
end;
$$;


ALTER FUNCTION "private"."claim_portfolio_request"("p_portfolio_id" "uuid", "p_client_request_id" "uuid", "p_action" "text", "p_payload" "jsonb") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."complete_portfolio_request"("p_portfolio_id" "uuid", "p_client_request_id" "uuid", "p_resource_id" "uuid") RETURNS "void"
    LANGUAGE "sql" SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'public', 'private'
    AS $$
    update private.portfolio_request_keys
    set resource_id = p_resource_id
    where portfolio_id = p_portfolio_id
      and client_request_id = p_client_request_id;
$$;


ALTER FUNCTION "private"."complete_portfolio_request"("p_portfolio_id" "uuid", "p_client_request_id" "uuid", "p_resource_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."get_portfolio_currency_cost_at"("p_portfolio_id" "uuid", "p_instrument_id" "uuid", "p_cutoff" timestamp with time zone) RETURNS TABLE("quantity" numeric, "cost_try" numeric, "cost_usd" numeric, "realized_try" numeric, "realized_usd" numeric)
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'public', 'private'
    AS $$
declare
  t record;
  amount_try numeric;
  amount_usd numeric;
  fraction numeric;
begin
  quantity := 0; cost_try := 0; cost_usd := 0;
  realized_try := 0; realized_usd := 0;
  for t in
    select tx.transaction_type, tx.quantity, tx.unit_price, tx.transaction_currency, tx.usd_try_rate
    from public.portfolio_transactions as tx
    where tx.portfolio_id = p_portfolio_id and tx.instrument_id = p_instrument_id
      and not tx.is_reversed and tx.transaction_at <= p_cutoff
    order by tx.transaction_at, tx.created_at, tx.id
  loop
    amount_try := case when t.transaction_currency = 'TRY' then t.quantity * t.unit_price
      else t.quantity * t.unit_price * t.usd_try_rate end;
    amount_usd := case when t.transaction_currency = 'USD' then t.quantity * t.unit_price
      else t.quantity * t.unit_price / nullif(t.usd_try_rate, 0) end;
    if t.transaction_type = 'BUY' then
      quantity := quantity + t.quantity;
      cost_try := cost_try + amount_try;
      cost_usd := cost_usd + amount_usd;
    else
      if quantity <= 0 or t.quantity > quantity then
        raise exception using errcode = 'P0001', message = 'portfolio_insufficient_position';
      end if;
      fraction := t.quantity / quantity;
      realized_try := realized_try + amount_try - cost_try * fraction;
      realized_usd := realized_usd + amount_usd - cost_usd * fraction;
      cost_try := cost_try * (1 - fraction);
      cost_usd := cost_usd * (1 - fraction);
      quantity := quantity - t.quantity;
      if quantity = 0 then cost_try := 0; cost_usd := 0; end if;
    end if;
  end loop;
  return next;
end;
$$;


ALTER FUNCTION "private"."get_portfolio_currency_cost_at"("p_portfolio_id" "uuid", "p_instrument_id" "uuid", "p_cutoff" timestamp with time zone) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."get_portfolio_position_summary"("p_portfolio_id" "uuid", "p_instrument_id" "uuid") RETURNS TABLE("current_quantity" numeric, "remaining_cost_basis" numeric, "realized_pnl" numeric)
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'public', 'private'
    AS $$
 select * from private.get_portfolio_position_summary_at(p_portfolio_id,p_instrument_id,'infinity'::timestamptz);
$$;


ALTER FUNCTION "private"."get_portfolio_position_summary"("p_portfolio_id" "uuid", "p_instrument_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."get_portfolio_position_summary_at"("p_portfolio_id" "uuid", "p_instrument_id" "uuid", "p_cutoff" timestamp with time zone) RETURNS TABLE("current_quantity" numeric, "remaining_cost_basis" numeric, "realized_pnl" numeric)
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'public', 'private'
    AS $$
declare t record; sold_cost numeric;
begin
 current_quantity := 0; remaining_cost_basis := 0; realized_pnl := 0;
 for t in select * from public.portfolio_transactions
 where portfolio_id=p_portfolio_id and instrument_id=p_instrument_id
 and not is_reversed and transaction_at <= p_cutoff
 order by transaction_at, created_at, id
 loop
  if t.transaction_type='BUY' then
   current_quantity := current_quantity + t.quantity;
   remaining_cost_basis := remaining_cost_basis + t.quantity*t.unit_price;
  else
   if t.quantity > current_quantity then
    raise exception using errcode='P0001', message='portfolio_insufficient_position';
   end if;
   sold_cost := remaining_cost_basis*t.quantity/current_quantity;
   realized_pnl := realized_pnl + t.quantity*t.unit_price - sold_cost;
   remaining_cost_basis := remaining_cost_basis - sold_cost;
   current_quantity := current_quantity - t.quantity;
   if current_quantity=0 then remaining_cost_basis := 0; end if;
  end if;
 end loop;
 return next;
end $$;


ALTER FUNCTION "private"."get_portfolio_position_summary_at"("p_portfolio_id" "uuid", "p_instrument_id" "uuid", "p_cutoff" timestamp with time zone) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."resolve_daily_portfolio_snapshot"("p_portfolio_id" "uuid", "p_snapshot_date" "date") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
    v_today date := (pg_catalog.now() at time zone 'Europe/Istanbul')::date;
    v_snapshot public.portfolio_snapshots%rowtype;
begin
    if p_snapshot_date is null or p_snapshot_date > v_today then
        raise exception using errcode = 'P0001', message = 'portfolio_invalid_snapshot_date';
    end if;

    perform 1 from public.portfolios
    where id = p_portfolio_id and archived_at is null
    for update;
    if not found then
        raise exception using errcode = 'P0001', message = 'portfolio_snapshot_portfolio_not_found';
    end if;

    if p_snapshot_date = v_today then
        return private.build_portfolio_snapshot(p_portfolio_id, p_snapshot_date)
            || pg_catalog.jsonb_build_object('reused', false);
    end if;

    select * into v_snapshot from public.portfolio_snapshots
    where portfolio_id = p_portfolio_id and snapshot_date = p_snapshot_date
      and calculation_version = 2
      and captured_at >= (p_snapshot_date::timestamp at time zone 'Europe/Istanbul')
      and captured_at < ((p_snapshot_date + 1)::timestamp at time zone 'Europe/Istanbul');
    if not found then
        -- Missing history is observable but must not create invented valuations.
        return pg_catalog.jsonb_build_object(
            'valuation_status', 'missing', 'reused', false,
            'warnings', pg_catalog.jsonb_build_array('portfolio_snapshot_not_captured')
        );
    end if;

    return pg_catalog.jsonb_build_object(
        'snapshot_id', v_snapshot.id,
        'snapshot_date', v_snapshot.snapshot_date,
        'valuation_status', v_snapshot.valuation_status,
        'total_value_base', v_snapshot.total_value_base::text,
        'warnings', v_snapshot.warnings,
        'captured_at', v_snapshot.captured_at,
        'reused', true
    );
end;
$$;


ALTER FUNCTION "private"."resolve_daily_portfolio_snapshot"("p_portfolio_id" "uuid", "p_snapshot_date" "date") OWNER TO "postgres";


COMMENT ON FUNCTION "private"."resolve_daily_portfolio_snapshot"("p_portfolio_id" "uuid", "p_snapshot_date" "date") IS 'Backend only: current-day valuation or read-only reuse of a same-day captured historical valuation. No backfill.';



CREATE OR REPLACE FUNCTION "public"."get_mobile_system_health"() RETURNS TABLE("job_code" "text", "category" "text", "display_name" "text", "sort_order" integer, "execution_status" "text", "health_status" "text", "last_started_at" timestamp with time zone, "last_finished_at" timestamp with time zone, "last_success_at" timestamp with time zone, "duration_seconds" numeric, "is_overdue" boolean, "message_code" "text", "checked_at" timestamp with time zone)
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    SET "search_path" TO 'pg_catalog'
    AS $$
DECLARE
    v_checked_at timestamp with time zone := pg_catalog.now();
BEGIN
    -- 1. Fail-closed authentication gate
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION USING errcode = 'P0001', message = 'authentication_required';
    END IF;

    RETURN QUERY
    WITH job_catalog (
        job_name,
        job_code,
        category,
        display_name,
        sort_order,
        run_overdue_after,
        success_stale_after
    ) AS (
        VALUES
            ('bist_latest_prices_job'::text,           'BIST_PRICES'::text,        'prices'::text,    'BIST 100 Fiyatları'::text,     1, interval '72 hours', interval '96 hours'),
            ('nasdaq_latest_prices_job'::text,         'NASDAQ_PRICES'::text,      'prices'::text,    'ABD Hisse Fiyatları'::text,    2, interval '72 hours', interval '96 hours'),
            ('binance_crypto_latest_prices_job'::text, 'CRYPTO_PRICES'::text,      'prices'::text,    'Kripto Para Fiyatları'::text,  3, interval '14 hours', interval '24 hours'),
            ('tefas_latest_prices_job'::text,          'TEFAS_PRICES'::text,       'prices'::text,    'TEFAS Fon Fiyatları'::text,    4, interval '76 hours', interval '96 hours'),
            ('fx_latest_price_job'::text,              'USDTRY_PRICE'::text,       'prices'::text,    'USD/TRY Kuru'::text,           5, interval '76 hours', interval '96 hours'),
            ('earnings_refresh_job'::text,             'EARNINGS_CALENDAR'::text,  'calendar'::text,  'Finansal Sonuç Takvimi'::text, 6, interval '36 hours', interval '48 hours'),
            ('economic_calendar_refresh_job'::text,    'ECONOMIC_CALENDAR'::text,  'calendar'::text,  'Ekonomik Takvim'::text,        7, interval '36 hours', interval '48 hours'),
            ('portfolio_snapshots_job'::text,          'PORTFOLIO_SNAPSHOTS'::text,'portfolio'::text, 'Portföy Değerleme'::text,      8, interval '36 hours', interval '48 hours')
    ),
    latest_runs AS (
        SELECT DISTINCT ON (r.job_name)
            r.job_name,
            r.id,
            r.status,
            r.started_at,
            r.finished_at,
            CASE
                WHEN r.finished_at IS NOT NULL AND r.started_at IS NOT NULL
                THEN pg_catalog.round(
                    GREATEST(
                        EXTRACT(EPOCH FROM (r.finished_at - r.started_at))::numeric,
                        0::numeric
                    ),
                    2
                )
                ELSE NULL
            END AS duration_seconds
        FROM jobs.refresh_runs r
        WHERE r.job_name IN (SELECT jc.job_name FROM job_catalog jc)
        ORDER BY
            r.job_name,
            r.started_at DESC,
            r.created_at DESC,
            r.id DESC
    ),
    latest_successes AS (
        SELECT DISTINCT ON (r.job_name)
            r.job_name,
            r.finished_at AS last_success_at
        FROM jobs.refresh_runs r
        WHERE r.job_name IN (SELECT jc.job_name FROM job_catalog jc)
          AND r.status = 'success'
          AND r.finished_at IS NOT NULL
        ORDER BY
            r.job_name,
            r.finished_at DESC,
            r.started_at DESC,
            r.created_at DESC,
            r.id DESC
    )
    SELECT
        jc.job_code,
        jc.category,
        jc.display_name,
        jc.sort_order,

        -- execution_status: running | success | partial | failed | skipped | never_run
        COALESCE(lr.status, 'never_run'::text) AS execution_status,

        -- health_status: healthy | warning | critical | running | inactive | unknown
        CASE
            -- 1. Never run
            WHEN lr.id IS NULL THEN 'unknown'::text

            -- 2. Currently running
            WHEN lr.status = 'running' THEN
                CASE
                    WHEN lr.started_at < (v_checked_at - interval '2 hours') THEN 'critical'::text
                    ELSE 'running'::text
                END

            -- 3. Success
            WHEN lr.status = 'success' THEN
                CASE
                    WHEN lr.started_at < (v_checked_at - jc.run_overdue_after) THEN 'warning'::text
                    ELSE 'healthy'::text
                END

            -- 4. Partial
            WHEN lr.status = 'partial' THEN
                CASE
                    WHEN lr.started_at < (v_checked_at - jc.run_overdue_after) THEN 'warning'::text
                    ELSE 'warning'::text
                END

            -- 5. Failed
            WHEN lr.status = 'failed' THEN
                CASE
                    WHEN ls.last_success_at IS NOT NULL AND ls.last_success_at >= (v_checked_at - jc.success_stale_after)
                    THEN 'warning'::text
                    ELSE 'critical'::text
                END

            -- 6. Skipped
            WHEN lr.status = 'skipped' THEN
                CASE
                    WHEN lr.started_at < (v_checked_at - jc.run_overdue_after) THEN 'warning'::text
                    ELSE 'inactive'::text
                END

            ELSE 'unknown'::text
        END AS health_status,

        lr.started_at AS last_started_at,
        lr.finished_at AS last_finished_at,
        ls.last_success_at AS last_success_at,
        lr.duration_seconds,

        -- is_overdue: boolean
        CASE
            WHEN lr.id IS NULL THEN false
            WHEN lr.status = 'running' THEN (lr.started_at < (v_checked_at - interval '2 hours'))
            ELSE (lr.started_at < (v_checked_at - jc.run_overdue_after))
        END AS is_overdue,

        -- message_code: JOB_OK | JOB_PARTIAL | JOB_FAILED | JOB_OVERDUE | JOB_RUNNING | JOB_SKIPPED | JOB_NEVER_RUN
        CASE
            WHEN lr.id IS NULL THEN 'JOB_NEVER_RUN'::text
            WHEN lr.status = 'running' THEN
                CASE
                    WHEN lr.started_at < (v_checked_at - interval '2 hours') THEN 'JOB_OVERDUE'::text
                    ELSE 'JOB_RUNNING'::text
                END
            WHEN lr.status = 'success' THEN
                CASE
                    WHEN lr.started_at < (v_checked_at - jc.run_overdue_after) THEN 'JOB_OVERDUE'::text
                    ELSE 'JOB_OK'::text
                END
            WHEN lr.status = 'partial' THEN
                CASE
                    WHEN lr.started_at < (v_checked_at - jc.run_overdue_after) THEN 'JOB_OVERDUE'::text
                    ELSE 'JOB_PARTIAL'::text
                END
            WHEN lr.status = 'failed' THEN 'JOB_FAILED'::text
            WHEN lr.status = 'skipped' THEN
                CASE
                    WHEN lr.started_at < (v_checked_at - jc.run_overdue_after) THEN 'JOB_OVERDUE'::text
                    ELSE 'JOB_SKIPPED'::text
                END
            ELSE 'JOB_NEVER_RUN'::text
        END AS message_code,

        v_checked_at AS checked_at
    FROM job_catalog jc
    LEFT JOIN latest_runs lr ON lr.job_name = jc.job_name
    LEFT JOIN latest_successes ls ON ls.job_name = jc.job_name
    ORDER BY jc.sort_order ASC;
END;
$$;


ALTER FUNCTION "public"."get_mobile_system_health"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_my_portfolio_activity"("p_portfolio_id" "uuid", "p_limit" integer DEFAULT 20, "p_filter" "text" DEFAULT 'ALL'::"text", "p_search" "text" DEFAULT NULL::"text", "p_before_occurred_at" timestamp with time zone DEFAULT NULL::timestamp with time zone, "p_before_created_at" timestamp with time zone DEFAULT NULL::timestamp with time zone, "p_before_source_kind" "text" DEFAULT NULL::"text", "p_before_activity_id" "uuid" DEFAULT NULL::"uuid") RETURNS TABLE("activity_id" "uuid", "source_kind" "text", "activity_type" "text", "portfolio_id" "uuid", "instrument_id" "uuid", "symbol" "text", "company_name" "text", "market" "text", "quantity" numeric, "unit_price" numeric, "gross_amount" numeric, "currency" "text", "occurred_at" timestamp with time zone, "created_at" timestamp with time zone, "notes" "text", "is_reversed" boolean, "reversed_at" timestamp with time zone, "reversal_reason" "text", "has_more" boolean)
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
    v_user_id uuid := auth.uid();
    v_filter text;
    v_search text;
    v_cursor_part_count integer;
begin
    if v_user_id is null then
        raise exception using
            errcode = 'P0001',
            message = 'portfolio_activity_authentication_required';
    end if;

    if p_portfolio_id is null then
        raise exception using
            errcode = 'P0001',
            message = 'portfolio_activity_portfolio_required';
    end if;

    -- A single generic response deliberately avoids disclosing whether a
    -- foreign, archived, or nonexistent portfolio exists.
    if not exists (
        select 1
        from public.portfolios as p
        where p.id = p_portfolio_id
          and p.user_id = v_user_id
          and p.archived_at is null
    ) then
        raise exception using
            errcode = 'P0001',
            message = 'portfolio_activity_not_found_or_access_denied';
    end if;

    if p_limit is null or p_limit < 1 or p_limit > 100 then
        raise exception using
            errcode = 'P0001',
            message = 'portfolio_activity_limit_out_of_range';
    end if;

    v_filter := pg_catalog.upper(pg_catalog.btrim(coalesce(p_filter, '')));
    if v_filter not in ('ALL', 'BUY', 'SELL') then
        raise exception using
            errcode = 'P0001',
            message = 'portfolio_activity_invalid_filter';
    end if;

    v_search := nullif(pg_catalog.btrim(coalesce(p_search, '')), '');
    if v_search is not null and pg_catalog.char_length(v_search) > 100 then
        raise exception using
            errcode = 'P0001',
            message = 'portfolio_activity_search_too_long';
    end if;

    v_cursor_part_count :=
        (p_before_occurred_at is not null)::integer
        + (p_before_created_at is not null)::integer
        + (p_before_source_kind is not null)::integer
        + (p_before_activity_id is not null)::integer;

    if v_cursor_part_count not in (0, 4) then
        raise exception using
            errcode = 'P0001',
            message = 'portfolio_activity_incomplete_cursor';
    end if;

    if v_cursor_part_count = 4
       and p_before_source_kind not in ('TRANSACTION') then
        raise exception using
            errcode = 'P0001',
            message = 'portfolio_activity_invalid_cursor_source';
    end if;

    return query
    with unified_activity as (
        select
            t.id as activity_id,
            'TRANSACTION'::text as source_kind,
            t.transaction_type as activity_type,
            t.portfolio_id,
            t.instrument_id,
            i.symbol,
            i.company_name,
            i.market,
            t.quantity,
            t.unit_price,
            (t.quantity * t.unit_price)::numeric as gross_amount,
            t.transaction_currency as currency,
            t.transaction_at as occurred_at,
            t.created_at,
            t.notes,
            t.is_reversed,
            t.reversed_at,
            t.reversal_reason
        from public.portfolio_transactions as t
        left join public.instruments as i
          on i.id = t.instrument_id
        where t.portfolio_id = p_portfolio_id
          and (v_filter = 'ALL' or v_filter = t.transaction_type)
          and (
              v_search is null
              or pg_catalog.strpos(
                  pg_catalog.lower(coalesce(i.symbol, '')),
                  pg_catalog.lower(v_search)
              ) > 0
              or pg_catalog.strpos(
                  pg_catalog.lower(coalesce(i.company_name, '')),
                  pg_catalog.lower(v_search)
              ) > 0
          )

    ),
    cursor_filtered as (
        select ua.*
        from unified_activity as ua
        where v_cursor_part_count = 0
           or (
                ua.occurred_at,
                ua.created_at,
                ua.source_kind,
                ua.activity_id
              ) < (
                p_before_occurred_at,
                p_before_created_at,
                p_before_source_kind,
                p_before_activity_id
              )
    ),
    fetched as materialized (
        select cf.*
        from cursor_filtered as cf
        order by
            cf.occurred_at desc,
            cf.created_at desc,
            cf.source_kind desc,
            cf.activity_id desc
        limit (p_limit + 1)
    ),
    numbered as (
        select
            f.*,
            pg_catalog.row_number() over (
                order by
                    f.occurred_at desc,
                    f.created_at desc,
                    f.source_kind desc,
                    f.activity_id desc
            ) as page_row_number,
            (pg_catalog.count(*) over () > p_limit) as page_has_more
        from fetched as f
    )
    select
        n.activity_id,
        n.source_kind,
        n.activity_type,
        n.portfolio_id,
        n.instrument_id,
        n.symbol,
        n.company_name,
        n.market,
        n.quantity,
        n.unit_price,
        n.gross_amount,
        n.currency,
        n.occurred_at,
        n.created_at,
        n.notes,
        n.is_reversed,
        n.reversed_at,
        n.reversal_reason,
        n.page_has_more as has_more
    from numbered as n
    where n.page_row_number <= p_limit
    order by
        n.occurred_at desc,
        n.created_at desc,
        n.source_kind desc,
        n.activity_id desc;
end;
$$;


ALTER FUNCTION "public"."get_my_portfolio_activity"("p_portfolio_id" "uuid", "p_limit" integer, "p_filter" "text", "p_search" "text", "p_before_occurred_at" timestamp with time zone, "p_before_created_at" timestamp with time zone, "p_before_source_kind" "text", "p_before_activity_id" "uuid") OWNER TO "postgres";


COMMENT ON FUNCTION "public"."get_my_portfolio_activity"("p_portfolio_id" "uuid", "p_limit" integer, "p_filter" "text", "p_search" "text", "p_before_occurred_at" timestamp with time zone, "p_before_created_at" timestamp with time zone, "p_before_source_kind" "text", "p_before_activity_id" "uuid") IS 'Returns the authenticated owner''s existing post-reset BUY, SELL, DEPOSIT, and WITHDRAWAL rows as one deterministic keyset-paginated activity stream. It performs no current-price or FX conversion.';



CREATE OR REPLACE FUNCTION "public"."get_my_watchlist"("p_limit" integer DEFAULT 20, "p_offset" integer DEFAULT 0) RETURNS TABLE("watchlist_id" "uuid", "instrument_id" "uuid", "symbol" "text", "company_name" "text", "market" "text", "asset_type" "text", "currency" "text", "is_active" boolean, "has_price" boolean, "price" numeric, "change_amount" numeric, "change_percent" numeric, "price_at" timestamp with time zone, "price_is_stale" boolean, "stale_reason" "text", "added_at" timestamp with time zone, "total_count" bigint)
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
    v_user_id uuid := auth.uid();
begin
    if v_user_id is null then
        raise exception using
            errcode = 'P0001',
            message = 'watchlist_authentication_required';
    end if;

    if p_limit is null or p_limit < 1 or p_limit > 100 then
        raise exception using
            errcode = 'P0001',
            message = 'watchlist_limit_out_of_range';
    end if;

    if p_offset is null or p_offset < 0 then
        raise exception using
            errcode = 'P0001',
            message = 'watchlist_offset_out_of_range';
    end if;

    return query
    select
        w.id as watchlist_id,
        i.id as instrument_id,
        i.symbol,
        i.company_name,
        i.market,
        i.asset_type,
        i.currency,
        i.is_active,
        (lp.instrument_id is not null) as has_price,
        lp.price,
        lp.change_amount,
        lp.change_percent,
        lp.price_at,
        case
            when lp.instrument_id is null then null::boolean
            else lp.is_stale
        end as price_is_stale,
        lp.stale_reason,
        w.created_at as added_at,
        count(*) over () as total_count
    from public.user_watchlist_items as w
    join public.instruments as i
      on i.id = w.instrument_id
    left join public.instrument_latest_prices as lp
      on lp.instrument_id = i.id
    where w.user_id = v_user_id
    order by w.created_at desc, w.id desc
    limit p_limit
    offset p_offset;
end;
$$;


ALTER FUNCTION "public"."get_my_watchlist"("p_limit" integer, "p_offset" integer) OWNER TO "postgres";


COMMENT ON FUNCTION "public"."get_my_watchlist"("p_limit" integer, "p_offset" integer) IS 'Returns the authenticated user watchlist with nullable latest-price fields and deterministic SQL pagination.';



CREATE OR REPLACE FUNCTION "public"."get_notification_preferences"() RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare result jsonb;
begin
 if auth.uid() is null then raise exception 'notification_auth_required'; end if;
 insert into notifications.preferences(user_id) values(auth.uid()) on conflict do nothing;
 select pg_catalog.jsonb_build_object('timezone',p.timezone,'earnings_morning',p.earnings_morning,
  'macro_morning',p.economic_reminders,'earnings_midday',p.earnings_midday,
  'daily_portfolio',p.daily_portfolio,'countries',p.countries,'min_importance',p.min_importance)
 into result from notifications.preferences p where p.user_id=auth.uid();
 return result;
end $$;


ALTER FUNCTION "public"."get_notification_preferences"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_notification_preferences_v2"() RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare result jsonb;
begin
 if auth.uid() is null then raise exception 'notification_auth_required'; end if;
 insert into notifications.preferences(user_id) values(auth.uid()) on conflict do nothing;
 select pg_catalog.to_jsonb(p)-'user_id'-'macro_morning' into result
 from notifications.preferences p where p.user_id=auth.uid();
 return result;
end $$;


ALTER FUNCTION "public"."get_notification_preferences_v2"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_portfolio_cash"("p_portfolio_id" "uuid") RETURNS "jsonb"
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'public', 'private'
    AS $$
begin
 if auth.uid() is null then raise exception 'portfolio_authentication_required'; end if;
 if not exists(select 1 from public.portfolios where id=p_portfolio_id and user_id=auth.uid() and archived_at is null) then
  raise exception 'portfolio_not_found_or_forbidden'; end if;
 return jsonb_build_object('try_balance',coalesce((select current_balance from public.portfolio_cash_accounts where portfolio_id=p_portfolio_id and currency='TRY'),0),
 'usd_balance',coalesce((select current_balance from public.portfolio_cash_accounts where portfolio_id=p_portfolio_id and currency='USD'),0));
end $$;


ALTER FUNCTION "public"."get_portfolio_cash"("p_portfolio_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_portfolio_chart"("p_portfolio_id" "uuid", "p_range" "text" DEFAULT '1M'::"text", "p_market" "text" DEFAULT 'ALL'::"text", "p_currency" "text" DEFAULT 'TRY'::"text", "p_metric" "text" DEFAULT 'VALUE'::"text") RETURNS TABLE("snapshot_date" "date", "value" numeric, "calculation_version" integer, "is_partial" boolean, "missing_fx" boolean, "missing_market_pnl" boolean, "captured_at" timestamp with time zone, "source_count" bigint)
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'public', 'private'
    AS $$
declare
  since_date date;
  today date := (now() at time zone 'Europe/Istanbul')::date;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'portfolio_authentication_required';
  end if;
  if not exists (
    select 1
    from public.portfolios
    where id = p_portfolio_id
      and user_id = auth.uid()
      and archived_at is null
  ) then
    raise exception using errcode = 'P0001', message = 'portfolio_not_found_or_forbidden';
  end if;
  if p_range is null or p_range not in ('1W','1M','3M','6M','1Y','ALL')
     or p_market is null or p_market not in ('ALL','BIST100','NASDAQ100','CRYPTO','TEFAS','FX')
     or p_currency is null or p_currency not in ('TRY','USD')
     or p_metric is null or p_metric not in ('VALUE','PNL') then
    raise exception using errcode = 'P0001', message = 'portfolio_chart_invalid_filter';
  end if;

  since_date := case p_range
    when '1W' then today - 6
    when '1M' then (today - interval '1 month')::date
    when '3M' then (today - interval '3 months')::date
    when '6M' then (today - interval '6 months')::date
    when '1Y' then (today - interval '1 year')::date
    else '-infinity'::date
  end;

  if p_market <> 'ALL'
     and not exists (select 1 from public.portfolio_transactions t join public.instruments i on i.id = t.instrument_id where t.portfolio_id = p_portfolio_id and not t.is_reversed and i.market = p_market)
     and not exists (select 1 from public.portfolio_snapshot_positions sp join public.portfolio_snapshots h on h.id = sp.snapshot_id join public.instruments i on i.id = sp.instrument_id where h.portfolio_id = p_portfolio_id and i.market = p_market)
     and not exists (select 1 from public.portfolio_snapshot_markets m join public.portfolio_snapshots h on h.id = m.snapshot_id where h.portfolio_id = p_portfolio_id and m.market = p_market) then
    return;
  end if;

  return query with amounts as (
    select
      h.snapshot_date,
      h.calculation_version,
      h.valuation_status,
      h.captured_at,
      h.base_currency,
      h.usd_try_rate,
      h.usd_try_rate_is_stale,
      case
        when p_metric = 'VALUE' and p_market = 'ALL' then h.total_value_base
        when p_metric = 'VALUE' then coalesce(
          m.holdings_value_base,
          (select coalesce(sum(sp.market_value_base), 0) from public.portfolio_snapshot_positions sp join public.instruments i on i.id = sp.instrument_id where sp.snapshot_id = h.id and i.market = p_market)
        )
        when h.calculation_version >= 3 and p_market = 'ALL' then
          case when p_currency = 'TRY' then h.realized_pnl_try + h.unrealized_pnl_try
               else h.realized_pnl_usd + h.unrealized_pnl_usd end
        when h.calculation_version >= 3 and h.market_breakdown_complete then
          case
            when m.snapshot_id is null then 0
            when p_currency = 'TRY' then m.realized_pnl_try + m.unrealized_pnl_try
            else m.realized_pnl_usd + m.unrealized_pnl_usd
          end
        else null
      end as amount,
      (p_market <> 'ALL' and p_metric = 'PNL' and (h.calculation_version < 3 or not h.market_breakdown_complete)) as missing_market_pnl
    from public.portfolio_snapshots h
    left join public.portfolio_snapshot_markets m on m.snapshot_id = h.id and m.market = p_market
    where h.portfolio_id = p_portfolio_id
      and h.snapshot_date between since_date and today
  ), converted as (
    select
      a.snapshot_date,
      case
        when p_metric = 'PNL' then a.amount
        when a.base_currency = p_currency then a.amount
        when a.usd_try_rate is null then null
        when p_currency = 'TRY' then a.amount * a.usd_try_rate
        else a.amount / a.usd_try_rate
      end as value,
      a.calculation_version,
      (a.valuation_status = 'partial' or (a.base_currency <> p_currency and a.usd_try_rate_is_stale)) as is_partial,
      ((a.base_currency <> p_currency and a.usd_try_rate is null)
       or (p_metric = 'PNL' and a.calculation_version >= 3 and a.amount is null and not a.missing_market_pnl)) as missing_fx,
      a.missing_market_pnl,
      a.captured_at,
      count(*) over () as source_count,
      ntile(120) over (order by a.snapshot_date) as bucket
    from amounts a
  ), ranked as (
    select
      c.*,
      row_number() over (partition by bucket order by c.snapshot_date) as first_n,
      row_number() over (partition by bucket order by c.snapshot_date desc) as last_n,
      row_number() over (partition by bucket order by c.value asc nulls last, c.snapshot_date) as low_n,
      row_number() over (partition by bucket order by c.value desc nulls last, c.snapshot_date) as high_n,
      row_number() over (partition by bucket order by (c.value is null) desc, c.snapshot_date) as gap_n
    from converted c
  )
  select
    r.snapshot_date,
    r.value,
    r.calculation_version,
    r.is_partial,
    r.missing_fx,
    r.missing_market_pnl,
    r.captured_at,
    r.source_count
  from ranked r
  where r.source_count <= 600
     or r.first_n = 1
     or r.last_n = 1
     or r.low_n = 1
     or r.high_n = 1
     or (r.value is null and r.gap_n = 1)
  order by r.snapshot_date;
end;
$$;


ALTER FUNCTION "public"."get_portfolio_chart"("p_portfolio_id" "uuid", "p_range" "text", "p_market" "text", "p_currency" "text", "p_metric" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_portfolio_positions"("p_portfolio_id" "uuid") RETURNS TABLE("instrument_id" "uuid", "market" "text", "symbol" "text", "company_name" "text", "currency" "text", "is_visible" boolean, "quantity" numeric, "remaining_cost_basis" numeric, "average_cost" numeric, "realized_pnl" numeric, "latest_price" numeric, "change_percent" numeric, "change_amount" numeric, "price_at" timestamp with time zone, "provider_code" "text", "price_is_stale" boolean, "price_stale_reason" "text", "market_value" numeric, "unrealized_pnl" numeric, "remaining_cost_try" numeric, "remaining_cost_usd" numeric, "average_cost_try" numeric, "average_cost_usd" numeric, "realized_pnl_try" numeric, "realized_pnl_usd" numeric)
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'public', 'private'
    AS $$
begin
  if auth.uid() is null then
    raise exception using
      errcode = 'P0001',
      message = 'portfolio_authentication_required';
  end if;

  if not exists (
    select 1
    from public.portfolios p
    where p.id = p_portfolio_id
      and p.user_id = auth.uid()
      and p.archived_at is null
  ) then
    raise exception using
      errcode = 'P0001',
      message = 'portfolio_not_found_or_forbidden';
  end if;

  return query
  select
    i.id,
    i.market,
    i.symbol,
    i.company_name,
    i.currency,
    pi.is_visible,
    s.current_quantity,
    s.remaining_cost_basis,
    case
      when s.current_quantity > 0
        then s.remaining_cost_basis / s.current_quantity
    end,
    s.realized_pnl,
    lp.price,
    lp.change_percent,
    lp.change_amount,
    lp.price_at,
    lp.provider_code,
    lp.is_stale,
    lp.stale_reason,
    case
      when lp.price is not null
        then s.current_quantity * lp.price
    end,
    case
      when lp.price is not null
        then s.current_quantity * lp.price - s.remaining_cost_basis
    end,
    cc.cost_try,
    cc.cost_usd,
    case
      when s.current_quantity > 0 and cc.cost_try is not null
        then cc.cost_try / s.current_quantity
    end,
    case
      when s.current_quantity > 0 and cc.cost_usd is not null
        then cc.cost_usd / s.current_quantity
    end,
    cc.realized_try,
    cc.realized_usd
  from public.portfolio_instruments pi
  join public.instruments i on i.id = pi.instrument_id
  cross join lateral private.get_portfolio_position_summary(
    p_portfolio_id,
    i.id
  ) s
  cross join lateral private.get_portfolio_currency_cost_at(
    p_portfolio_id,
    i.id,
    'infinity'::timestamptz
  ) cc
  left join public.instrument_latest_prices lp on lp.instrument_id = i.id
  where pi.portfolio_id = p_portfolio_id
    and s.current_quantity > 0
  order by pi.display_order, i.symbol;
end;
$$;


ALTER FUNCTION "public"."get_portfolio_positions"("p_portfolio_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_portfolio_realized_pnl"("p_portfolio_id" "uuid") RETURNS "jsonb"
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'public', 'private'
    AS $$
declare
  v_legacy_try numeric;
  v_legacy_usd numeric;
  v_total_try numeric;
  v_total_usd numeric;
begin
  if auth.uid() is null then
    raise exception using errcode = 'P0001', message = 'portfolio_authentication_required';
  end if;
  if not exists (
    select 1
    from public.portfolios
    where id = p_portfolio_id
      and user_id = auth.uid()
      and archived_at is null
  ) then
    raise exception using errcode = 'P0001', message = 'portfolio_not_found_or_forbidden';
  end if;

  select
    coalesce(sum(s.realized_pnl) filter (where i.currency = 'TRY'), 0),
    coalesce(sum(s.realized_pnl) filter (where i.currency = 'USD'), 0),
    case
      when bool_or(cc.realized_try is null) then null
      else coalesce(sum(cc.realized_try), 0)
    end,
    case
      when bool_or(cc.realized_usd is null) then null
      else coalesce(sum(cc.realized_usd), 0)
    end
  into v_legacy_try, v_legacy_usd, v_total_try, v_total_usd
  from public.portfolio_instruments pi
  join public.instruments i on i.id = pi.instrument_id
  cross join lateral private.get_portfolio_position_summary(
    pi.portfolio_id,
    pi.instrument_id
  ) s
  cross join lateral private.get_portfolio_currency_cost_at(
    pi.portfolio_id,
    pi.instrument_id,
    'infinity'::timestamptz
  ) cc
  where pi.portfolio_id = p_portfolio_id;

  return jsonb_build_object(
    'try_pnl', v_legacy_try,
    'usd_pnl', v_legacy_usd,
    'total_try_pnl', v_total_try,
    'total_usd_pnl', v_total_usd
  );
end;
$$;


ALTER FUNCTION "public"."get_portfolio_realized_pnl"("p_portfolio_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."notification_worker_claim"("p_now" timestamp with time zone, "p_project_id" "uuid", "p_environment" "text", "p_receipts" boolean) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
    v_item record;
    v_lease uuid := pg_catalog.gen_random_uuid();
begin
    if p_now is null or p_project_id is null or p_receipts is null or p_environment is null
       or p_environment not in ('development', 'production')
    then
        raise exception using errcode = '22023', message = 'notification_worker_invalid_request';
    end if;

    perform pg_catalog.pg_advisory_xact_lock(710192);

    update notifications.deliveries
       set status = 'unknown', error_code = 'SEND_OUTCOME_UNKNOWN'
     where status = 'sending' and lease_until <= p_now;

    update notifications.deliveries d
       set status = 'cancelled', error_code = 'EXPIRED_OR_DISABLED'
      from notifications.outbox o,
           notifications.devices v,
           notifications.preferences p
     where d.notification_id = o.id
       and d.device_id = v.id
       and p.user_id = o.user_id
       and d.status = 'pending'
       and (
           o.expires_at <= p_now
           or not v.active
           or not notifications.kind_enabled(o.user_id, o.kind)
       );

    if p_receipts then
        select d.*, v.token, v.updated_at as device_updated_at,
               o.data, o.title, o.body, o.expires_at, o.user_id, o.kind
          into v_item
          from notifications.deliveries d
          join notifications.devices v on v.id = d.device_id
          join notifications.outbox o on o.id = d.notification_id
         where d.status = 'ticket'
           and d.next_at <= p_now
           and (d.lease_until is null or d.lease_until <= p_now)
           and v.project_id = p_project_id
           and v.environment = p_environment
         order by d.next_at
         limit 1
         for update of d skip locked;
    else
        select d.*, v.token, v.updated_at as device_updated_at,
               o.data, o.title, o.body, o.expires_at, o.user_id, o.kind
          into v_item
          from notifications.deliveries d
          join notifications.devices v on v.id = d.device_id
          join notifications.outbox o on o.id = d.notification_id
          join notifications.preferences p on p.user_id = o.user_id
         where d.status = 'pending'
           and d.next_at <= p_now
           and o.scheduled_at <= p_now
           and o.expires_at > p_now
           and v.active
           and v.project_id = p_project_id
           and v.environment = p_environment
           and notifications.kind_enabled(o.user_id, o.kind)
           and notifications.notice_eligible(o.id, p_now)
           and (
               o.kind <> 'daily_portfolio'
               or (
                   exists (
                       select 1
                         from public.portfolio_snapshots s
                         join public.portfolios pf on pf.id = s.portfolio_id
                        where s.id::text = o.data ->> 'snapshot_id'
                          and pf.user_id = o.user_id
                          and pf.archived_at is null
                          and s.valuation_status = 'success'
                          and s.calculation_version = 2
                   )
                   and (
                       select count(*)
                         from public.portfolios pf
                        where pf.user_id = o.user_id
                          and pf.archived_at is null
                   ) = 1
               )
           )
           and (
               o.kind = 'economic_reminder'
               or not exists (
                   select 1
                     from notifications.deliveries d2
                     join notifications.outbox o2 on o2.id = d2.notification_id
                    where o2.user_id = o.user_id
                      and o2.id <> o.id
                      and d2.attempted_at > p_now - interval '15 minutes'
                      and o2.kind = o.kind
               )
           )
         order by o.scheduled_at, o.created_at, d.id
         limit 1
         for update of d skip locked;
    end if;

    if not found then return null; end if;

    if not p_receipts and v_item.kind <> 'economic_reminder' then
        update notifications.deliveries d
           set next_at = greatest(d.next_at, p_now + interval '15 minutes')
          from notifications.outbox o
         where d.notification_id = o.id
           and d.status = 'pending'
           and o.user_id = v_item.user_id
           and o.id <> v_item.notification_id
           and case
               when v_item.kind in ('earnings_morning', 'macro_morning')
               then o.kind in ('earnings_morning', 'macro_morning')
               else o.kind = v_item.kind
           end;
    end if;

    update notifications.deliveries
       set lease_token = v_lease,
           lease_until = p_now + interval '2 minutes',
           status = case when p_receipts then status else 'sending' end,
           attempted_at = case when p_receipts then attempted_at else p_now end,
           device_version = case when p_receipts then device_version else v_item.device_updated_at end,
           attempts = attempts + case when p_receipts then 0 else 1 end
     where id = v_item.id;

    return pg_catalog.jsonb_build_object(
        'id', v_item.id,
        'notification_id', v_item.notification_id,
        'device_id', v_item.device_id,
        'device_version', case when p_receipts then v_item.device_version
                               else v_item.device_updated_at end,
        'lease_token', v_lease,
        'attempts', case when p_receipts then v_item.attempts
                         else v_item.attempts + 1 end,
        'ticket_id', v_item.ticket_id,
        'attempted_at', v_item.attempted_at,
        'token', v_item.token,
        'data', v_item.data,
        'title', v_item.title,
        'body', v_item.body,
        'expires_at', v_item.expires_at
    );
end;
$$;


ALTER FUNCTION "public"."notification_worker_claim"("p_now" timestamp with time zone, "p_project_id" "uuid", "p_environment" "text", "p_receipts" boolean) OWNER TO "postgres";


COMMENT ON FUNCTION "public"."notification_worker_claim"("p_now" timestamp with time zone, "p_project_id" "uuid", "p_environment" "text", "p_receipts" boolean) IS 'Service-role-only lease claim for push delivery or Expo receipt processing.';



CREATE OR REPLACE FUNCTION "public"."notification_worker_due"("p_now" timestamp with time zone, "p_project_id" "uuid", "p_environment" "text") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
    v_send boolean;
    v_receipts boolean;
begin
    if p_now is null or p_project_id is null or p_environment is null
       or p_environment not in ('development', 'production')
    then
        raise exception using errcode = '22023', message = 'notification_worker_invalid_request';
    end if;

    select exists (
        select 1
          from notifications.deliveries d
          join notifications.devices v on v.id = d.device_id
          join notifications.outbox o on o.id = d.notification_id
         where d.status = 'pending'
           and d.next_at <= p_now
           and o.scheduled_at <= p_now
           and v.project_id = p_project_id
           and v.environment = p_environment
           and (d.lease_until is null or d.lease_until <= p_now)
         limit 1
    ) into v_send;

    select exists (
        select 1
          from notifications.deliveries d
          join notifications.devices v on v.id = d.device_id
         where d.status = 'ticket'
           and d.next_at <= p_now
           and v.project_id = p_project_id
           and v.environment = p_environment
           and (d.lease_until is null or d.lease_until <= p_now)
         limit 1
    ) into v_receipts;

    return pg_catalog.jsonb_build_object('send', v_send, 'receipts', v_receipts);
end;
$$;


ALTER FUNCTION "public"."notification_worker_due"("p_now" timestamp with time zone, "p_project_id" "uuid", "p_environment" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."notification_worker_finish"("p_delivery_id" "uuid", "p_lease_token" "uuid", "p_now" timestamp with time zone, "p_status" "text", "p_error_code" "text", "p_ticket_id" "text", "p_device_id" "uuid", "p_device_version" timestamp with time zone, "p_disable_device" boolean, "p_attempts" integer) RETURNS boolean
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
    v_updated boolean := false;
    v_retry_minutes integer;
begin
    if p_delivery_id is null or p_lease_token is null or p_now is null
       or p_status is null
       or p_status not in ('pending', 'ticket', 'accepted', 'failed', 'unknown')
       or p_attempts is null or p_attempts < 0
    then
        raise exception using errcode = '22023', message = 'notification_worker_invalid_result';
    end if;

    v_retry_minutes := case when p_status = 'ticket'
        then 15
        else least(60, (2 ^ least(p_attempts + 1, 6))::integer)
    end;

    update notifications.deliveries
       set status = p_status,
           error_code = p_error_code,
           ticket_id = coalesce(p_ticket_id, ticket_id),
           next_at = p_now + pg_catalog.make_interval(mins => v_retry_minutes),
           lease_until = null,
           lease_token = null
     where id = p_delivery_id
       and lease_token = p_lease_token
       and lease_until > p_now
    returning true into v_updated;

    if coalesce(v_updated, false) and p_disable_device then
        update notifications.devices
           set active = false
         where id = p_device_id
           and updated_at = p_device_version;
    end if;
    return coalesce(v_updated, false);
end;
$$;


ALTER FUNCTION "public"."notification_worker_finish"("p_delivery_id" "uuid", "p_lease_token" "uuid", "p_now" timestamp with time zone, "p_status" "text", "p_error_code" "text", "p_ticket_id" "text", "p_device_id" "uuid", "p_device_version" timestamp with time zone, "p_disable_device" boolean, "p_attempts" integer) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."notification_worker_finish_tracking"("p_run_id" "uuid", "p_finished_at" timestamp with time zone, "p_status" "text", "p_metrics" "jsonb", "p_error" "text") RETURNS boolean
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
    v_updated boolean := false;
begin
    if p_run_id is null or p_finished_at is null or p_status is null
       or p_status not in ('success', 'partial', 'failed')
       or p_metrics is null
       or pg_catalog.jsonb_typeof(p_metrics) <> 'object'
       or p_error not in ('push_worker_cycle_failed')
          and p_error is not null
    then
        raise exception using errcode = '22023', message = 'notification_worker_invalid_result';
    end if;

    update jobs.refresh_runs
       set finished_at = p_finished_at,
           status = p_status,
           sync_action = case
               when p_status = 'failed' then 'failed_no_write'
               when p_status = 'partial' then 'partial_update'
               else 'updated'
           end,
           metrics = metrics || p_metrics,
           error = p_error
     where id = p_run_id
       and status = 'running'
    returning true into v_updated;
    return coalesce(v_updated, false);
end;
$$;


ALTER FUNCTION "public"."notification_worker_finish_tracking"("p_run_id" "uuid", "p_finished_at" timestamp with time zone, "p_status" "text", "p_metrics" "jsonb", "p_error" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."notification_worker_persist"("p_user_id" "uuid", "p_now" timestamp with time zone, "p_project_id" "uuid", "p_environment" "text", "p_items" "jsonb") RETURNS integer
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
    v_item jsonb;
    v_id uuid;
    v_kind text;
    v_event_date date;
    v_event_key text;
    v_keys text[] := array[]::text[];
    v_count integer := 0;
begin
    if p_user_id is null or p_now is null or p_project_id is null or p_environment is null
       or p_environment not in ('development', 'production')
       or p_items is null or pg_catalog.jsonb_typeof(p_items) <> 'array'
    then
        raise exception using errcode = '22023', message = 'notification_worker_invalid_request';
    end if;

    for v_item in select value from pg_catalog.jsonb_array_elements(p_items)
    loop
        v_kind := v_item ->> 'kind';
        v_event_date := (v_item -> 'data' ->> 'event_date')::date;
        v_event_key := v_item ->> 'event_key';
        if v_kind is null or v_event_date is null or v_event_key is null
           or v_item ->> 'title' is null or v_item ->> 'body' is null
           or pg_catalog.jsonb_typeof(v_item -> 'data') <> 'object'
        then
            raise exception using errcode = '22023', message = 'notification_worker_invalid_notice';
        end if;

        v_keys := pg_catalog.array_append(
            v_keys,
            v_kind || ':' || v_event_date::text || ':' || v_event_key
        );

        insert into notifications.outbox as existing_outbox(
            user_id, kind, event_date, event_key, title, body, data,
            scheduled_at, expires_at
        )
        values (
            p_user_id, v_kind, v_event_date, v_event_key,
            v_item ->> 'title', v_item ->> 'body', v_item -> 'data',
            (v_item ->> 'scheduled_at')::timestamptz,
            (v_item ->> 'expires_at')::timestamptz
        )
        on conflict (user_id, kind, event_date, event_key)
        do update set
            title = excluded.title,
            body = excluded.body,
            data = excluded.data,
            scheduled_at = excluded.scheduled_at,
            expires_at = excluded.expires_at
        where not exists (
            select 1
              from notifications.deliveries d
             where d.notification_id = existing_outbox.id
               and d.attempted_at is not null
        )
        returning id into v_id;
        if found then v_count := v_count + 1; end if;
    end loop;

    update notifications.deliveries d
       set status = 'cancelled',
           error_code = 'SOURCE_NO_LONGER_ELIGIBLE'
      from notifications.outbox o
     where d.notification_id = o.id
       and o.user_id = p_user_id
       and d.status = 'pending'
       and o.kind <> 'analysis_ready'
       and not (
           (o.kind || ':' || o.event_date::text || ':' || o.event_key)
           = any(v_keys)
       );

    insert into notifications.deliveries as existing_delivery(
        notification_id, device_id, next_at
    )
    select o.id, d.id, greatest(o.scheduled_at, p_now)
      from notifications.outbox o
      join notifications.devices d on d.user_id = o.user_id
     where o.user_id = p_user_id
       and o.expires_at > p_now
       and d.active
       and d.project_id = p_project_id
       and d.environment = p_environment
       and d.updated_at <= o.created_at
       and (o.kind || ':' || o.event_date::text || ':' || o.event_key)
           = any(v_keys)
    on conflict (notification_id, device_id)
    do update set
        status = 'pending',
        error_code = null,
        next_at = excluded.next_at
    where existing_delivery.status = 'cancelled'
      and existing_delivery.attempted_at is null
      and existing_delivery.error_code in (
          'SOURCE_NO_LONGER_ELIGIBLE', 'EXPIRED_OR_DISABLED'
      );

    return v_count;
end;
$$;


ALTER FUNCTION "public"."notification_worker_persist"("p_user_id" "uuid", "p_now" timestamp with time zone, "p_project_id" "uuid", "p_environment" "text", "p_items" "jsonb") OWNER TO "postgres";


COMMENT ON FUNCTION "public"."notification_worker_persist"("p_user_id" "uuid", "p_now" timestamp with time zone, "p_project_id" "uuid", "p_environment" "text", "p_items" "jsonb") IS 'Service-role-only idempotent notification outbox writer and delivery binder.';



CREATE OR REPLACE FUNCTION "public"."notification_worker_prepare"("p_now" timestamp with time zone, "p_project_id" "uuid", "p_environment" "text") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
    v_pref record;
    v_day date;
    v_snapshot_day date;
    v_portfolios jsonb;
    v_earnings jsonb;
    v_macro jsonb;
    v_snapshot jsonb;
    v_users jsonb := '[]'::jsonb;
    v_user_count integer := 0;
    v_earnings_fresh boolean;
begin
    if p_now is null or p_project_id is null or p_environment is null
        or p_environment not in ('development', 'production')
    then
        raise exception using errcode = '22023', message = 'notification_worker_invalid_request';
    end if;

    update notifications.deliveries
       set status = 'unknown', error_code = 'SEND_OUTCOME_UNKNOWN'
     where status = 'sending' and lease_until <= p_now;

    update notifications.deliveries d
       set status = 'cancelled', error_code = 'EXPIRED'
      from notifications.outbox o
     where d.notification_id = o.id
       and d.status = 'pending'
       and o.expires_at <= p_now;

    for v_pref in
        select p.*
          from notifications.preferences p
         order by p.user_id
    loop
        v_day := (p_now at time zone v_pref.timezone)::date;
        v_snapshot_day := (p_now at time zone 'Europe/Istanbul')::date - 1;

        select coalesce(
            pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object('id', p.id::text)
                order by p.is_default desc, p.created_at, p.id
            ),
            '[]'::jsonb
        )
          into v_portfolios
          from public.portfolios p
         where p.user_id = v_pref.user_id
           and p.archived_at is null;

        select coalesce(
            pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'id', e.id::text,
                    'instrument_id', e.instrument_id::text,
                    'symbol', e.symbol,
                    'earnings_date', e.earnings_date::text,
                    'watched', e.watched,
                    'held', e.held
                )
                order by e.symbol, e.instrument_id
            ),
            '[]'::jsonb
        )
          into v_earnings
          from (
                select distinct on (e.instrument_id, e.earnings_date)
                       e.id, e.instrument_id, i.symbol, e.earnings_date,
                       exists (
                           select 1
                             from public.user_watchlist_items w
                            where w.user_id = v_pref.user_id
                              and w.instrument_id = e.instrument_id
                       ) as watched,
                       exists (
                           select 1
                             from public.portfolios pf
                             cross join lateral private.get_portfolio_position_summary(
                                 pf.id, e.instrument_id
                             ) position
                            where pf.user_id = v_pref.user_id
                              and pf.archived_at is null
                              and position.current_quantity > 0
                       ) as held
                  from public.earnings_events e
                  join public.instruments i on i.id = e.instrument_id
                 where e.earnings_date between v_day and v_day + 1
                   and e.is_active
                   and not e.is_stale
                   and i.is_active
                   and i.asset_type = 'stock'
                   and i.market in ('BIST100', 'NASDAQ100')
                   and e.last_seen_at >= p_now - interval '36 hours'
                 order by e.instrument_id, e.earnings_date,
                          e.last_seen_at desc, e.id desc
          ) e;

        select notifications.earnings_source_fresh(v_day, p_now)
          into v_earnings_fresh;

        select coalesce(
            pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'id', e.id::text,
                    'name', e.name,
                    'scheduled_at', e.scheduled_at
                )
                order by e.scheduled_at, e.id
            ),
            '[]'::jsonb
        )
          into v_macro
          from public.economic_events e
          join notifications.event_importance m on m.event_code = e.event_code
         where e.is_active
           and not e.is_stale
           and e.last_seen_at >= p_now - interval '36 hours'
           and e.scheduled_at > p_now
           and e.scheduled_at <= p_now + interval '3 hours'
           and e.country = any(v_pref.countries)
           and m.importance >= v_pref.min_importance;

        select pg_catalog.jsonb_build_object(
                   'id', s.id::text,
                   'portfolio_id', s.portfolio_id::text,
                   'snapshot_date', s.snapshot_date::text,
                   'previous_date', prior.snapshot_date::text,
                   'valuation_status', s.valuation_status,
                   'previous_status', prior.valuation_status,
                   'calculation_version', s.calculation_version,
                   'previous_version', prior.calculation_version,
                   'absolute_pnl_base', s.absolute_pnl_base::text,
                   'previous_absolute_pnl', prior.absolute_pnl_base::text,
                   'base_currency', s.base_currency
               )
          into v_snapshot
          from public.portfolio_snapshots s
          join public.portfolio_snapshots prior
            on prior.portfolio_id = s.portfolio_id
           and prior.snapshot_date = s.snapshot_date - 1
           and prior.base_currency = s.base_currency
         where s.portfolio_id = (
                   select p.id
                     from public.portfolios p
                    where p.user_id = v_pref.user_id
                      and p.archived_at is null
                    order by p.is_default desc, p.created_at, p.id
                    limit 1
                    offset 0
               )
           and (select count(*)
                  from public.portfolios p
                 where p.user_id = v_pref.user_id
                   and p.archived_at is null) = 1
           and s.snapshot_date = v_snapshot_day
           and exists (
               select 1
                 from jobs.refresh_runs r
                where r.job_name = 'portfolio_snapshots_job'
                  and r.operation_type = 'portfolio_snapshot'
                  and r.execution_platform = 'aws_lambda'
                  and r.status in ('success', 'partial')
                  and r.finished_at is not null
                  and r.finished_at <= p_now
                  and r.finished_at >= ((v_snapshot_day + 1)::timestamp at time zone 'Europe/Istanbul')
                  and r.metrics ->> 'snapshot_date' = v_snapshot_day::text
                  and r.metrics ->> 'dry_run' = 'false'
           );

        v_users := v_users || pg_catalog.jsonb_build_array(
            pg_catalog.jsonb_build_object(
                'user_id', v_pref.user_id::text,
                'preferences', pg_catalog.jsonb_build_object(
                    'timezone', v_pref.timezone,
                    'earnings_morning', v_pref.earnings_morning,
                    'macro_morning', v_pref.macro_morning,
                    'earnings_midday', v_pref.earnings_midday,
                    'daily_portfolio', v_pref.daily_portfolio,
                    'watchlist_earnings', v_pref.watchlist_earnings,
                    'economic_reminders', v_pref.economic_reminders,
                    'earnings_today', v_pref.earnings_today,
                    'earnings_tomorrow', v_pref.earnings_tomorrow,
                    'countries', v_pref.countries,
                    'min_importance', v_pref.min_importance
                ),
                'portfolios', v_portfolios,
                'earnings', v_earnings,
                'macro', v_macro,
                'snapshot', v_snapshot,
                'earnings_fresh', coalesce(v_earnings_fresh, false)
            )
        );
        v_user_count := v_user_count + 1;
    end loop;

    return pg_catalog.jsonb_build_object(
        'users', v_users,
        'user_count', v_user_count
    );
end;
$$;


ALTER FUNCTION "public"."notification_worker_prepare"("p_now" timestamp with time zone, "p_project_id" "uuid", "p_environment" "text") OWNER TO "postgres";


COMMENT ON FUNCTION "public"."notification_worker_prepare"("p_now" timestamp with time zone, "p_project_id" "uuid", "p_environment" "text") IS 'Service-role-only notification source loader and stale lease cleanup.';



CREATE OR REPLACE FUNCTION "public"."notification_worker_start_tracking"("p_started_at" timestamp with time zone, "p_prepared_count" integer) RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
DECLARE v_run_id uuid;
BEGIN
 IF p_started_at IS NULL OR p_prepared_count IS NULL OR p_prepared_count < 0 THEN
  RAISE EXCEPTION USING errcode = '22023', message = 'notification_worker_invalid_request';
 END IF;
 INSERT INTO jobs.refresh_runs(job_name,trigger_type,execution_platform,started_at,status,sync_action,fresh_event_count,final_event_count,warnings,metrics,operation_type,provider_id,scope,notification_status)
 VALUES('push_notifications_batch','scheduled','supabase_edge',p_started_at,'running',NULL,0,0,'[]'::jsonb,pg_catalog.jsonb_build_object('runtime','supabase_edge_cron','prepared_count',p_prepared_count,'cron_interval_minutes',5),'notification_dispatch',NULL,'PUSH','not_required')
 RETURNING id INTO v_run_id;
 RETURN v_run_id;
END;
$$;


ALTER FUNCTION "public"."notification_worker_start_tracking"("p_started_at" timestamp with time zone, "p_prepared_count" integer) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."prune_mobile_diagnostics"() RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  delete from public.mobile_diagnostic_logs where received_at < now() - interval '30 days';
  delete from public.mobile_diagnostic_logs where id in (select id from public.mobile_diagnostic_logs order by received_at desc, id desc offset 10000);
end $$;


ALTER FUNCTION "public"."prune_mobile_diagnostics"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."record_portfolio_transaction"("p_portfolio_id" "uuid", "p_instrument_id" "uuid", "p_transaction_type" "text", "p_quantity" numeric, "p_unit_price" numeric, "p_transaction_currency" "text", "p_transaction_at" timestamp with time zone, "p_client_request_id" "uuid", "p_notes" "text" DEFAULT NULL::"text") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'public', 'private'
    AS $$
declare
  v_user_id uuid := auth.uid();
  v_transaction_type text := upper(btrim(coalesce(p_transaction_type, '')));
  v_currency text := upper(btrim(coalesce(p_transaction_currency, '')));
  v_notes text := nullif(btrim(p_notes), '');
  v_payload jsonb;
  v_claim record;
  v_instrument record;
  v_transaction_id uuid;
  v_current_quantity numeric;
  v_remaining_cost_basis numeric;
  v_realized_pnl numeric;
begin
  if v_user_id is null then
    raise exception using errcode = 'P0001', message = 'portfolio_authentication_required';
  end if;
  if p_client_request_id is null then
    raise exception using errcode = 'P0001', message = 'portfolio_client_request_id_required';
  end if;
  if v_transaction_type not in ('BUY', 'SELL') then
    raise exception using errcode = 'P0001', message = 'portfolio_invalid_transaction_type';
  end if;
  if p_quantity is null or p_quantity <= 0
     or p_quantity in ('NaN'::numeric, 'Infinity'::numeric, '-Infinity'::numeric) then
    raise exception using errcode = 'P0001', message = 'portfolio_invalid_quantity';
  end if;
  if p_unit_price is null or p_unit_price <= 0
     or p_unit_price in ('NaN'::numeric, 'Infinity'::numeric, '-Infinity'::numeric) then
    raise exception using errcode = 'P0001', message = 'portfolio_invalid_unit_price';
  end if;
  if v_currency not in ('TRY', 'USD') then
    raise exception using errcode = 'P0001', message = 'portfolio_invalid_currency';
  end if;
  if p_transaction_at is null then
    raise exception using errcode = 'P0001', message = 'portfolio_transaction_at_required';
  end if;
  if p_transaction_at > now() + interval '5 minutes' then
    raise exception using errcode = 'P0001', message = 'portfolio_future_transaction_not_allowed';
  end if;

  perform 1 from public.portfolios as p
  where p.id = p_portfolio_id and p.user_id = v_user_id and p.archived_at is null
  for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'portfolio_not_found_or_forbidden';
  end if;

  v_payload := jsonb_build_object(
    'instrument_id', p_instrument_id,
    'transaction_type', v_transaction_type,
    'quantity', p_quantity,
    'unit_price', p_unit_price,
    'currency', v_currency,
    'transaction_at', p_transaction_at,
    'notes', v_notes
  );
  select * into v_claim from private.claim_portfolio_request(
    p_portfolio_id, p_client_request_id, 'record_transaction', v_payload
  );

  if v_claim.was_replayed then
    if v_claim.resource_id is null then
      raise exception using errcode = 'P0001', message = 'portfolio_idempotency_incomplete';
    end if;
    select s.current_quantity, s.remaining_cost_basis, s.realized_pnl
    into v_current_quantity, v_remaining_cost_basis, v_realized_pnl
    from private.get_portfolio_position_summary(p_portfolio_id, p_instrument_id) as s;
    return jsonb_build_object(
      'transaction_id', v_claim.resource_id, 'was_replayed', true,
      'current_quantity', v_current_quantity::text,
      'remaining_cost_basis', v_remaining_cost_basis::text,
      'realized_pnl', v_realized_pnl::text
    );
  end if;

  if p_transaction_at < now() - interval '5 minutes'
     or (p_transaction_at at time zone 'Europe/Istanbul')::date
        <> (now() at time zone 'Europe/Istanbul')::date then
    raise exception using errcode = 'P0001', message = 'portfolio_backdated_transaction_not_allowed';
  end if;

  select i.id, i.currency, i.is_active into v_instrument
  from public.instruments as i where i.id = p_instrument_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'portfolio_instrument_not_found';
  end if;
  if v_transaction_type = 'BUY' and v_instrument.is_active = false then
    raise exception using errcode = 'P0001', message = 'portfolio_instrument_inactive';
  end if;
  if v_instrument.currency <> v_currency then
    raise exception using errcode = 'P0001', message = 'portfolio_instrument_currency_mismatch';
  end if;

  insert into public.portfolio_transactions (
    portfolio_id, instrument_id, transaction_type, quantity, unit_price,
    transaction_currency, transaction_at, notes, client_request_id
  ) values (
    p_portfolio_id, p_instrument_id, v_transaction_type, p_quantity,
    p_unit_price, v_currency, p_transaction_at, v_notes, p_client_request_id
  ) returning id into v_transaction_id;

  perform private.complete_portfolio_request(
    p_portfolio_id, p_client_request_id, v_transaction_id
  );

  insert into public.portfolio_instruments (portfolio_id, instrument_id, is_visible)
  values (p_portfolio_id, p_instrument_id, true)
  on conflict (portfolio_id, instrument_id) do update set is_visible = true;

  select f.current_quantity, f.remaining_cost_basis, f.realized_pnl
  into v_current_quantity, v_remaining_cost_basis, v_realized_pnl
  from private.get_portfolio_position_summary(p_portfolio_id, p_instrument_id) as f;

  return jsonb_build_object(
    'transaction_id', v_transaction_id, 'was_replayed', false,
    'current_quantity', v_current_quantity::text,
    'remaining_cost_basis', v_remaining_cost_basis::text,
    'realized_pnl', v_realized_pnl::text
  );
end;
$$;


ALTER FUNCTION "public"."record_portfolio_transaction"("p_portfolio_id" "uuid", "p_instrument_id" "uuid", "p_transaction_type" "text", "p_quantity" numeric, "p_unit_price" numeric, "p_transaction_currency" "text", "p_transaction_at" timestamp with time zone, "p_client_request_id" "uuid", "p_notes" "text") OWNER TO "postgres";


COMMENT ON FUNCTION "public"."record_portfolio_transaction"("p_portfolio_id" "uuid", "p_instrument_id" "uuid", "p_transaction_type" "text", "p_quantity" numeric, "p_unit_price" numeric, "p_transaction_currency" "text", "p_transaction_at" timestamp with time zone, "p_client_request_id" "uuid", "p_notes" "text") IS 'Atomically records an owned portfolio BUY/SELL and rebuilds FIFO matches.';



CREATE OR REPLACE FUNCTION "public"."refresh_portfolio_chart"("p_portfolio_id" "uuid") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'public', 'private'
    AS $$
begin
 if auth.uid() is null then raise exception 'portfolio_authentication_required'; end if;
 perform 1 from public.portfolios where id=p_portfolio_id and user_id=auth.uid() and archived_at is null for update;
 if not found then raise exception 'portfolio_not_found_or_forbidden'; end if;
 return private.build_portfolio_snapshot(p_portfolio_id,(now() at time zone 'Europe/Istanbul')::date);
end $$;


ALTER FUNCTION "public"."refresh_portfolio_chart"("p_portfolio_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."register_push_device"("p_installation_id" "uuid", "p_project_id" "uuid", "p_environment" "text", "p_token" "text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $_$
declare
    v_user uuid := auth.uid();
    v_id uuid;
begin
    if v_user is null then raise exception 'notification_auth_required'; end if;
    if p_installation_id is null or p_project_id is null or p_environment is null
       or p_environment not in ('development', 'production')
       or p_token is null or length(p_token) not between 20 and 256
       or p_token !~ '^(ExponentPushToken|ExpoPushToken)\[[A-Za-z0-9_-]+\]$'
    then raise exception 'notification_invalid_device'; end if;

    -- Serialize registrations for this token and for this user's installation.
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_project_id::text || ':' || p_environment, 0));
    if exists (select 1 from notifications.devices
               where project_id = p_project_id and environment = p_environment
                 and token = p_token and user_id <> v_user) then
        raise exception 'notification_device_conflict';
    end if;

    update notifications.devices
       set installation_id = p_installation_id, active = true, updated_at = now()
     where user_id = v_user and project_id = p_project_id
       and environment = p_environment and token = p_token
    returning id into v_id;

    if v_id is null then
        insert into notifications.devices(user_id, installation_id, project_id, environment, token)
        values(v_user, p_installation_id, p_project_id, p_environment, p_token)
        on conflict(user_id, installation_id, project_id, environment)
        do update set token = excluded.token, active = true, updated_at = now()
        returning id into v_id;
    end if;
    insert into notifications.preferences(user_id) values(v_user) on conflict do nothing;
    return v_id;
exception when unique_violation then
    raise exception 'notification_device_conflict';
end $_$;


ALTER FUNCTION "public"."register_push_device"("p_installation_id" "uuid", "p_project_id" "uuid", "p_environment" "text", "p_token" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."reset_my_investments"("p_client_request_id" "uuid", "p_confirmation" "text") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'public', 'private'
    AS $$
declare
    v_user_id uuid := auth.uid();
    v_confirmation constant text := 'RESET_ALL_INVESTMENTS';
    v_existing private.investment_reset_requests%rowtype;
    v_result jsonb;
    v_reset_at timestamp with time zone := now();
    v_portfolio_count bigint := 0;
    v_transaction_count bigint := 0;
    v_instrument_count bigint := 0;
    v_snapshot_count bigint := 0;
    v_snapshot_position_count bigint := 0;
    v_request_key_count bigint := 0;
begin
    if v_user_id is null then
        raise exception using
            errcode = 'P0001',
            message = 'portfolio_authentication_required';
    end if;

    if p_client_request_id is null then
        raise exception using
            errcode = 'P0001',
            message = 'portfolio_client_request_id_required';
    end if;

    if btrim(coalesce(p_confirmation, '')) <> v_confirmation then
        raise exception using
            errcode = 'P0001',
            message = 'portfolio_reset_confirmation_required';
    end if;

    perform pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(v_user_id::text, 0)
    );

    select r.*
    into v_existing
    from private.investment_reset_requests as r
    where r.user_id = v_user_id
      and r.client_request_id = p_client_request_id
    for update;

    if found then
        if v_existing.confirmation is distinct from v_confirmation then
            raise exception using
                errcode = 'P0001',
                message = 'portfolio_idempotency_conflict';
        end if;

        if v_existing.result is null or v_existing.completed_at is null then
            raise exception using
                errcode = 'P0001',
                message = 'portfolio_idempotency_incomplete';
        end if;

        return v_existing.result || jsonb_build_object('was_replayed', true);
    end if;

    insert into private.investment_reset_requests (
        user_id, client_request_id, confirmation, result, created_at, completed_at
    ) values (
        v_user_id, p_client_request_id, v_confirmation, null, v_reset_at, null
    );

    perform 1 from public.portfolios as p
    where p.user_id = v_user_id and p.archived_at is null
    for update;

    select count(*) into v_portfolio_count
    from public.portfolios as p
    where p.user_id = v_user_id and p.archived_at is null;

    -- Delete transactions
    with deleted as (
        delete from public.portfolio_transactions as t
        where t.portfolio_id in (
            select p.id from public.portfolios as p where p.user_id = v_user_id
        )
        returning 1
    )
    select count(*) into v_transaction_count from deleted;

    -- Delete snapshot positions
    with deleted as (
        delete from public.portfolio_snapshot_positions as sp
        where sp.snapshot_id in (
            select s.id from public.portfolio_snapshots as s
            join public.portfolios as p on p.id = s.portfolio_id
            where p.user_id = v_user_id
        )
        returning 1
    )
    select count(*) into v_snapshot_position_count from deleted;

    -- Delete snapshots
    with deleted as (
        delete from public.portfolio_snapshots as s
        where s.portfolio_id in (
            select p.id from public.portfolios as p where p.user_id = v_user_id
        )
        returning 1
    )
    select count(*) into v_snapshot_count from deleted;

    -- Delete portfolio instruments
    with deleted as (
        delete from public.portfolio_instruments as pi
        where pi.portfolio_id in (
            select p.id from public.portfolios as p where p.user_id = v_user_id
        )
        returning 1
    )
    select count(*) into v_instrument_count from deleted;

    -- Delete portfolio request keys
    with deleted as (
        delete from private.portfolio_request_keys as k
        where k.portfolio_id in (
            select p.id from public.portfolios as p where p.user_id = v_user_id
        )
        returning 1
    )
    select count(*) into v_request_key_count from deleted;

    delete from public.portfolio_cash_accounts a using public.portfolios p
    where p.id=a.portfolio_id and p.user_id=v_user_id;

    v_result := jsonb_build_object(
        'reset_at', v_reset_at,
        'portfolio_count', v_portfolio_count,
        'deleted_transaction_count', v_transaction_count,
        'deleted_instrument_count', v_instrument_count,
        'deleted_snapshot_count', v_snapshot_count,
        'deleted_snapshot_position_count', v_snapshot_position_count,
        'deleted_request_key_count', v_request_key_count,
        'was_replayed', false
    );

    update private.investment_reset_requests
    set result = v_result,
        completed_at = now()
    where user_id = v_user_id
      and client_request_id = p_client_request_id;

    return v_result;
end;
$$;


ALTER FUNCTION "public"."reset_my_investments"("p_client_request_id" "uuid", "p_confirmation" "text") OWNER TO "postgres";


COMMENT ON FUNCTION "public"."reset_my_investments"("p_client_request_id" "uuid", "p_confirmation" "text") IS 'Atomically clears the authenticated user investment ledgers, derived FIFO state, instrument links and snapshots while preserving portfolios and the auth user.';



CREATE OR REPLACE FUNCTION "public"."reverse_portfolio_transaction"("p_transaction_id" "uuid", "p_client_request_id" "uuid", "p_reason" "text") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'public', 'private'
    AS $$
declare
    v_user_id uuid := auth.uid();
    v_reason text := nullif(btrim(p_reason), '');
    v_tx public.portfolio_transactions%rowtype;
    v_payload jsonb;
    v_claim record;
    v_current_quantity numeric;
    v_remaining_cost_basis numeric;
    v_realized_pnl numeric;
begin
    if v_user_id is null then
        raise exception using errcode = 'P0001', message = 'portfolio_authentication_required';
    end if;
    if p_client_request_id is null then
        raise exception using errcode = 'P0001', message = 'portfolio_client_request_id_required';
    end if;
    if v_reason is null or length(v_reason) > 1000 then
        raise exception using errcode = 'P0001', message = 'portfolio_invalid_reversal_reason';
    end if;

    select t.* into v_tx
    from public.portfolio_transactions as t
    join public.portfolios as p on p.id = t.portfolio_id
    where t.id = p_transaction_id and p.user_id = v_user_id and p.archived_at is null
    for update of p, t;
    if not found then
        raise exception using errcode = 'P0001', message = 'portfolio_transaction_not_found_or_forbidden';
    end if;

    v_payload := jsonb_build_object('transaction_id', p_transaction_id, 'reason', v_reason);
    select * into v_claim from private.claim_portfolio_request(
        v_tx.portfolio_id, p_client_request_id, 'reverse_transaction', v_payload
    );

    if v_claim.was_replayed then
        select s.current_quantity, s.remaining_cost_basis, s.realized_pnl
        into v_current_quantity, v_remaining_cost_basis, v_realized_pnl
        from private.get_portfolio_position_summary(v_tx.portfolio_id, v_tx.instrument_id) as s;
        return jsonb_build_object(
            'transaction_id', p_transaction_id, 'was_replayed', true,
            'current_quantity', v_current_quantity::text,
            'remaining_cost_basis', v_remaining_cost_basis::text,
            'realized_pnl', v_realized_pnl::text
        );
    end if;

    if v_tx.is_reversed then
        raise exception using errcode = 'P0001', message = 'portfolio_transaction_already_reversed';
    end if;

    update public.portfolio_transactions
    set is_reversed = true,
        reversed_at = now(),
        reversal_reason = v_reason,
        reversal_client_request_id = p_client_request_id
    where id = p_transaction_id;

    perform private.complete_portfolio_request(
        v_tx.portfolio_id, p_client_request_id, p_transaction_id
    );

    select f.current_quantity, f.remaining_cost_basis, f.realized_pnl
    into v_current_quantity, v_remaining_cost_basis, v_realized_pnl
    from private.get_portfolio_position_summary(v_tx.portfolio_id, v_tx.instrument_id) as f;

    return jsonb_build_object(
        'transaction_id', p_transaction_id, 'was_replayed', false,
        'current_quantity', v_current_quantity::text,
        'remaining_cost_basis', v_remaining_cost_basis::text,
        'realized_pnl', v_realized_pnl::text
    );
end;
$$;


ALTER FUNCTION "public"."reverse_portfolio_transaction"("p_transaction_id" "uuid", "p_client_request_id" "uuid", "p_reason" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."set_my_watchlist_item"("p_instrument_id" "uuid", "p_is_watched" boolean) RETURNS TABLE("instrument_id" "uuid", "is_watched" boolean, "was_changed" boolean, "watchlist_id" "uuid")
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
    v_user_id uuid := auth.uid();
    v_watchlist_id uuid;
    v_is_active boolean;
    v_was_changed boolean := false;
begin
    if v_user_id is null then
        raise exception using
            errcode = 'P0001',
            message = 'watchlist_authentication_required';
    end if;

    if p_instrument_id is null then
        raise exception using
            errcode = 'P0001',
            message = 'watchlist_instrument_id_required';
    end if;

    if p_is_watched is null then
        raise exception using
            errcode = 'P0001',
            message = 'watchlist_state_required';
    end if;

    if p_is_watched then
        -- An existing row remains an idempotent success even if the instrument
        -- was deactivated after the user originally added it.
        select w.id
        into v_watchlist_id
        from public.user_watchlist_items as w
        where w.user_id = v_user_id
          and w.instrument_id = p_instrument_id;

        if found then
            return query
            select p_instrument_id, true, false, v_watchlist_id;
            return;
        end if;

        -- A share lock makes the active check and insertion one consistent
        -- decision if a catalog writer tries to deactivate the instrument.
        select i.is_active
        into v_is_active
        from public.instruments as i
        where i.id = p_instrument_id
        for share;

        if not found then
            raise exception using
                errcode = 'P0001',
                message = 'watchlist_instrument_not_found';
        end if;

        if not v_is_active then
            raise exception using
                errcode = 'P0001',
                message = 'watchlist_instrument_inactive';
        end if;

        insert into public.user_watchlist_items (
            user_id,
            instrument_id
        ) values (
            v_user_id,
            p_instrument_id
        )
        on conflict on constraint user_watchlist_items_user_instrument_key
        do nothing
        returning id into v_watchlist_id;

        v_was_changed := found;

        if v_watchlist_id is null then
            -- A concurrent idempotent insertion may have won the unique-key
            -- race. Read that committed row and return the same stable result.
            select w.id
            into v_watchlist_id
            from public.user_watchlist_items as w
            where w.user_id = v_user_id
              and w.instrument_id = p_instrument_id;
        end if;

        return query
        select p_instrument_id, true, v_was_changed, v_watchlist_id;
        return;
    end if;

    delete from public.user_watchlist_items as w
    where w.user_id = v_user_id
      and w.instrument_id = p_instrument_id
    returning w.id into v_watchlist_id;

    v_was_changed := found;

    return query
    select p_instrument_id, false, v_was_changed, null::uuid;
end;
$$;


ALTER FUNCTION "public"."set_my_watchlist_item"("p_instrument_id" "uuid", "p_is_watched" boolean) OWNER TO "postgres";


COMMENT ON FUNCTION "public"."set_my_watchlist_item"("p_instrument_id" "uuid", "p_is_watched" boolean) IS 'Idempotently adds or removes one instrument from the authenticated user watchlist without affecting portfolio state.';



CREATE OR REPLACE FUNCTION "public"."set_notification_preferences"("p_timezone" "text", "p_earnings_morning" boolean, "p_macro_morning" boolean, "p_earnings_midday" boolean, "p_daily_portfolio" boolean, "p_countries" "text"[], "p_min_importance" integer) RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
 if auth.uid() is null then raise exception 'notification_auth_required'; end if;
 if p_timezone is null or not exists(select 1 from pg_catalog.pg_timezone_names where name=p_timezone)
 or p_earnings_morning is null or p_macro_morning is null or p_earnings_midday is null or p_daily_portfolio is null
 or p_countries is null or pg_catalog.array_position(p_countries,null) is not null
 or not(p_countries<@array['TR','US']::text[]) or p_min_importance is null or p_min_importance not between 1 and 3
 then raise exception 'notification_invalid_preferences'; end if;
 insert into notifications.preferences(user_id,timezone,earnings_morning,macro_morning,earnings_midday,daily_portfolio,countries,min_importance,economic_reminders)
 values(auth.uid(),p_timezone,p_earnings_morning,p_macro_morning,p_earnings_midday,p_daily_portfolio,p_countries,p_min_importance,p_macro_morning)
 on conflict(user_id) do update set timezone=excluded.timezone,earnings_morning=excluded.earnings_morning,
 macro_morning=excluded.macro_morning,economic_reminders=excluded.economic_reminders,
 earnings_midday=excluded.earnings_midday,daily_portfolio=excluded.daily_portfolio,
 countries=excluded.countries,min_importance=excluded.min_importance;
end $$;


ALTER FUNCTION "public"."set_notification_preferences"("p_timezone" "text", "p_earnings_morning" boolean, "p_macro_morning" boolean, "p_earnings_midday" boolean, "p_daily_portfolio" boolean, "p_countries" "text"[], "p_min_importance" integer) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."set_notification_preferences_v2"("p_timezone" "text", "p_earnings_morning" boolean, "p_earnings_midday" boolean, "p_daily_portfolio" boolean, "p_watchlist_earnings" boolean, "p_economic_reminders" boolean, "p_earnings_today" boolean, "p_earnings_tomorrow" boolean, "p_countries" "text"[], "p_min_importance" integer) RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
 if auth.uid() is null then raise exception 'notification_auth_required'; end if;
 if p_watchlist_earnings is null or p_economic_reminders is null or p_earnings_today is null
 or p_earnings_tomorrow is null then raise exception 'notification_invalid_preferences'; end if;
 perform public.set_notification_preferences(p_timezone,p_earnings_morning,p_economic_reminders,
  p_earnings_midday,p_daily_portfolio,p_countries,p_min_importance);
 update notifications.preferences set watchlist_earnings=p_watchlist_earnings,
  earnings_today=p_earnings_today,earnings_tomorrow=p_earnings_tomorrow where user_id=auth.uid();
end $$;


ALTER FUNCTION "public"."set_notification_preferences_v2"("p_timezone" "text", "p_earnings_morning" boolean, "p_earnings_midday" boolean, "p_daily_portfolio" boolean, "p_watchlist_earnings" boolean, "p_economic_reminders" boolean, "p_earnings_today" boolean, "p_earnings_tomorrow" boolean, "p_countries" "text"[], "p_min_importance" integer) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."set_portfolio_cash"("p_portfolio_id" "uuid", "p_try_balance" numeric, "p_usd_balance" numeric) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'public', 'private'
    AS $$
begin
 if auth.uid() is null then raise exception 'portfolio_authentication_required'; end if;
 perform 1 from public.portfolios where id=p_portfolio_id and user_id=auth.uid() and archived_at is null for update;
 if not found then raise exception 'portfolio_not_found_or_forbidden'; end if;
 if p_try_balance is null or p_usd_balance is null or p_try_balance<0 or p_usd_balance<0
 or p_try_balance in ('NaN'::numeric,'Infinity'::numeric,'-Infinity'::numeric)
 or p_usd_balance in ('NaN'::numeric,'Infinity'::numeric,'-Infinity'::numeric) then raise exception 'portfolio_invalid_cash_amount'; end if;
 insert into public.portfolio_cash_accounts(portfolio_id,currency,current_balance)
 values(p_portfolio_id,'TRY',p_try_balance),(p_portfolio_id,'USD',p_usd_balance)
 on conflict(portfolio_id,currency) do update set current_balance=excluded.current_balance,updated_at=now();
 return public.get_portfolio_cash(p_portfolio_id);
end $$;


ALTER FUNCTION "public"."set_portfolio_cash"("p_portfolio_id" "uuid", "p_try_balance" numeric, "p_usd_balance" numeric) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."set_portfolio_updated_at"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO 'public'
    AS $$
BEGIN
    NEW.updated_at = now();
    RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."set_portfolio_updated_at"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."set_updated_at"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
begin
    new.updated_at = now();
    return new;
end;
$$;


ALTER FUNCTION "public"."set_updated_at"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."submit_mobile_diagnostics"("p_entries" "jsonb", "p_expected_user" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $_$
declare item jsonb; v_user uuid := auth.uid(); v_event text; v_level text; v_status integer; v_count integer;
begin
  if v_user is null or p_expected_user is distinct from v_user then raise exception 'diagnostics_auth_required'; end if;
  if p_entries is null or jsonb_typeof(p_entries) <> 'array' or jsonb_array_length(p_entries) not between 1 and 20 or pg_column_size(p_entries) > 16384 then
    raise exception 'diagnostics_invalid_batch';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(v_user::text, 9917));
  select count(*) into v_count from public.mobile_diagnostic_logs where user_id = v_user and received_at > now() - interval '1 hour';
  if v_count + jsonb_array_length(p_entries) > 200 then raise exception 'diagnostics_rate_limited'; end if;
  for item in select value from jsonb_array_elements(p_entries) loop
    v_event := item->>'event'; v_level := item->>'level';
    if jsonb_typeof(item) <> 'object' or item->>'id' is null or item->>'timestamp' is null or item->>'event' is null or item->>'level' is null or item->>'platform' is null or item->>'appVersion' is null or item->>'environment' is null or (select count(*) from jsonb_object_keys(item)) <> 9
      or v_event not in ('analysis.report.invalid','analysis.report.loading','analysis.request.failed','analysis.request.retry','analysis.start.accepted','auth.anonymous.failed','auth.anonymous.invalid','auth.bootstrap.exception','auth.bootstrap.failed','auth.session.lookup.failed','auth.session.read.failed','auth.signout.failed','auth.subscription.failed','auth.user.read.failed','calendar.earnings.failed','calendar.economic.failed','calendar.event.failed','calendar.load.failed','calendar.lookup.failed','calendar.native.unavailable','calendar.permission.failed','calendar.response.discarded','fx.instrument.missing','fx.load.failed','fx.price.invalid','fx.query.failed','instrument.search.exception','instrument.search.failed','notification.device.registration.failed','notification.response.read.failed','portfolio.activity.network.failed','portfolio.activity.next.failed','portfolio.activity.owner.failed','portfolio.activity.page.failed','portfolio.activity.rpc.failed','portfolio.default.conflict','portfolio.default.create.failed','portfolio.default.failed','portfolio.default.lookup.failed','portfolio.default.refetch.failed','portfolio.listener.failed','portfolio.load.failed','portfolio.ownership.cache.stale','portfolio.ownership.listener.failed','portfolio.ownership.load.failed','portfolio.ownership.refresh.failed','portfolio.ownership.response.discarded','portfolio.ownership.revision.exhausted','portfolio.ownership.revision.retry','portfolio.ownership.session.missing','portfolio.positions.failed','portfolio.positions.rpc.failed','portfolio.reset.failed','portfolio.reset.rpc.failed','portfolio.transaction.failed','portfolio.transaction.reverse.failed','portfolio.transaction.reverse.rpc.failed','portfolio.transaction.rpc.failed','server.management.failed','supabase.health.refresh.failed','system.health.cache.stale','system.health.failed','system.health.rpc.failed','system.health.session.failed','watchlist.listener.failed','watchlist.membership.cache.stale','watchlist.membership.failed','watchlist.membership.load.failed','watchlist.membership.response.discarded','watchlist.membership.revision.exhausted','watchlist.mutation.failed','watchlist.mutation.invalid','watchlist.mutation.rpc.failed','watchlist.page.failed','watchlist.page.invalid','watchlist.page.revision.exhausted','watchlist.page.rpc.failed','watchlist.session.missing')
      or v_level not in ('info','warn','error') or item->>'environment' <> 'preview'
      or item->>'platform' not in ('ios','android','web')
      or item->>'appVersion' !~ '^[0-9]+(\.[0-9]+){1,3}$'
      or item->>'timestamp' !~ '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$'
      or (item->>'id') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'
      or not (item ?& array['id','timestamp','level','event','status','code','platform','appVersion','environment'])
      or (item->'code' <> 'null'::jsonb and coalesce(item->>'code','') not in ('notification_auth_required','notification_invalid_device','notification_device_conflict','notification_invalid_preferences')) then
      raise exception 'diagnostics_invalid_entry';
    end if;
    if item->'status' <> 'null'::jsonb and (jsonb_typeof(item->'status') <> 'number' or (item->>'status') !~ '^[1-5][0-9]{2}$') then raise exception 'diagnostics_invalid_entry'; end if;
    v_status := (item->>'status')::integer;
    insert into public.mobile_diagnostic_logs(event_id,user_id,occurred_at,level,event,http_status,error_code,platform,app_version,environment)
    values ((item->>'id')::uuid,v_user,(item->>'timestamp')::timestamptz,v_level,v_event,v_status,item->>'code',item->>'platform',item->>'appVersion','preview')
    on conflict (event_id) do nothing;
  end loop;
end $_$;


ALTER FUNCTION "public"."submit_mobile_diagnostics"("p_entries" "jsonb", "p_expected_user" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."unregister_push_device"("p_device_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
 if auth.uid() is null then raise exception 'notification_auth_required'; end if;
 delete from notifications.devices where id=p_device_id and user_id=auth.uid();
end $$;


ALTER FUNCTION "public"."unregister_push_device"("p_device_id" "uuid") OWNER TO "postgres";

SET default_tablespace = '';

SET default_table_access_method = "heap";


CREATE TABLE IF NOT EXISTS "analysis_backend"."connections" (
    "id" "uuid" NOT NULL,
    "user_id" "uuid" NOT NULL,
    "provider" "text" NOT NULL,
    "secret_ciphertext" "text",
    "status" "text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "clock_timestamp"() NOT NULL,
    "verified_at" timestamp with time zone NOT NULL,
    "name" "text" DEFAULT ''::"text" NOT NULL,
    CONSTRAINT "analysis_connection_name" CHECK ((("length"("name") <= 80) AND ("name" !~ '[[:cntrl:]]'::"text"))),
    CONSTRAINT "connections_check" CHECK ((("status" = 'active'::"text") = ("secret_ciphertext" IS NOT NULL))),
    CONSTRAINT "connections_status_check" CHECK (("status" = ANY (ARRAY['active'::"text", 'revoked'::"text"])))
);


ALTER TABLE "analysis_backend"."connections" OWNER TO "postgres";


COMMENT ON TABLE "analysis_backend"."connections" IS 'AES-GCM ciphertext only; encryption keys stay outside this database.';



CREATE TABLE IF NOT EXISTS "analysis_backend"."job_model_bindings" (
    "user_id" "uuid" NOT NULL,
    "job_id" "uuid" NOT NULL,
    "tier" "text" NOT NULL,
    "connection_id" "uuid" NOT NULL,
    CONSTRAINT "job_model_bindings_tier_check" CHECK (("tier" = ANY (ARRAY['quick'::"text", 'deep'::"text"])))
);


ALTER TABLE "analysis_backend"."job_model_bindings" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "analysis_backend"."jobs" (
    "id" "uuid" NOT NULL,
    "user_id" "uuid" NOT NULL,
    "request_key" "uuid" NOT NULL,
    "request_hash" "text" NOT NULL,
    "request" "jsonb" NOT NULL,
    "model_settings" "jsonb" NOT NULL,
    "status" "text" NOT NULL,
    "stage" "text" DEFAULT 'accepted'::"text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "clock_timestamp"() NOT NULL,
    "started_at" timestamp with time zone,
    "finished_at" timestamp with time zone,
    "lease_token" "uuid",
    "lease_until" timestamp with time zone NOT NULL,
    "hard_deadline" timestamp with time zone NOT NULL,
    "report_path" "text",
    "report_sha256" "text",
    "error_code" "text",
    "auth_type" "text" DEFAULT 'api_key'::"text" NOT NULL,
    CONSTRAINT "analysis_jobs_auth_type" CHECK (("auth_type" = ANY (ARRAY['api_key'::"text", 'personal_chatgpt'::"text"]))),
    CONSTRAINT "jobs_check" CHECK ((("status" = ANY (ARRAY['success'::"text", 'partial'::"text", 'failed'::"text", 'timed_out'::"text"])) = ("finished_at" IS NOT NULL))),
    CONSTRAINT "jobs_check1" CHECK ((("status" <> ALL (ARRAY['success'::"text", 'partial'::"text"])) OR (("report_path" IS NOT NULL) AND ("report_sha256" IS NOT NULL)))),
    CONSTRAINT "jobs_check2" CHECK (("hard_deadline" > "created_at")),
    CONSTRAINT "jobs_check3" CHECK (("lease_until" <= "hard_deadline")),
    CONSTRAINT "jobs_stage_check" CHECK (("stage" = ANY (ARRAY['accepted'::"text", 'analysis'::"text", 'persisting'::"text", 'finished'::"text"]))),
    CONSTRAINT "jobs_status_check" CHECK (("status" = ANY (ARRAY['reserved'::"text", 'running'::"text", 'success'::"text", 'partial'::"text", 'failed'::"text", 'timed_out'::"text"])))
);


ALTER TABLE "analysis_backend"."jobs" OWNER TO "postgres";


COMMENT ON TABLE "analysis_backend"."jobs" IS 'Admission serialized by advisory transaction lock 710191. Leases fence late workers; external supervisor must terminate expired processes.';



COMMENT ON COLUMN "analysis_backend"."jobs"."auth_type" IS 'Credential selector only. personal_chatgpt requires trusted runtime owner allowlist; no OAuth tokens are stored here.';



CREATE TABLE IF NOT EXISTS "analysis_backend"."memory" (
    "analysis_id" "uuid" NOT NULL,
    "user_id" "uuid" NOT NULL,
    "ticker" "text" NOT NULL,
    "analysis_date" "date" NOT NULL,
    "created_at" timestamp with time zone NOT NULL,
    "decision" "jsonb" NOT NULL,
    "outcome" "jsonb",
    "resolved_at" timestamp with time zone,
    "evaluation_token" "uuid",
    "evaluation_until" timestamp with time zone,
    "next_evaluation_at" timestamp with time zone DEFAULT "clock_timestamp"() NOT NULL,
    "evaluation_attempts" integer DEFAULT 0 NOT NULL,
    "last_evaluation_code" "text",
    CONSTRAINT "memory_check" CHECK ((("outcome" IS NULL) = ("resolved_at" IS NULL))),
    CONSTRAINT "memory_evaluation_attempts_check" CHECK (("evaluation_attempts" >= 0))
);


ALTER TABLE "analysis_backend"."memory" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "analysis_backend"."provider_model_catalog" (
    "provider" "text" NOT NULL,
    "models" "jsonb" NOT NULL,
    "refreshed_at" timestamp with time zone DEFAULT "clock_timestamp"() NOT NULL,
    CONSTRAINT "provider_model_catalog_models_check" CHECK (("jsonb_typeof"("models") = 'array'::"text"))
);


ALTER TABLE "analysis_backend"."provider_model_catalog" OWNER TO "postgres";


COMMENT ON TABLE "analysis_backend"."provider_model_catalog" IS 'Non-secret model IDs and display names discovered by the trusted personal worker. OAuth credentials never enter PostgreSQL.';



CREATE TABLE IF NOT EXISTS "analysis_backend"."rate_limits" (
    "user_id" "uuid" NOT NULL,
    "action" "text" NOT NULL,
    "window_start" timestamp with time zone NOT NULL,
    "hits" integer NOT NULL,
    CONSTRAINT "rate_limits_hits_check" CHECK (("hits" > 0))
);


ALTER TABLE "analysis_backend"."rate_limits" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "analysis_backend"."schema_revision" (
    "singleton" boolean DEFAULT true NOT NULL,
    "revision" integer NOT NULL,
    CONSTRAINT "schema_revision_revision_check" CHECK (("revision" = 2)),
    CONSTRAINT "schema_revision_singleton_check" CHECK ("singleton")
);


ALTER TABLE "analysis_backend"."schema_revision" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "jobs"."data_providers" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "code" "text" NOT NULL,
    "name" "text" NOT NULL,
    "provider_type" "text" NOT NULL,
    "official_source" boolean DEFAULT false NOT NULL,
    "base_url" "text",
    "is_active" boolean DEFAULT true NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "data_providers_provider_type_check" CHECK (("provider_type" = ANY (ARRAY['earnings'::"text", 'economic'::"text", 'market'::"text"])))
);


ALTER TABLE "jobs"."data_providers" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "jobs"."job_execution_keys" (
    "job_name" "text" NOT NULL,
    "execution_key" "text" NOT NULL,
    "status" "text" NOT NULL,
    "attempt_count" integer DEFAULT 1 NOT NULL,
    "started_at" timestamp with time zone DEFAULT "clock_timestamp"() NOT NULL,
    "finished_at" timestamp with time zone,
    CONSTRAINT "job_execution_keys_attempt_count_check" CHECK (("attempt_count" > 0)),
    CONSTRAINT "job_execution_keys_status_check" CHECK (("status" = ANY (ARRAY['running'::"text", 'success'::"text", 'partial'::"text", 'failed'::"text", 'skipped'::"text"])))
);


ALTER TABLE "jobs"."job_execution_keys" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "jobs"."lambda_job_leases" (
    "job_name" "text" NOT NULL,
    "owner_id" "uuid" NOT NULL,
    "expires_at" timestamp with time zone NOT NULL
);


ALTER TABLE "jobs"."lambda_job_leases" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "jobs"."provider_run_results" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "refresh_run_id" "uuid" NOT NULL,
    "provider_id" "uuid" NOT NULL,
    "scope" "text" NOT NULL,
    "status" "text" NOT NULL,
    "structure_validated" boolean,
    "observed_count" integer DEFAULT 0 NOT NULL,
    "candidate_count" integer DEFAULT 0 NOT NULL,
    "fresh_event_count" integer DEFAULT 0 NOT NULL,
    "carried_forward_count" integer DEFAULT 0 NOT NULL,
    "malformed_count" integer DEFAULT 0 NOT NULL,
    "retry_count" integer DEFAULT 0 NOT NULL,
    "warnings" "jsonb" DEFAULT '[]'::"jsonb" NOT NULL,
    "error" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "metrics" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    CONSTRAINT "provider_run_results_candidate_count_check" CHECK (("candidate_count" >= 0)),
    CONSTRAINT "provider_run_results_carried_forward_count_check" CHECK (("carried_forward_count" >= 0)),
    CONSTRAINT "provider_run_results_fresh_event_count_check" CHECK (("fresh_event_count" >= 0)),
    CONSTRAINT "provider_run_results_malformed_count_check" CHECK (("malformed_count" >= 0)),
    CONSTRAINT "provider_run_results_observed_count_check" CHECK (("observed_count" >= 0)),
    CONSTRAINT "provider_run_results_retry_count_check" CHECK (("retry_count" >= 0)),
    CONSTRAINT "provider_run_results_scope_check" CHECK (("scope" = ANY (ARRAY['BIST100'::"text", 'NASDAQ100'::"text", 'ECONOMIC'::"text", 'EARNINGS'::"text", 'CRYPTO'::"text", 'TEFAS'::"text", 'FX'::"text", 'PORTFOLIO'::"text"]))),
    CONSTRAINT "provider_run_results_status_check" CHECK (("status" = ANY (ARRAY['success'::"text", 'partial'::"text", 'failed'::"text"])))
);


ALTER TABLE "jobs"."provider_run_results" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "jobs"."refresh_runs" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "job_name" "text" NOT NULL,
    "trigger_type" "text" DEFAULT 'scheduled'::"text" NOT NULL,
    "started_at" timestamp with time zone NOT NULL,
    "finished_at" timestamp with time zone,
    "coverage_start" "date",
    "coverage_end" "date",
    "status" "text" NOT NULL,
    "sync_action" "text",
    "fresh_event_count" integer DEFAULT 0 NOT NULL,
    "final_event_count" integer DEFAULT 0 NOT NULL,
    "warnings" "jsonb" DEFAULT '[]'::"jsonb" NOT NULL,
    "metrics" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "error" "text",
    "github_run_id" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "operation_type" "text",
    "provider_id" "uuid",
    "scope" "text",
    "skip_reason" "text",
    "github_run_attempt" integer,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "notification_status" "text" DEFAULT 'not_required'::"text" NOT NULL,
    "notification_error" "text",
    "notified_at" timestamp with time zone,
    "execution_platform" "text",
    CONSTRAINT "refresh_runs_check" CHECK ((("coverage_start" IS NULL) OR ("coverage_end" IS NULL) OR ("coverage_start" <= "coverage_end"))),
    CONSTRAINT "refresh_runs_check1" CHECK ((("finished_at" IS NULL) OR ("finished_at" >= "started_at"))),
    CONSTRAINT "refresh_runs_execution_platform_check" CHECK ((("execution_platform" IS NULL) OR ("execution_platform" = ANY (ARRAY['github_actions'::"text", 'aws_lambda'::"text", 'supabase_edge'::"text", 'local'::"text"])))),
    CONSTRAINT "refresh_runs_final_event_count_check" CHECK (("final_event_count" >= 0)),
    CONSTRAINT "refresh_runs_fresh_event_count_check" CHECK (("fresh_event_count" >= 0)),
    CONSTRAINT "refresh_runs_github_run_attempt_check" CHECK ((("github_run_attempt" IS NULL) OR ("github_run_attempt" >= 1))),
    CONSTRAINT "refresh_runs_notification_consistency_check" CHECK (((("notification_status" = 'sent'::"text") AND ("notified_at" IS NOT NULL)) OR (("notification_status" <> 'sent'::"text") AND ("notified_at" IS NULL)))),
    CONSTRAINT "refresh_runs_notification_status_check" CHECK (("notification_status" = ANY (ARRAY['not_required'::"text", 'pending'::"text", 'sent'::"text", 'failed'::"text", 'disabled'::"text", 'not_configured'::"text", 'skipped_dry_run'::"text"]))),
    CONSTRAINT "refresh_runs_operation_type_check" CHECK ((("operation_type" IS NULL) OR ("operation_type" = ANY (ARRAY['prices_sync'::"text", 'calendar_refresh'::"text", 'portfolio_snapshot'::"text", 'notification_dispatch'::"text"])))),
    CONSTRAINT "refresh_runs_status_check" CHECK (("status" = ANY (ARRAY['running'::"text", 'success'::"text", 'partial'::"text", 'failed'::"text", 'skipped'::"text"]))),
    CONSTRAINT "refresh_runs_trigger_type_check" CHECK (("trigger_type" = ANY (ARRAY['scheduled'::"text", 'manual'::"text"])))
);


ALTER TABLE "jobs"."refresh_runs" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "notifications"."deliveries" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "notification_id" "uuid" NOT NULL,
    "device_id" "uuid" NOT NULL,
    "status" "text" DEFAULT 'pending'::"text" NOT NULL,
    "attempts" integer DEFAULT 0 NOT NULL,
    "next_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "lease_token" "uuid",
    "lease_until" timestamp with time zone,
    "ticket_id" "text",
    "error_code" "text",
    "attempted_at" timestamp with time zone,
    "device_version" timestamp with time zone,
    CONSTRAINT "deliveries_status_check" CHECK (("status" = ANY (ARRAY['pending'::"text", 'sending'::"text", 'ticket'::"text", 'accepted'::"text", 'failed'::"text", 'cancelled'::"text", 'unknown'::"text"])))
);


ALTER TABLE "notifications"."deliveries" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "notifications"."devices" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "installation_id" "uuid" NOT NULL,
    "project_id" "uuid" NOT NULL,
    "environment" "text" NOT NULL,
    "token" "text" NOT NULL,
    "active" boolean DEFAULT true NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "devices_environment_check" CHECK (("environment" = ANY (ARRAY['development'::"text", 'production'::"text"]))),
    CONSTRAINT "devices_token_check" CHECK ((("length"("token") >= 20) AND ("length"("token") <= 256)))
);


ALTER TABLE "notifications"."devices" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "notifications"."event_importance" (
    "event_code" "text" NOT NULL,
    "importance" integer NOT NULL,
    CONSTRAINT "event_importance_importance_check" CHECK ((("importance" >= 1) AND ("importance" <= 3)))
);


ALTER TABLE "notifications"."event_importance" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "notifications"."outbox" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "kind" "text" NOT NULL,
    "event_date" "date" NOT NULL,
    "event_key" "text" NOT NULL,
    "title" "text" NOT NULL,
    "body" "text" NOT NULL,
    "data" "jsonb" NOT NULL,
    "scheduled_at" timestamp with time zone NOT NULL,
    "expires_at" timestamp with time zone NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "outbox_check" CHECK (("expires_at" > "scheduled_at")),
    CONSTRAINT "outbox_kind_check" CHECK (("kind" = ANY (ARRAY['earnings_morning'::"text", 'macro_morning'::"text", 'earnings_midday'::"text", 'daily_portfolio'::"text", 'analysis_ready'::"text", 'watchlist_earnings'::"text", 'economic_reminder'::"text", 'earnings_today'::"text", 'earnings_tomorrow'::"text"])))
);


ALTER TABLE "notifications"."outbox" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "notifications"."preferences" (
    "user_id" "uuid" NOT NULL,
    "timezone" "text" DEFAULT 'Europe/Istanbul'::"text" NOT NULL,
    "earnings_morning" boolean DEFAULT true NOT NULL,
    "macro_morning" boolean DEFAULT true NOT NULL,
    "earnings_midday" boolean DEFAULT true NOT NULL,
    "daily_portfolio" boolean DEFAULT true NOT NULL,
    "countries" "text"[] DEFAULT ARRAY['TR'::"text", 'US'::"text"] NOT NULL,
    "min_importance" integer DEFAULT 1 NOT NULL,
    "watchlist_earnings" boolean DEFAULT true NOT NULL,
    "economic_reminders" boolean DEFAULT true NOT NULL,
    "earnings_today" boolean DEFAULT true NOT NULL,
    "earnings_tomorrow" boolean DEFAULT true NOT NULL,
    CONSTRAINT "preferences_min_importance_check" CHECK ((("min_importance" >= 1) AND ("min_importance" <= 3)))
);


ALTER TABLE "notifications"."preferences" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "private"."investment_reset_requests" (
    "user_id" "uuid" NOT NULL,
    "client_request_id" "uuid" NOT NULL,
    "confirmation" "text" NOT NULL,
    "result" "jsonb",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "completed_at" timestamp with time zone,
    CONSTRAINT "investment_reset_requests_completion_check" CHECK (((("result" IS NULL) AND ("completed_at" IS NULL)) OR (("result" IS NOT NULL) AND ("completed_at" IS NOT NULL)))),
    CONSTRAINT "investment_reset_requests_confirmation_check" CHECK (("confirmation" = 'RESET_ALL_INVESTMENTS'::"text"))
);


ALTER TABLE "private"."investment_reset_requests" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "private"."portfolio_request_keys" (
    "portfolio_id" "uuid" NOT NULL,
    "client_request_id" "uuid" NOT NULL,
    "action" "text" NOT NULL,
    "payload" "jsonb" NOT NULL,
    "resource_id" "uuid",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "portfolio_request_keys_action_check" CHECK (("action" = ANY (ARRAY['record_transaction'::"text", 'record_cash_flow'::"text", 'reverse_transaction'::"text", 'reverse_cash_flow'::"text", 'initialize_cash_accounts'::"text"])))
);


ALTER TABLE "private"."portfolio_request_keys" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."earnings_events" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "instrument_id" "uuid" NOT NULL,
    "market" "text" NOT NULL,
    "identity_key" "text" NOT NULL,
    "fiscal_year" integer,
    "fiscal_period" "text",
    "period_start" "date",
    "period_end" "date",
    "earnings_date" "date" NOT NULL,
    "session" "text",
    "date_type" "text",
    "provider_id" "uuid",
    "source_provider" "text",
    "source_event_id" "text",
    "source_url" "text",
    "source_type" "text",
    "publish_date" "date",
    "disclosure_index" bigint,
    "is_active" boolean DEFAULT true NOT NULL,
    "is_stale" boolean DEFAULT false NOT NULL,
    "carried_forward" boolean DEFAULT false NOT NULL,
    "first_seen_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "last_seen_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "last_changed_at" timestamp with time zone,
    "last_refresh_run_id" "uuid",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "earnings_events_check" CHECK ((("period_start" IS NULL) OR ("period_end" IS NULL) OR ("period_start" <= "period_end"))),
    CONSTRAINT "earnings_events_check1" CHECK (((("market" = 'BIST100'::"text") AND ("fiscal_year" IS NOT NULL) AND ("fiscal_period" IS NOT NULL) AND ("period_start" IS NOT NULL) AND ("period_end" IS NOT NULL) AND ("session" IS NULL)) OR (("market" = 'NASDAQ100'::"text") AND ("session" IS NOT NULL)))),
    CONSTRAINT "earnings_events_fiscal_period_check" CHECK ((("fiscal_period" IS NULL) OR ("fiscal_period" = ANY (ARRAY['Q1'::"text", 'Q2'::"text", 'Q3'::"text", 'FY'::"text"])))),
    CONSTRAINT "earnings_events_market_check" CHECK (("market" = ANY (ARRAY['BIST100'::"text", 'NASDAQ100'::"text"]))),
    CONSTRAINT "earnings_events_session_check" CHECK ((("session" IS NULL) OR ("session" = ANY (ARRAY['pre_market'::"text", 'time_not_supplied'::"text", 'after_hours'::"text"]))))
);


ALTER TABLE "public"."earnings_events" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."economic_events" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "identity_key" "text" NOT NULL,
    "provider_id" "uuid" NOT NULL,
    "event_code" "text",
    "name" "text" NOT NULL,
    "country" "text" NOT NULL,
    "reference_period" "text",
    "scheduled_at" timestamp with time zone NOT NULL,
    "source_event_id" "text",
    "source_url" "text",
    "is_active" boolean DEFAULT true NOT NULL,
    "is_stale" boolean DEFAULT false NOT NULL,
    "carried_forward" boolean DEFAULT false NOT NULL,
    "first_seen_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "last_seen_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "last_changed_at" timestamp with time zone,
    "last_refresh_run_id" "uuid",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "economic_events_country_check" CHECK (("country" = ANY (ARRAY['TR'::"text", 'US'::"text"])))
);


ALTER TABLE "public"."economic_events" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."inflation_benchmark_monthly" (
    "series_code" "text" NOT NULL,
    "reference_month" "date" NOT NULL,
    "index_value" numeric(30,12) NOT NULL,
    "base_period" "text" NOT NULL,
    "provider_code" "text" NOT NULL,
    "first_observed_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "fetched_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "inflation_benchmark_monthly_index_value_check" CHECK (("index_value" > (0)::numeric)),
    CONSTRAINT "inflation_benchmark_monthly_provider_code_check" CHECK (("provider_code" = ANY (ARRAY['BLS'::"text", 'TUIK'::"text"]))),
    CONSTRAINT "inflation_benchmark_monthly_reference_month_check" CHECK ((EXTRACT(day FROM "reference_month") = (1)::numeric)),
    CONSTRAINT "inflation_benchmark_monthly_series_code_check" CHECK (("series_code" = ANY (ARRAY['US_CPI'::"text", 'TR_CPI'::"text"]))),
    CONSTRAINT "inflation_benchmark_source" CHECK (((("series_code" = 'US_CPI'::"text") AND ("provider_code" = 'BLS'::"text")) OR (("series_code" = 'TR_CPI'::"text") AND ("provider_code" = 'TUIK'::"text"))))
);


ALTER TABLE "public"."inflation_benchmark_monthly" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."instrument_latest_prices" (
    "instrument_id" "uuid" NOT NULL,
    "price" numeric(30,12) NOT NULL,
    "currency" "text" NOT NULL,
    "previous_close" numeric(30,12),
    "change_amount" numeric(30,12),
    "change_percent" numeric(20,8),
    "price_at" timestamp with time zone NOT NULL,
    "fetched_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "provider_code" "text" NOT NULL,
    "is_stale" boolean DEFAULT false NOT NULL,
    "stale_reason" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "instrument_latest_prices_currency_check" CHECK (("currency" = ANY (ARRAY['TRY'::"text", 'USD'::"text"]))),
    CONSTRAINT "instrument_latest_prices_previous_close_check" CHECK ((("previous_close" IS NULL) OR ("previous_close" > (0)::numeric))),
    CONSTRAINT "instrument_latest_prices_price_check" CHECK (("price" > (0)::numeric))
);


ALTER TABLE "public"."instrument_latest_prices" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."instruments" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "market" "text" NOT NULL,
    "symbol" "text" NOT NULL,
    "company_name" "text" NOT NULL,
    "is_active" boolean DEFAULT true NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "asset_type" "text" NOT NULL,
    "currency" "text" NOT NULL,
    CONSTRAINT "instruments_asset_type_check" CHECK (("asset_type" = ANY (ARRAY['stock'::"text", 'crypto'::"text", 'fund'::"text", 'fx'::"text"]))),
    CONSTRAINT "instruments_currency_check" CHECK (("currency" = ANY (ARRAY['TRY'::"text", 'USD'::"text"]))),
    CONSTRAINT "instruments_market_check" CHECK (("market" = ANY (ARRAY['BIST100'::"text", 'NASDAQ100'::"text", 'CRYPTO'::"text", 'TEFAS'::"text", 'FX'::"text"])))
);


ALTER TABLE "public"."instruments" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."kap_member_mappings" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "instrument_id" "uuid" NOT NULL,
    "mkk_member_oid" "text" NOT NULL,
    "kap_company_name" "text",
    "last_verified_at" timestamp with time zone,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."kap_member_mappings" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."market_benchmark_daily" (
    "series_code" "text" NOT NULL,
    "price_date" "date" NOT NULL,
    "close_value" numeric(30,12) NOT NULL,
    "currency" "text" NOT NULL,
    "provider_code" "text" NOT NULL,
    "fetched_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "market_benchmark_currency" CHECK (((("series_code" = ANY (ARRAY['BIST100'::"text", 'USDTRY'::"text"])) AND ("currency" = 'TRY'::"text")) OR (("series_code" = 'NASDAQ100'::"text") AND ("currency" = 'USD'::"text")))),
    CONSTRAINT "market_benchmark_daily_close_value_check" CHECK (("close_value" > (0)::numeric)),
    CONSTRAINT "market_benchmark_daily_currency_check" CHECK (("currency" = ANY (ARRAY['TRY'::"text", 'USD'::"text"]))),
    CONSTRAINT "market_benchmark_daily_provider_code_check" CHECK (("provider_code" = 'YAHOO_FINANCE'::"text")),
    CONSTRAINT "market_benchmark_daily_series_code_check" CHECK (("series_code" = ANY (ARRAY['BIST100'::"text", 'NASDAQ100'::"text", 'USDTRY'::"text"])))
);


ALTER TABLE "public"."market_benchmark_daily" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."mobile_diagnostic_logs" (
    "id" bigint NOT NULL,
    "event_id" "uuid" NOT NULL,
    "user_id" "uuid" NOT NULL,
    "occurred_at" timestamp with time zone NOT NULL,
    "received_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "level" "text" NOT NULL,
    "event" "text" NOT NULL,
    "error_code" "text",
    "http_status" integer,
    "platform" "text" NOT NULL,
    "app_version" "text" NOT NULL,
    "environment" "text" NOT NULL,
    CONSTRAINT "mobile_diagnostic_logs_app_version_check" CHECK (("app_version" ~ '^[0-9]+(\.[0-9]+){1,3}$'::"text")),
    CONSTRAINT "mobile_diagnostic_logs_environment_check" CHECK (("environment" = 'preview'::"text")),
    CONSTRAINT "mobile_diagnostic_logs_error_code_check" CHECK (("error_code" = ANY (ARRAY['notification_auth_required'::"text", 'notification_invalid_device'::"text", 'notification_device_conflict'::"text", 'notification_invalid_preferences'::"text"]))),
    CONSTRAINT "mobile_diagnostic_logs_http_status_check" CHECK ((("http_status" >= 100) AND ("http_status" <= 599))),
    CONSTRAINT "mobile_diagnostic_logs_level_check" CHECK (("level" = ANY (ARRAY['info'::"text", 'warn'::"text", 'error'::"text"]))),
    CONSTRAINT "mobile_diagnostic_logs_platform_check" CHECK (("platform" = ANY (ARRAY['ios'::"text", 'android'::"text", 'web'::"text"])))
);


ALTER TABLE "public"."mobile_diagnostic_logs" OWNER TO "postgres";


ALTER TABLE "public"."mobile_diagnostic_logs" ALTER COLUMN "id" ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME "public"."mobile_diagnostic_logs_id_seq"
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);



CREATE TABLE IF NOT EXISTS "public"."portfolio_cash_accounts" (
    "portfolio_id" "uuid" NOT NULL,
    "currency" "text" NOT NULL,
    "current_balance" numeric DEFAULT 0 NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "portfolio_cash_accounts_currency_check" CHECK (("currency" = ANY (ARRAY['TRY'::"text", 'USD'::"text"]))),
    CONSTRAINT "portfolio_cash_accounts_current_balance_check" CHECK ((("current_balance" >= (0)::numeric) AND ("current_balance" <> 'NaN'::numeric) AND ("current_balance" <> 'Infinity'::numeric) AND ("current_balance" <> '-Infinity'::numeric)))
);


ALTER TABLE "public"."portfolio_cash_accounts" OWNER TO "postgres";


COMMENT ON COLUMN "public"."portfolio_cash_accounts"."current_balance" IS 'Optional manually entered cash; trades do not change this amount.';



CREATE TABLE IF NOT EXISTS "public"."portfolio_instruments" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "portfolio_id" "uuid" NOT NULL,
    "instrument_id" "uuid" NOT NULL,
    "is_visible" boolean DEFAULT true NOT NULL,
    "display_order" integer DEFAULT 0 NOT NULL,
    "added_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "portfolio_instruments_display_order_check" CHECK (("display_order" >= 0))
);


ALTER TABLE "public"."portfolio_instruments" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."portfolio_snapshot_markets" (
    "snapshot_id" "uuid" NOT NULL,
    "market" "text" NOT NULL,
    "holdings_value_base" numeric NOT NULL,
    "unrealized_pnl_base" numeric NOT NULL,
    "realized_pnl_base" numeric NOT NULL,
    "realized_pnl_try" numeric,
    "realized_pnl_usd" numeric,
    "unrealized_pnl_try" numeric,
    "unrealized_pnl_usd" numeric,
    "cost_try" numeric,
    "cost_usd" numeric,
    CONSTRAINT "portfolio_snapshot_markets_market_check" CHECK (("market" = ANY (ARRAY['BIST100'::"text", 'NASDAQ100'::"text", 'CRYPTO'::"text", 'TEFAS'::"text", 'FX'::"text"])))
);


ALTER TABLE "public"."portfolio_snapshot_markets" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."portfolio_snapshot_positions" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "snapshot_id" "uuid" NOT NULL,
    "instrument_id" "uuid" NOT NULL,
    "quantity" numeric(30,12) NOT NULL,
    "price" numeric(30,12) NOT NULL,
    "price_currency" "text" NOT NULL,
    "price_at" timestamp with time zone NOT NULL,
    "provider_code" "text" NOT NULL,
    "fx_rate" numeric(30,12) NOT NULL,
    "fx_rate_at" timestamp with time zone,
    "market_value_base" numeric(30,12) NOT NULL,
    "cost_basis_base" numeric(30,12) NOT NULL,
    "unrealized_pnl_base" numeric(30,12) NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "price_is_stale" boolean DEFAULT false NOT NULL,
    "price_stale_reason" "text",
    CONSTRAINT "portfolio_snapshot_positions_cost_basis_base_check" CHECK (("cost_basis_base" >= (0)::numeric)),
    CONSTRAINT "portfolio_snapshot_positions_fx_rate_check" CHECK (("fx_rate" > (0)::numeric)),
    CONSTRAINT "portfolio_snapshot_positions_market_value_base_check" CHECK (("market_value_base" >= (0)::numeric)),
    CONSTRAINT "portfolio_snapshot_positions_price_check" CHECK (("price" > (0)::numeric)),
    CONSTRAINT "portfolio_snapshot_positions_price_currency_check" CHECK (("price_currency" = ANY (ARRAY['TRY'::"text", 'USD'::"text"]))),
    CONSTRAINT "portfolio_snapshot_positions_quantity_check" CHECK (("quantity" > (0)::numeric)),
    CONSTRAINT "portfolio_snapshot_positions_stale_consistency_check" CHECK (((("price_is_stale" = false) AND ("price_stale_reason" IS NULL)) OR (("price_is_stale" = true) AND ("price_stale_reason" IS NOT NULL))))
);


ALTER TABLE "public"."portfolio_snapshot_positions" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."portfolio_snapshots" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "portfolio_id" "uuid" NOT NULL,
    "snapshot_date" "date" NOT NULL,
    "base_currency" "text" NOT NULL,
    "cash_value_base" numeric(30,12) NOT NULL,
    "holdings_value_base" numeric(30,12) NOT NULL,
    "total_value_base" numeric(30,12) NOT NULL,
    "total_cost_base" numeric(30,12) NOT NULL,
    "realized_pnl_base" numeric(30,12) NOT NULL,
    "unrealized_pnl_base" numeric(30,12) NOT NULL,
    "absolute_pnl_base" numeric(30,12) NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "valuation_status" "text" DEFAULT 'success'::"text" NOT NULL,
    "warnings" "jsonb" DEFAULT '[]'::"jsonb" NOT NULL,
    "calculation_version" integer DEFAULT 1 NOT NULL,
    "usd_try_rate" numeric,
    "usd_try_rate_at" timestamp with time zone,
    "captured_at" timestamp with time zone,
    "market_breakdown_complete" boolean DEFAULT false NOT NULL,
    "usd_try_rate_is_stale" boolean DEFAULT false NOT NULL,
    "realized_pnl_try" numeric,
    "realized_pnl_usd" numeric,
    "unrealized_pnl_try" numeric,
    "unrealized_pnl_usd" numeric,
    "total_cost_try" numeric,
    "total_cost_usd" numeric,
    CONSTRAINT "portfolio_snapshots_base_currency_check" CHECK (("base_currency" = ANY (ARRAY['TRY'::"text", 'USD'::"text"]))),
    CONSTRAINT "portfolio_snapshots_calculation_version_check" CHECK (("calculation_version" > 0)),
    CONSTRAINT "portfolio_snapshots_usd_try_rate_check" CHECK ((("usd_try_rate" > (0)::numeric) AND ("usd_try_rate" <> ALL (ARRAY['NaN'::numeric, 'Infinity'::numeric])))),
    CONSTRAINT "portfolio_snapshots_valuation_status_check" CHECK (("valuation_status" = ANY (ARRAY['success'::"text", 'partial'::"text"]))),
    CONSTRAINT "portfolio_snapshots_warnings_array_check" CHECK (("jsonb_typeof"("warnings") = 'array'::"text"))
);


ALTER TABLE "public"."portfolio_snapshots" OWNER TO "postgres";


COMMENT ON COLUMN "public"."portfolio_snapshots"."absolute_pnl_base" IS 'Realized plus unrealized P/L for calculation_version >= 2; legacy snapshots retain their original values.';



CREATE TABLE IF NOT EXISTS "public"."portfolio_transactions" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "portfolio_id" "uuid" NOT NULL,
    "instrument_id" "uuid" NOT NULL,
    "transaction_type" "text" NOT NULL,
    "quantity" numeric(30,12) NOT NULL,
    "unit_price" numeric(30,12) NOT NULL,
    "transaction_currency" "text" NOT NULL,
    "transaction_at" timestamp with time zone NOT NULL,
    "notes" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "client_request_id" "uuid" NOT NULL,
    "is_reversed" boolean DEFAULT false NOT NULL,
    "reversed_at" timestamp with time zone,
    "reversal_reason" "text",
    "reversal_client_request_id" "uuid",
    "usd_try_rate" numeric,
    "usd_try_rate_at" timestamp with time zone,
    CONSTRAINT "portfolio_transactions_quantity_check" CHECK (("quantity" > (0)::numeric)),
    CONSTRAINT "portfolio_transactions_quantity_finite_check" CHECK ((("quantity" <> 'NaN'::numeric) AND ("quantity" <> 'Infinity'::numeric) AND ("quantity" <> '-Infinity'::numeric))),
    CONSTRAINT "portfolio_transactions_reversal_state_check" CHECK (((("is_reversed" = false) AND ("reversed_at" IS NULL) AND ("reversal_reason" IS NULL) AND ("reversal_client_request_id" IS NULL)) OR (("is_reversed" = true) AND ("reversed_at" IS NOT NULL) AND ("reversal_reason" IS NOT NULL) AND ("length"("btrim"("reversal_reason")) > 0) AND ("reversal_client_request_id" IS NOT NULL) AND ("reversal_client_request_id" <> "client_request_id")))),
    CONSTRAINT "portfolio_transactions_transaction_currency_check" CHECK (("transaction_currency" = ANY (ARRAY['TRY'::"text", 'USD'::"text"]))),
    CONSTRAINT "portfolio_transactions_transaction_type_check" CHECK (("transaction_type" = ANY (ARRAY['BUY'::"text", 'SELL'::"text"]))),
    CONSTRAINT "portfolio_transactions_unit_price_check" CHECK (("unit_price" > (0)::numeric)),
    CONSTRAINT "portfolio_transactions_unit_price_finite_check" CHECK ((("unit_price" <> 'NaN'::numeric) AND ("unit_price" <> 'Infinity'::numeric) AND ("unit_price" <> '-Infinity'::numeric))),
    CONSTRAINT "portfolio_transactions_usd_try_rate_check" CHECK ((("usd_try_rate" IS NULL) OR (("usd_try_rate" > (0)::numeric) AND ("usd_try_rate" <> ALL (ARRAY['NaN'::numeric, 'Infinity'::numeric, '-Infinity'::numeric]))))),
    CONSTRAINT "portfolio_transactions_usd_try_rate_pair_check" CHECK ((("usd_try_rate" IS NULL) = ("usd_try_rate_at" IS NULL)))
);


ALTER TABLE "public"."portfolio_transactions" OWNER TO "postgres";


COMMENT ON COLUMN "public"."portfolio_transactions"."client_request_id" IS 'Caller-generated UUID used to make transaction creation idempotent within a portfolio.';



CREATE TABLE IF NOT EXISTS "public"."portfolios" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "name" "text" NOT NULL,
    "base_currency" "text" NOT NULL,
    "is_default" boolean DEFAULT false NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "archived_at" timestamp with time zone,
    CONSTRAINT "portfolios_base_currency_check" CHECK (("base_currency" = ANY (ARRAY['TRY'::"text", 'USD'::"text"]))),
    CONSTRAINT "portfolios_name_check" CHECK (("length"(TRIM(BOTH FROM "name")) > 0))
);


ALTER TABLE "public"."portfolios" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."user_watchlist_items" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "instrument_id" "uuid" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."user_watchlist_items" OWNER TO "postgres";


ALTER TABLE ONLY "analysis_backend"."connections"
    ADD CONSTRAINT "connections_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "analysis_backend"."connections"
    ADD CONSTRAINT "connections_user_id_id_key" UNIQUE ("user_id", "id");



ALTER TABLE ONLY "analysis_backend"."job_model_bindings"
    ADD CONSTRAINT "job_model_bindings_pkey" PRIMARY KEY ("job_id", "tier");



ALTER TABLE ONLY "analysis_backend"."jobs"
    ADD CONSTRAINT "jobs_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "analysis_backend"."jobs"
    ADD CONSTRAINT "jobs_user_id_id_key" UNIQUE ("user_id", "id");



ALTER TABLE ONLY "analysis_backend"."jobs"
    ADD CONSTRAINT "jobs_user_id_request_key_key" UNIQUE ("user_id", "request_key");



ALTER TABLE ONLY "analysis_backend"."memory"
    ADD CONSTRAINT "memory_pkey" PRIMARY KEY ("analysis_id");



ALTER TABLE ONLY "analysis_backend"."provider_model_catalog"
    ADD CONSTRAINT "provider_model_catalog_pkey" PRIMARY KEY ("provider");



ALTER TABLE ONLY "analysis_backend"."rate_limits"
    ADD CONSTRAINT "rate_limits_pkey" PRIMARY KEY ("user_id", "action");



ALTER TABLE ONLY "analysis_backend"."schema_revision"
    ADD CONSTRAINT "schema_revision_pkey" PRIMARY KEY ("singleton");



ALTER TABLE ONLY "jobs"."data_providers"
    ADD CONSTRAINT "data_providers_code_key" UNIQUE ("code");



ALTER TABLE ONLY "jobs"."data_providers"
    ADD CONSTRAINT "data_providers_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "jobs"."job_execution_keys"
    ADD CONSTRAINT "job_execution_keys_pkey" PRIMARY KEY ("job_name", "execution_key");



ALTER TABLE ONLY "jobs"."lambda_job_leases"
    ADD CONSTRAINT "lambda_job_leases_pkey" PRIMARY KEY ("job_name");



ALTER TABLE ONLY "jobs"."provider_run_results"
    ADD CONSTRAINT "provider_run_results_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "jobs"."provider_run_results"
    ADD CONSTRAINT "provider_run_results_refresh_run_id_provider_id_scope_key" UNIQUE ("refresh_run_id", "provider_id", "scope");



ALTER TABLE ONLY "jobs"."refresh_runs"
    ADD CONSTRAINT "refresh_runs_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "notifications"."deliveries"
    ADD CONSTRAINT "deliveries_notification_id_device_id_key" UNIQUE ("notification_id", "device_id");



ALTER TABLE ONLY "notifications"."deliveries"
    ADD CONSTRAINT "deliveries_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "notifications"."devices"
    ADD CONSTRAINT "devices_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "notifications"."devices"
    ADD CONSTRAINT "devices_project_id_environment_token_key" UNIQUE ("project_id", "environment", "token");



ALTER TABLE ONLY "notifications"."devices"
    ADD CONSTRAINT "devices_user_id_installation_id_project_id_environment_key" UNIQUE ("user_id", "installation_id", "project_id", "environment");



ALTER TABLE ONLY "notifications"."event_importance"
    ADD CONSTRAINT "event_importance_pkey" PRIMARY KEY ("event_code");



ALTER TABLE ONLY "notifications"."outbox"
    ADD CONSTRAINT "outbox_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "notifications"."outbox"
    ADD CONSTRAINT "outbox_user_id_kind_event_date_event_key_key" UNIQUE ("user_id", "kind", "event_date", "event_key");



ALTER TABLE ONLY "notifications"."preferences"
    ADD CONSTRAINT "preferences_pkey" PRIMARY KEY ("user_id");



ALTER TABLE ONLY "private"."investment_reset_requests"
    ADD CONSTRAINT "investment_reset_requests_pkey" PRIMARY KEY ("user_id", "client_request_id");



ALTER TABLE ONLY "private"."portfolio_request_keys"
    ADD CONSTRAINT "portfolio_request_keys_pkey" PRIMARY KEY ("portfolio_id", "client_request_id");



ALTER TABLE ONLY "public"."earnings_events"
    ADD CONSTRAINT "earnings_events_market_identity_key_key" UNIQUE ("market", "identity_key");



ALTER TABLE ONLY "public"."earnings_events"
    ADD CONSTRAINT "earnings_events_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."economic_events"
    ADD CONSTRAINT "economic_events_identity_key_key" UNIQUE ("identity_key");



ALTER TABLE ONLY "public"."economic_events"
    ADD CONSTRAINT "economic_events_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."inflation_benchmark_monthly"
    ADD CONSTRAINT "inflation_benchmark_monthly_pkey" PRIMARY KEY ("series_code", "reference_month");



ALTER TABLE ONLY "public"."instrument_latest_prices"
    ADD CONSTRAINT "instrument_latest_prices_pkey" PRIMARY KEY ("instrument_id");



ALTER TABLE ONLY "public"."instruments"
    ADD CONSTRAINT "instruments_market_symbol_key" UNIQUE ("market", "symbol");



ALTER TABLE ONLY "public"."instruments"
    ADD CONSTRAINT "instruments_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."kap_member_mappings"
    ADD CONSTRAINT "kap_member_mappings_instrument_id_key" UNIQUE ("instrument_id");



ALTER TABLE ONLY "public"."kap_member_mappings"
    ADD CONSTRAINT "kap_member_mappings_mkk_member_oid_key" UNIQUE ("mkk_member_oid");



ALTER TABLE ONLY "public"."kap_member_mappings"
    ADD CONSTRAINT "kap_member_mappings_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."market_benchmark_daily"
    ADD CONSTRAINT "market_benchmark_daily_pkey" PRIMARY KEY ("series_code", "price_date");



ALTER TABLE ONLY "public"."mobile_diagnostic_logs"
    ADD CONSTRAINT "mobile_diagnostic_logs_event_id_key" UNIQUE ("event_id");



ALTER TABLE ONLY "public"."mobile_diagnostic_logs"
    ADD CONSTRAINT "mobile_diagnostic_logs_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."portfolio_cash_accounts"
    ADD CONSTRAINT "portfolio_cash_accounts_pkey" PRIMARY KEY ("portfolio_id", "currency");



ALTER TABLE ONLY "public"."portfolio_instruments"
    ADD CONSTRAINT "portfolio_instruments_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."portfolio_instruments"
    ADD CONSTRAINT "portfolio_instruments_unique" UNIQUE ("portfolio_id", "instrument_id");



ALTER TABLE ONLY "public"."portfolio_snapshot_markets"
    ADD CONSTRAINT "portfolio_snapshot_markets_pkey" PRIMARY KEY ("snapshot_id", "market");



ALTER TABLE ONLY "public"."portfolio_snapshot_positions"
    ADD CONSTRAINT "portfolio_snapshot_position_unique" UNIQUE ("snapshot_id", "instrument_id");



ALTER TABLE ONLY "public"."portfolio_snapshot_positions"
    ADD CONSTRAINT "portfolio_snapshot_positions_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."portfolio_snapshots"
    ADD CONSTRAINT "portfolio_snapshot_unique" UNIQUE ("portfolio_id", "snapshot_date");



ALTER TABLE ONLY "public"."portfolio_snapshots"
    ADD CONSTRAINT "portfolio_snapshots_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."portfolio_transactions"
    ADD CONSTRAINT "portfolio_transactions_client_request_unique" UNIQUE ("portfolio_id", "client_request_id");



ALTER TABLE ONLY "public"."portfolio_transactions"
    ADD CONSTRAINT "portfolio_transactions_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."portfolio_transactions"
    ADD CONSTRAINT "portfolio_transactions_scope_unique" UNIQUE ("id", "portfolio_id", "instrument_id");



ALTER TABLE ONLY "public"."portfolios"
    ADD CONSTRAINT "portfolios_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."user_watchlist_items"
    ADD CONSTRAINT "user_watchlist_items_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."user_watchlist_items"
    ADD CONSTRAINT "user_watchlist_items_user_instrument_key" UNIQUE ("user_id", "instrument_id");



CREATE INDEX "analysis_connections_user" ON "analysis_backend"."connections" USING "btree" ("user_id", "created_at" DESC);



CREATE INDEX "analysis_jobs_active" ON "analysis_backend"."jobs" USING "btree" ("lease_until") WHERE ("status" = ANY (ARRAY['reserved'::"text", 'running'::"text"]));



CREATE UNIQUE INDEX "analysis_jobs_report_path" ON "analysis_backend"."jobs" USING "btree" ("report_path") WHERE ("report_path" IS NOT NULL);



CREATE INDEX "analysis_jobs_reserved_created" ON "analysis_backend"."jobs" USING "btree" ("created_at", "id") WHERE ("status" = 'reserved'::"text");



CREATE INDEX "analysis_jobs_user_created" ON "analysis_backend"."jobs" USING "btree" ("user_id", "created_at" DESC, "id" DESC);



CREATE INDEX "analysis_memory_context" ON "analysis_backend"."memory" USING "btree" ("user_id", "ticker", "resolved_at" DESC, "analysis_id" DESC);



CREATE INDEX "analysis_memory_due" ON "analysis_backend"."memory" USING "btree" ("next_evaluation_at") WHERE ("outcome" IS NULL);



CREATE INDEX "idx_provider_results_provider" ON "jobs"."provider_run_results" USING "btree" ("provider_id", "created_at" DESC);



CREATE INDEX "idx_provider_results_run" ON "jobs"."provider_run_results" USING "btree" ("refresh_run_id");



CREATE INDEX "idx_refresh_runs_job_started" ON "jobs"."refresh_runs" USING "btree" ("job_name", "started_at" DESC);



CREATE INDEX "idx_refresh_runs_status" ON "jobs"."refresh_runs" USING "btree" ("status", "started_at" DESC);



CREATE UNIQUE INDEX "refresh_runs_github_idempotency_idx" ON "jobs"."refresh_runs" USING "btree" ("job_name", "github_run_id", "github_run_attempt") WHERE (("github_run_id" IS NOT NULL) AND ("github_run_attempt" IS NOT NULL));



CREATE INDEX "notification_due" ON "notifications"."deliveries" USING "btree" ("next_at") WHERE ("status" = ANY (ARRAY['pending'::"text", 'ticket'::"text"]));



CREATE INDEX "idx_earnings_events_active" ON "public"."earnings_events" USING "btree" ("market", "is_active", "earnings_date");



CREATE INDEX "idx_earnings_events_instrument" ON "public"."earnings_events" USING "btree" ("instrument_id", "earnings_date" DESC);



CREATE INDEX "idx_earnings_events_market_date" ON "public"."earnings_events" USING "btree" ("market", "earnings_date");



CREATE INDEX "idx_economic_events_country" ON "public"."economic_events" USING "btree" ("country", "scheduled_at");



CREATE INDEX "idx_economic_events_date" ON "public"."economic_events" USING "btree" ("scheduled_at");



CREATE INDEX "idx_economic_events_provider" ON "public"."economic_events" USING "btree" ("provider_id", "scheduled_at");



CREATE INDEX "idx_instruments_market_active" ON "public"."instruments" USING "btree" ("market", "is_active");



CREATE INDEX "instrument_latest_prices_price_at_idx" ON "public"."instrument_latest_prices" USING "btree" ("price_at" DESC);



CREATE INDEX "instrument_latest_prices_stale_idx" ON "public"."instrument_latest_prices" USING "btree" ("is_stale") WHERE ("is_stale" = true);



CREATE INDEX "mobile_diagnostic_logs_received_at_idx" ON "public"."mobile_diagnostic_logs" USING "btree" ("received_at" DESC, "id" DESC);



CREATE INDEX "portfolio_instruments_instrument_id_idx" ON "public"."portfolio_instruments" USING "btree" ("instrument_id");



CREATE INDEX "portfolio_snapshot_positions_instrument_idx" ON "public"."portfolio_snapshot_positions" USING "btree" ("instrument_id");



CREATE INDEX "portfolio_snapshots_date_idx" ON "public"."portfolio_snapshots" USING "btree" ("portfolio_id", "snapshot_date" DESC);



CREATE INDEX "portfolio_transactions_activity_cursor_idx" ON "public"."portfolio_transactions" USING "btree" ("portfolio_id", "transaction_at" DESC, "created_at" DESC, "id" DESC);



CREATE INDEX "portfolio_transactions_fifo_idx" ON "public"."portfolio_transactions" USING "btree" ("portfolio_id", "instrument_id", "transaction_at", "created_at");



CREATE INDEX "portfolio_transactions_portfolio_date_idx" ON "public"."portfolio_transactions" USING "btree" ("portfolio_id", "transaction_at", "created_at");



CREATE UNIQUE INDEX "portfolio_transactions_reversal_request_unique" ON "public"."portfolio_transactions" USING "btree" ("portfolio_id", "reversal_client_request_id") WHERE ("reversal_client_request_id" IS NOT NULL);



CREATE UNIQUE INDEX "portfolios_one_default_per_user_idx" ON "public"."portfolios" USING "btree" ("user_id") WHERE (("is_default" = true) AND ("archived_at" IS NULL));



CREATE INDEX "portfolios_user_id_idx" ON "public"."portfolios" USING "btree" ("user_id");



CREATE INDEX "user_watchlist_items_user_created_idx" ON "public"."user_watchlist_items" USING "btree" ("user_id", "created_at" DESC, "id" DESC);



CREATE OR REPLACE TRIGGER "binding_update_guard" BEFORE DELETE OR UPDATE ON "analysis_backend"."job_model_bindings" FOR EACH ROW EXECUTE FUNCTION "analysis_backend"."immutable_binding"();



CREATE CONSTRAINT TRIGGER "check_analysis_binding_rows" AFTER INSERT OR DELETE OR UPDATE ON "analysis_backend"."job_model_bindings" DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION "analysis_backend"."check_job_bindings"();



CREATE CONSTRAINT TRIGGER "check_analysis_job_bindings" AFTER INSERT OR UPDATE ON "analysis_backend"."jobs" DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION "analysis_backend"."check_job_bindings"();



CREATE OR REPLACE TRIGGER "connection_identity_guard" BEFORE UPDATE ON "analysis_backend"."connections" FOR EACH ROW EXECUTE FUNCTION "analysis_backend"."immutable_connection_identity"();



CREATE OR REPLACE TRIGGER "job_configuration_guard" BEFORE UPDATE ON "analysis_backend"."jobs" FOR EACH ROW EXECUTE FUNCTION "analysis_backend"."immutable_job_configuration"();



CREATE OR REPLACE TRIGGER "data_providers_updated_at" BEFORE UPDATE ON "jobs"."data_providers" FOR EACH ROW EXECUTE FUNCTION "public"."set_updated_at"();



CREATE OR REPLACE TRIGGER "refresh_runs_updated_at" BEFORE UPDATE ON "jobs"."refresh_runs" FOR EACH ROW EXECUTE FUNCTION "public"."set_updated_at"();



CREATE OR REPLACE TRIGGER "earnings_events_updated_at" BEFORE UPDATE ON "public"."earnings_events" FOR EACH ROW EXECUTE FUNCTION "public"."set_updated_at"();



CREATE OR REPLACE TRIGGER "economic_events_updated_at" BEFORE UPDATE ON "public"."economic_events" FOR EACH ROW EXECUTE FUNCTION "public"."set_updated_at"();



CREATE OR REPLACE TRIGGER "instrument_latest_prices_updated_at" BEFORE UPDATE ON "public"."instrument_latest_prices" FOR EACH ROW EXECUTE FUNCTION "public"."set_portfolio_updated_at"();



CREATE OR REPLACE TRIGGER "instruments_updated_at" BEFORE UPDATE ON "public"."instruments" FOR EACH ROW EXECUTE FUNCTION "public"."set_updated_at"();



CREATE OR REPLACE TRIGGER "kap_member_mappings_updated_at" BEFORE UPDATE ON "public"."kap_member_mappings" FOR EACH ROW EXECUTE FUNCTION "public"."set_updated_at"();



CREATE OR REPLACE TRIGGER "portfolio_transaction_capture_usd_try_rate" BEFORE INSERT ON "public"."portfolio_transactions" FOR EACH ROW EXECUTE FUNCTION "private"."capture_transaction_usd_try_rate"();



CREATE OR REPLACE TRIGGER "portfolio_transactions_updated_at" BEFORE UPDATE ON "public"."portfolio_transactions" FOR EACH ROW EXECUTE FUNCTION "public"."set_portfolio_updated_at"();



CREATE OR REPLACE TRIGGER "portfolios_updated_at" BEFORE UPDATE ON "public"."portfolios" FOR EACH ROW EXECUTE FUNCTION "public"."set_portfolio_updated_at"();



ALTER TABLE ONLY "analysis_backend"."connections"
    ADD CONSTRAINT "connections_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "analysis_backend"."job_model_bindings"
    ADD CONSTRAINT "job_model_bindings_user_id_connection_id_fkey" FOREIGN KEY ("user_id", "connection_id") REFERENCES "analysis_backend"."connections"("user_id", "id") DEFERRABLE INITIALLY DEFERRED;



ALTER TABLE ONLY "analysis_backend"."job_model_bindings"
    ADD CONSTRAINT "job_model_bindings_user_id_job_id_fkey" FOREIGN KEY ("user_id", "job_id") REFERENCES "analysis_backend"."jobs"("user_id", "id") ON DELETE CASCADE;



ALTER TABLE ONLY "analysis_backend"."jobs"
    ADD CONSTRAINT "jobs_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "analysis_backend"."memory"
    ADD CONSTRAINT "memory_user_id_analysis_id_fkey" FOREIGN KEY ("user_id", "analysis_id") REFERENCES "analysis_backend"."jobs"("user_id", "id") ON DELETE CASCADE;



ALTER TABLE ONLY "analysis_backend"."rate_limits"
    ADD CONSTRAINT "rate_limits_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "jobs"."provider_run_results"
    ADD CONSTRAINT "provider_run_results_provider_id_fkey" FOREIGN KEY ("provider_id") REFERENCES "jobs"."data_providers"("id") ON DELETE RESTRICT;



ALTER TABLE ONLY "jobs"."provider_run_results"
    ADD CONSTRAINT "provider_run_results_refresh_run_id_fkey" FOREIGN KEY ("refresh_run_id") REFERENCES "jobs"."refresh_runs"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "jobs"."refresh_runs"
    ADD CONSTRAINT "refresh_runs_provider_id_fkey" FOREIGN KEY ("provider_id") REFERENCES "jobs"."data_providers"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "notifications"."deliveries"
    ADD CONSTRAINT "deliveries_device_id_fkey" FOREIGN KEY ("device_id") REFERENCES "notifications"."devices"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "notifications"."deliveries"
    ADD CONSTRAINT "deliveries_notification_id_fkey" FOREIGN KEY ("notification_id") REFERENCES "notifications"."outbox"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "notifications"."devices"
    ADD CONSTRAINT "devices_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "notifications"."outbox"
    ADD CONSTRAINT "outbox_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "notifications"."preferences"
    ADD CONSTRAINT "preferences_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "private"."investment_reset_requests"
    ADD CONSTRAINT "investment_reset_requests_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "private"."portfolio_request_keys"
    ADD CONSTRAINT "portfolio_request_keys_portfolio_id_fkey" FOREIGN KEY ("portfolio_id") REFERENCES "public"."portfolios"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."earnings_events"
    ADD CONSTRAINT "earnings_events_instrument_id_fkey" FOREIGN KEY ("instrument_id") REFERENCES "public"."instruments"("id") ON DELETE RESTRICT;



ALTER TABLE ONLY "public"."earnings_events"
    ADD CONSTRAINT "earnings_events_last_refresh_run_id_fkey" FOREIGN KEY ("last_refresh_run_id") REFERENCES "jobs"."refresh_runs"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."earnings_events"
    ADD CONSTRAINT "earnings_events_provider_id_fkey" FOREIGN KEY ("provider_id") REFERENCES "jobs"."data_providers"("id") ON DELETE RESTRICT;



ALTER TABLE ONLY "public"."economic_events"
    ADD CONSTRAINT "economic_events_last_refresh_run_id_fkey" FOREIGN KEY ("last_refresh_run_id") REFERENCES "jobs"."refresh_runs"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."economic_events"
    ADD CONSTRAINT "economic_events_provider_id_fkey" FOREIGN KEY ("provider_id") REFERENCES "jobs"."data_providers"("id") ON DELETE RESTRICT;



ALTER TABLE ONLY "public"."instrument_latest_prices"
    ADD CONSTRAINT "instrument_latest_prices_instrument_id_fkey" FOREIGN KEY ("instrument_id") REFERENCES "public"."instruments"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."kap_member_mappings"
    ADD CONSTRAINT "kap_member_mappings_instrument_id_fkey" FOREIGN KEY ("instrument_id") REFERENCES "public"."instruments"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."mobile_diagnostic_logs"
    ADD CONSTRAINT "mobile_diagnostic_logs_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."portfolio_cash_accounts"
    ADD CONSTRAINT "portfolio_cash_accounts_portfolio_id_fkey" FOREIGN KEY ("portfolio_id") REFERENCES "public"."portfolios"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."portfolio_instruments"
    ADD CONSTRAINT "portfolio_instruments_instrument_id_fkey" FOREIGN KEY ("instrument_id") REFERENCES "public"."instruments"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."portfolio_instruments"
    ADD CONSTRAINT "portfolio_instruments_portfolio_id_fkey" FOREIGN KEY ("portfolio_id") REFERENCES "public"."portfolios"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."portfolio_snapshot_markets"
    ADD CONSTRAINT "portfolio_snapshot_markets_snapshot_id_fkey" FOREIGN KEY ("snapshot_id") REFERENCES "public"."portfolio_snapshots"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."portfolio_snapshot_positions"
    ADD CONSTRAINT "portfolio_snapshot_positions_instrument_id_fkey" FOREIGN KEY ("instrument_id") REFERENCES "public"."instruments"("id") ON DELETE RESTRICT;



ALTER TABLE ONLY "public"."portfolio_snapshot_positions"
    ADD CONSTRAINT "portfolio_snapshot_positions_snapshot_id_fkey" FOREIGN KEY ("snapshot_id") REFERENCES "public"."portfolio_snapshots"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."portfolio_snapshots"
    ADD CONSTRAINT "portfolio_snapshots_portfolio_id_fkey" FOREIGN KEY ("portfolio_id") REFERENCES "public"."portfolios"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."portfolio_transactions"
    ADD CONSTRAINT "portfolio_transactions_instrument_id_fkey" FOREIGN KEY ("instrument_id") REFERENCES "public"."instruments"("id") ON DELETE RESTRICT;



ALTER TABLE ONLY "public"."portfolio_transactions"
    ADD CONSTRAINT "portfolio_transactions_portfolio_id_fkey" FOREIGN KEY ("portfolio_id") REFERENCES "public"."portfolios"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."portfolios"
    ADD CONSTRAINT "portfolios_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."user_watchlist_items"
    ADD CONSTRAINT "user_watchlist_items_instrument_id_fkey" FOREIGN KEY ("instrument_id") REFERENCES "public"."instruments"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."user_watchlist_items"
    ADD CONSTRAINT "user_watchlist_items_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



CREATE POLICY "backend_connections" ON "analysis_backend"."connections" TO "lucrari_analysis_backend" USING (true) WITH CHECK (true);



CREATE POLICY "backend_job_model_bindings" ON "analysis_backend"."job_model_bindings" TO "lucrari_analysis_backend" USING (true) WITH CHECK (true);



CREATE POLICY "backend_jobs" ON "analysis_backend"."jobs" TO "lucrari_analysis_backend" USING (true) WITH CHECK (true);



CREATE POLICY "backend_limits" ON "analysis_backend"."rate_limits" TO "lucrari_analysis_backend" USING (true) WITH CHECK (true);



CREATE POLICY "backend_memory" ON "analysis_backend"."memory" TO "lucrari_analysis_backend" USING (true) WITH CHECK (true);



CREATE POLICY "backend_provider_model_catalog" ON "analysis_backend"."provider_model_catalog" TO "lucrari_analysis_backend" USING (true) WITH CHECK (true);



CREATE POLICY "backend_schema_revision" ON "analysis_backend"."schema_revision" TO "lucrari_analysis_backend" USING (true);



ALTER TABLE "analysis_backend"."connections" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "analysis_backend"."job_model_bindings" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "analysis_backend"."jobs" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "analysis_backend"."memory" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "analysis_backend"."provider_model_catalog" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "analysis_backend"."rate_limits" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "analysis_backend"."schema_revision" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "Allow public read access to data_providers" ON "jobs"."data_providers" FOR SELECT TO "authenticated", "anon" USING (true);



ALTER TABLE "jobs"."data_providers" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "jobs"."job_execution_keys" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "jobs"."lambda_job_leases" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "jobs"."provider_run_results" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "jobs"."refresh_runs" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "notifications"."deliveries" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "notifications"."devices" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "notifications"."event_importance" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "notifications"."outbox" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "notifications"."preferences" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "private"."investment_reset_requests" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "private"."portfolio_request_keys" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "Allow public read access to earnings_events" ON "public"."earnings_events" FOR SELECT TO "authenticated", "anon" USING (true);



CREATE POLICY "Allow public read access to economic_events" ON "public"."economic_events" FOR SELECT TO "authenticated", "anon" USING (true);



CREATE POLICY "Allow public read access to instruments" ON "public"."instruments" FOR SELECT TO "authenticated", "anon" USING (true);



CREATE POLICY "Allow public read access to latest prices" ON "public"."instrument_latest_prices" FOR SELECT TO "authenticated", "anon" USING (true);



CREATE POLICY "Authenticated users read benchmark prices" ON "public"."market_benchmark_daily" FOR SELECT TO "authenticated" USING (true);



CREATE POLICY "Authenticated users read inflation benchmarks" ON "public"."inflation_benchmark_monthly" FOR SELECT TO "authenticated" USING (true);



CREATE POLICY "Users can create own portfolio instruments" ON "public"."portfolio_instruments" FOR INSERT TO "authenticated" WITH CHECK ((EXISTS ( SELECT 1
   FROM "public"."portfolios" "p"
  WHERE (("p"."id" = "portfolio_instruments"."portfolio_id") AND ("p"."user_id" = ( SELECT "auth"."uid"() AS "uid"))))));



CREATE POLICY "Users can create own portfolios" ON "public"."portfolios" FOR INSERT TO "authenticated" WITH CHECK ((( SELECT "auth"."uid"() AS "uid") = "user_id"));



CREATE POLICY "Users can create own watchlist items" ON "public"."user_watchlist_items" FOR INSERT TO "authenticated" WITH CHECK ((( SELECT "auth"."uid"() AS "uid") = "user_id"));



CREATE POLICY "Users can delete own portfolio instruments" ON "public"."portfolio_instruments" FOR DELETE TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."portfolios" "p"
  WHERE (("p"."id" = "portfolio_instruments"."portfolio_id") AND ("p"."user_id" = ( SELECT "auth"."uid"() AS "uid"))))));



CREATE POLICY "Users can delete own portfolios" ON "public"."portfolios" FOR DELETE TO "authenticated" USING ((( SELECT "auth"."uid"() AS "uid") = "user_id"));



CREATE POLICY "Users can delete own watchlist items" ON "public"."user_watchlist_items" FOR DELETE TO "authenticated" USING ((( SELECT "auth"."uid"() AS "uid") = "user_id"));



CREATE POLICY "Users can read own portfolio cash accounts" ON "public"."portfolio_cash_accounts" FOR SELECT TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."portfolios" "p"
  WHERE (("p"."id" = "portfolio_cash_accounts"."portfolio_id") AND ("p"."user_id" = ( SELECT "auth"."uid"() AS "uid"))))));



CREATE POLICY "Users can read own portfolio instruments" ON "public"."portfolio_instruments" FOR SELECT TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."portfolios" "p"
  WHERE (("p"."id" = "portfolio_instruments"."portfolio_id") AND ("p"."user_id" = ( SELECT "auth"."uid"() AS "uid"))))));



CREATE POLICY "Users can read own portfolio snapshots" ON "public"."portfolio_snapshots" FOR SELECT TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."portfolios" "p"
  WHERE (("p"."id" = "portfolio_snapshots"."portfolio_id") AND ("p"."user_id" = ( SELECT "auth"."uid"() AS "uid"))))));



CREATE POLICY "Users can read own portfolio transactions" ON "public"."portfolio_transactions" FOR SELECT TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."portfolios" "p"
  WHERE (("p"."id" = "portfolio_transactions"."portfolio_id") AND ("p"."user_id" = ( SELECT "auth"."uid"() AS "uid"))))));



CREATE POLICY "Users can read own portfolios" ON "public"."portfolios" FOR SELECT TO "authenticated" USING ((( SELECT "auth"."uid"() AS "uid") = "user_id"));



CREATE POLICY "Users can read own snapshot positions" ON "public"."portfolio_snapshot_positions" FOR SELECT TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM ("public"."portfolio_snapshots" "ps"
     JOIN "public"."portfolios" "p" ON (("p"."id" = "ps"."portfolio_id")))
  WHERE (("ps"."id" = "portfolio_snapshot_positions"."snapshot_id") AND ("p"."user_id" = ( SELECT "auth"."uid"() AS "uid"))))));



CREATE POLICY "Users can read own watchlist items" ON "public"."user_watchlist_items" FOR SELECT TO "authenticated" USING ((( SELECT "auth"."uid"() AS "uid") = "user_id"));



CREATE POLICY "Users can update own portfolio instruments" ON "public"."portfolio_instruments" FOR UPDATE TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."portfolios" "p"
  WHERE (("p"."id" = "portfolio_instruments"."portfolio_id") AND ("p"."user_id" = ( SELECT "auth"."uid"() AS "uid")))))) WITH CHECK ((EXISTS ( SELECT 1
   FROM "public"."portfolios" "p"
  WHERE (("p"."id" = "portfolio_instruments"."portfolio_id") AND ("p"."user_id" = ( SELECT "auth"."uid"() AS "uid"))))));



CREATE POLICY "Users can update own portfolios" ON "public"."portfolios" FOR UPDATE TO "authenticated" USING ((( SELECT "auth"."uid"() AS "uid") = "user_id")) WITH CHECK ((( SELECT "auth"."uid"() AS "uid") = "user_id"));



CREATE POLICY "Users read own snapshot markets" ON "public"."portfolio_snapshot_markets" FOR SELECT TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM ("public"."portfolio_snapshots" "s"
     JOIN "public"."portfolios" "p" ON (("p"."id" = "s"."portfolio_id")))
  WHERE (("s"."id" = "portfolio_snapshot_markets"."snapshot_id") AND ("p"."user_id" = ( SELECT "auth"."uid"() AS "uid"))))));



CREATE POLICY "analysis_backend_read_us_catalog" ON "public"."instruments" FOR SELECT TO "lucrari_analysis_backend" USING ((("market" = 'NASDAQ100'::"text") AND ("asset_type" = 'stock'::"text")));



ALTER TABLE "public"."earnings_events" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."economic_events" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."inflation_benchmark_monthly" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."instrument_latest_prices" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."instruments" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."kap_member_mappings" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."market_benchmark_daily" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."mobile_diagnostic_logs" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."portfolio_cash_accounts" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."portfolio_instruments" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."portfolio_snapshot_markets" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."portfolio_snapshot_positions" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."portfolio_snapshots" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."portfolio_transactions" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."portfolios" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."user_watchlist_items" ENABLE ROW LEVEL SECURITY;




ALTER PUBLICATION "supabase_realtime" OWNER TO "postgres";


GRANT USAGE ON SCHEMA "analysis_backend" TO "lucrari_analysis_backend";






GRANT USAGE ON SCHEMA "jobs" TO "service_role";






GRANT USAGE ON SCHEMA "private" TO "service_role";



GRANT USAGE ON SCHEMA "public" TO "postgres";
GRANT USAGE ON SCHEMA "public" TO "anon";
GRANT USAGE ON SCHEMA "public" TO "authenticated";
GRANT USAGE ON SCHEMA "public" TO "service_role";
GRANT USAGE ON SCHEMA "public" TO "lucrari_analysis_backend";



REVOKE ALL ON FUNCTION "analysis_backend"."check_job_bindings"() FROM PUBLIC;
GRANT ALL ON FUNCTION "analysis_backend"."check_job_bindings"() TO "lucrari_analysis_backend";



REVOKE ALL ON FUNCTION "analysis_backend"."immutable_binding"() FROM PUBLIC;
GRANT ALL ON FUNCTION "analysis_backend"."immutable_binding"() TO "lucrari_analysis_backend";



REVOKE ALL ON FUNCTION "analysis_backend"."immutable_connection_identity"() FROM PUBLIC;
GRANT ALL ON FUNCTION "analysis_backend"."immutable_connection_identity"() TO "lucrari_analysis_backend";



REVOKE ALL ON FUNCTION "analysis_backend"."immutable_job_configuration"() FROM PUBLIC;
GRANT ALL ON FUNCTION "analysis_backend"."immutable_job_configuration"() TO "lucrari_analysis_backend";

















































































































































































REVOKE ALL ON FUNCTION "notifications"."earnings_source_fresh"("p_day" "date", "p_now" timestamp with time zone) FROM PUBLIC;



REVOKE ALL ON FUNCTION "notifications"."kind_enabled"("p_user" "uuid", "p_kind" "text") FROM PUBLIC;



REVOKE ALL ON FUNCTION "notifications"."notice_eligible"("p_id" "uuid", "p_now" timestamp with time zone) FROM PUBLIC;



REVOKE ALL ON FUNCTION "private"."build_portfolio_snapshot"("p_portfolio_id" "uuid", "p_snapshot_date" "date") FROM PUBLIC;



REVOKE ALL ON FUNCTION "private"."capture_portfolio_chart_snapshots"() FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."capture_portfolio_chart_snapshots"() TO "service_role";



REVOKE ALL ON FUNCTION "private"."capture_transaction_usd_try_rate"() FROM PUBLIC;



REVOKE ALL ON FUNCTION "private"."claim_portfolio_request"("p_portfolio_id" "uuid", "p_client_request_id" "uuid", "p_action" "text", "p_payload" "jsonb") FROM PUBLIC;



REVOKE ALL ON FUNCTION "private"."complete_portfolio_request"("p_portfolio_id" "uuid", "p_client_request_id" "uuid", "p_resource_id" "uuid") FROM PUBLIC;



REVOKE ALL ON FUNCTION "private"."get_portfolio_currency_cost_at"("p_portfolio_id" "uuid", "p_instrument_id" "uuid", "p_cutoff" timestamp with time zone) FROM PUBLIC;



REVOKE ALL ON FUNCTION "private"."get_portfolio_position_summary"("p_portfolio_id" "uuid", "p_instrument_id" "uuid") FROM PUBLIC;



REVOKE ALL ON FUNCTION "private"."get_portfolio_position_summary_at"("p_portfolio_id" "uuid", "p_instrument_id" "uuid", "p_cutoff" timestamp with time zone) FROM PUBLIC;



REVOKE ALL ON FUNCTION "private"."resolve_daily_portfolio_snapshot"("p_portfolio_id" "uuid", "p_snapshot_date" "date") FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."resolve_daily_portfolio_snapshot"("p_portfolio_id" "uuid", "p_snapshot_date" "date") TO "service_role";



REVOKE ALL ON FUNCTION "public"."get_mobile_system_health"() FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."get_mobile_system_health"() TO "authenticated";



REVOKE ALL ON FUNCTION "public"."get_my_portfolio_activity"("p_portfolio_id" "uuid", "p_limit" integer, "p_filter" "text", "p_search" "text", "p_before_occurred_at" timestamp with time zone, "p_before_created_at" timestamp with time zone, "p_before_source_kind" "text", "p_before_activity_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."get_my_portfolio_activity"("p_portfolio_id" "uuid", "p_limit" integer, "p_filter" "text", "p_search" "text", "p_before_occurred_at" timestamp with time zone, "p_before_created_at" timestamp with time zone, "p_before_source_kind" "text", "p_before_activity_id" "uuid") TO "authenticated";



REVOKE ALL ON FUNCTION "public"."get_my_watchlist"("p_limit" integer, "p_offset" integer) FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."get_my_watchlist"("p_limit" integer, "p_offset" integer) TO "authenticated";



REVOKE ALL ON FUNCTION "public"."get_notification_preferences"() FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."get_notification_preferences"() TO "authenticated";



REVOKE ALL ON FUNCTION "public"."get_notification_preferences_v2"() FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."get_notification_preferences_v2"() TO "authenticated";



REVOKE ALL ON FUNCTION "public"."get_portfolio_cash"("p_portfolio_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."get_portfolio_cash"("p_portfolio_id" "uuid") TO "authenticated";



REVOKE ALL ON FUNCTION "public"."get_portfolio_chart"("p_portfolio_id" "uuid", "p_range" "text", "p_market" "text", "p_currency" "text", "p_metric" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."get_portfolio_chart"("p_portfolio_id" "uuid", "p_range" "text", "p_market" "text", "p_currency" "text", "p_metric" "text") TO "authenticated";



REVOKE ALL ON FUNCTION "public"."get_portfolio_positions"("p_portfolio_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."get_portfolio_positions"("p_portfolio_id" "uuid") TO "authenticated";



REVOKE ALL ON FUNCTION "public"."get_portfolio_realized_pnl"("p_portfolio_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."get_portfolio_realized_pnl"("p_portfolio_id" "uuid") TO "authenticated";



REVOKE ALL ON FUNCTION "public"."notification_worker_claim"("p_now" timestamp with time zone, "p_project_id" "uuid", "p_environment" "text", "p_receipts" boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."notification_worker_claim"("p_now" timestamp with time zone, "p_project_id" "uuid", "p_environment" "text", "p_receipts" boolean) TO "service_role";



REVOKE ALL ON FUNCTION "public"."notification_worker_due"("p_now" timestamp with time zone, "p_project_id" "uuid", "p_environment" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."notification_worker_due"("p_now" timestamp with time zone, "p_project_id" "uuid", "p_environment" "text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."notification_worker_finish"("p_delivery_id" "uuid", "p_lease_token" "uuid", "p_now" timestamp with time zone, "p_status" "text", "p_error_code" "text", "p_ticket_id" "text", "p_device_id" "uuid", "p_device_version" timestamp with time zone, "p_disable_device" boolean, "p_attempts" integer) FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."notification_worker_finish"("p_delivery_id" "uuid", "p_lease_token" "uuid", "p_now" timestamp with time zone, "p_status" "text", "p_error_code" "text", "p_ticket_id" "text", "p_device_id" "uuid", "p_device_version" timestamp with time zone, "p_disable_device" boolean, "p_attempts" integer) TO "service_role";



REVOKE ALL ON FUNCTION "public"."notification_worker_finish_tracking"("p_run_id" "uuid", "p_finished_at" timestamp with time zone, "p_status" "text", "p_metrics" "jsonb", "p_error" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."notification_worker_finish_tracking"("p_run_id" "uuid", "p_finished_at" timestamp with time zone, "p_status" "text", "p_metrics" "jsonb", "p_error" "text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."notification_worker_persist"("p_user_id" "uuid", "p_now" timestamp with time zone, "p_project_id" "uuid", "p_environment" "text", "p_items" "jsonb") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."notification_worker_persist"("p_user_id" "uuid", "p_now" timestamp with time zone, "p_project_id" "uuid", "p_environment" "text", "p_items" "jsonb") TO "service_role";



REVOKE ALL ON FUNCTION "public"."notification_worker_prepare"("p_now" timestamp with time zone, "p_project_id" "uuid", "p_environment" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."notification_worker_prepare"("p_now" timestamp with time zone, "p_project_id" "uuid", "p_environment" "text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."notification_worker_start_tracking"("p_started_at" timestamp with time zone, "p_prepared_count" integer) FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."notification_worker_start_tracking"("p_started_at" timestamp with time zone, "p_prepared_count" integer) TO "service_role";



REVOKE ALL ON FUNCTION "public"."prune_mobile_diagnostics"() FROM PUBLIC;



REVOKE ALL ON FUNCTION "public"."record_portfolio_transaction"("p_portfolio_id" "uuid", "p_instrument_id" "uuid", "p_transaction_type" "text", "p_quantity" numeric, "p_unit_price" numeric, "p_transaction_currency" "text", "p_transaction_at" timestamp with time zone, "p_client_request_id" "uuid", "p_notes" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."record_portfolio_transaction"("p_portfolio_id" "uuid", "p_instrument_id" "uuid", "p_transaction_type" "text", "p_quantity" numeric, "p_unit_price" numeric, "p_transaction_currency" "text", "p_transaction_at" timestamp with time zone, "p_client_request_id" "uuid", "p_notes" "text") TO "authenticated";



REVOKE ALL ON FUNCTION "public"."refresh_portfolio_chart"("p_portfolio_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."refresh_portfolio_chart"("p_portfolio_id" "uuid") TO "authenticated";



REVOKE ALL ON FUNCTION "public"."register_push_device"("p_installation_id" "uuid", "p_project_id" "uuid", "p_environment" "text", "p_token" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."register_push_device"("p_installation_id" "uuid", "p_project_id" "uuid", "p_environment" "text", "p_token" "text") TO "authenticated";



REVOKE ALL ON FUNCTION "public"."reset_my_investments"("p_client_request_id" "uuid", "p_confirmation" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."reset_my_investments"("p_client_request_id" "uuid", "p_confirmation" "text") TO "authenticated";



REVOKE ALL ON FUNCTION "public"."reverse_portfolio_transaction"("p_transaction_id" "uuid", "p_client_request_id" "uuid", "p_reason" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."reverse_portfolio_transaction"("p_transaction_id" "uuid", "p_client_request_id" "uuid", "p_reason" "text") TO "authenticated";



REVOKE ALL ON FUNCTION "public"."set_my_watchlist_item"("p_instrument_id" "uuid", "p_is_watched" boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."set_my_watchlist_item"("p_instrument_id" "uuid", "p_is_watched" boolean) TO "authenticated";



REVOKE ALL ON FUNCTION "public"."set_notification_preferences"("p_timezone" "text", "p_earnings_morning" boolean, "p_macro_morning" boolean, "p_earnings_midday" boolean, "p_daily_portfolio" boolean, "p_countries" "text"[], "p_min_importance" integer) FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."set_notification_preferences"("p_timezone" "text", "p_earnings_morning" boolean, "p_macro_morning" boolean, "p_earnings_midday" boolean, "p_daily_portfolio" boolean, "p_countries" "text"[], "p_min_importance" integer) TO "authenticated";



REVOKE ALL ON FUNCTION "public"."set_notification_preferences_v2"("p_timezone" "text", "p_earnings_morning" boolean, "p_earnings_midday" boolean, "p_daily_portfolio" boolean, "p_watchlist_earnings" boolean, "p_economic_reminders" boolean, "p_earnings_today" boolean, "p_earnings_tomorrow" boolean, "p_countries" "text"[], "p_min_importance" integer) FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."set_notification_preferences_v2"("p_timezone" "text", "p_earnings_morning" boolean, "p_earnings_midday" boolean, "p_daily_portfolio" boolean, "p_watchlist_earnings" boolean, "p_economic_reminders" boolean, "p_earnings_today" boolean, "p_earnings_tomorrow" boolean, "p_countries" "text"[], "p_min_importance" integer) TO "authenticated";



REVOKE ALL ON FUNCTION "public"."set_portfolio_cash"("p_portfolio_id" "uuid", "p_try_balance" numeric, "p_usd_balance" numeric) FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."set_portfolio_cash"("p_portfolio_id" "uuid", "p_try_balance" numeric, "p_usd_balance" numeric) TO "authenticated";



REVOKE ALL ON FUNCTION "public"."submit_mobile_diagnostics"("p_entries" "jsonb", "p_expected_user" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."submit_mobile_diagnostics"("p_entries" "jsonb", "p_expected_user" "uuid") TO "authenticated";



REVOKE ALL ON FUNCTION "public"."unregister_push_device"("p_device_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."unregister_push_device"("p_device_id" "uuid") TO "authenticated";












GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "analysis_backend"."connections" TO "lucrari_analysis_backend";



GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "analysis_backend"."job_model_bindings" TO "lucrari_analysis_backend";



GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "analysis_backend"."jobs" TO "lucrari_analysis_backend";



GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "analysis_backend"."memory" TO "lucrari_analysis_backend";



GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "analysis_backend"."provider_model_catalog" TO "lucrari_analysis_backend";



GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "analysis_backend"."rate_limits" TO "lucrari_analysis_backend";



GRANT SELECT ON TABLE "analysis_backend"."schema_revision" TO "lucrari_analysis_backend";















GRANT ALL ON TABLE "jobs"."data_providers" TO "service_role";



GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "jobs"."job_execution_keys" TO "service_role";



GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE "jobs"."lambda_job_leases" TO "service_role";



GRANT ALL ON TABLE "jobs"."provider_run_results" TO "service_role";



GRANT ALL ON TABLE "jobs"."refresh_runs" TO "service_role";



GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."earnings_events" TO "anon";
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."earnings_events" TO "authenticated";
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."earnings_events" TO "service_role";



GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."economic_events" TO "anon";
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."economic_events" TO "authenticated";
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."economic_events" TO "service_role";



GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."inflation_benchmark_monthly" TO "service_role";
GRANT SELECT ON TABLE "public"."inflation_benchmark_monthly" TO "authenticated";



GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."instrument_latest_prices" TO "anon";
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."instrument_latest_prices" TO "authenticated";
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."instrument_latest_prices" TO "service_role";



GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."instruments" TO "anon";
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."instruments" TO "authenticated";
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."instruments" TO "service_role";
GRANT SELECT ON TABLE "public"."instruments" TO "lucrari_analysis_backend";



GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."kap_member_mappings" TO "service_role";



GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."market_benchmark_daily" TO "service_role";
GRANT SELECT ON TABLE "public"."market_benchmark_daily" TO "authenticated";



GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."mobile_diagnostic_logs" TO "service_role";



GRANT UPDATE ON SEQUENCE "public"."mobile_diagnostic_logs_id_seq" TO "anon";
GRANT UPDATE ON SEQUENCE "public"."mobile_diagnostic_logs_id_seq" TO "authenticated";
GRANT UPDATE ON SEQUENCE "public"."mobile_diagnostic_logs_id_seq" TO "service_role";



GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."portfolio_cash_accounts" TO "service_role";
GRANT SELECT ON TABLE "public"."portfolio_cash_accounts" TO "authenticated";



GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."portfolio_instruments" TO "anon";
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."portfolio_instruments" TO "authenticated";
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."portfolio_instruments" TO "service_role";



GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."portfolio_snapshot_markets" TO "service_role";
GRANT SELECT ON TABLE "public"."portfolio_snapshot_markets" TO "authenticated";



GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."portfolio_snapshot_positions" TO "service_role";
GRANT SELECT ON TABLE "public"."portfolio_snapshot_positions" TO "authenticated";



GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."portfolio_snapshots" TO "service_role";
GRANT SELECT ON TABLE "public"."portfolio_snapshots" TO "authenticated";



GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."portfolio_transactions" TO "service_role";
GRANT SELECT ON TABLE "public"."portfolio_transactions" TO "authenticated";



GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."portfolios" TO "anon";
GRANT SELECT,REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."portfolios" TO "authenticated";
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."portfolios" TO "service_role";



GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."user_watchlist_items" TO "service_role";









ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT UPDATE ON SEQUENCES TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT UPDATE ON SEQUENCES TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT UPDATE ON SEQUENCES TO "service_role";






ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS TO "postgres";






ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLES TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLES TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLES TO "service_role";
































--
-- Dumped schema changes for auth and storage
--

CREATE POLICY "analysis_backend_report_metadata" ON "storage"."objects" FOR SELECT TO "lucrari_analysis_backend" USING (("bucket_id" = 'analysis-reports'::"text"));



CREATE POLICY "analysis_backend_report_metadata_limit" ON "storage"."objects" AS RESTRICTIVE FOR SELECT TO "lucrari_analysis_backend" USING (("bucket_id" = 'analysis-reports'::"text"));



SET SESSION AUTHORIZATION "postgres";
GRANT USAGE ON SCHEMA "storage" TO "lucrari_analysis_backend";
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION "postgres";
GRANT SELECT ON TABLE "storage"."objects" TO "lucrari_analysis_backend";
RESET SESSION AUTHORIZATION;

-- Configuration rows and schedules are not included in schema-only dumps.
INSERT INTO analysis_backend.schema_revision VALUES (true, 2);
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('analysis-reports', 'analysis-reports', false, 2097152, array['application/json'])
ON CONFLICT (id) DO NOTHING;
DO $$ BEGIN IF EXISTS (SELECT 1 FROM storage.buckets WHERE id='analysis-reports' AND public) THEN RAISE EXCEPTION 'analysis_reports_bucket_must_be_private'; END IF; END $$;
INSERT INTO notifications.event_importance VALUES
 ('TR_CPI',3),('TR_GDP',3),('TR_POLICY_RATE',3),('TR_INFLATION_REPORT',2),
 ('US_CPI',3),('US_NFP',3),('US_FOMC',3),('US_GDP',3),('US_PCE',3),('US_PPI',2),
 ('TR_LABOR',2),('TR_INDUSTRIAL_PRODUCTION',2),('US_JOLTS',2),
 ('US_ECI',2),('US_RETAIL_SALES',2),('US_DURABLE_GOODS',2),('US_HOUSING_STARTS',2),
 ('US_FOMC_MINUTES',2),('US_INDUSTRIAL_PRODUCTION',2)
ON CONFLICT (event_code) DO UPDATE SET importance=excluded.importance;
INSERT INTO jobs.data_providers (code,name,provider_type,official_source,base_url,is_active) VALUES
 ('BINANCE','Binance Public Market Data API','market',true,'https://data-api.binance.vision',true),
 ('CENSUS','U.S. Census Bureau Economic Indicators','economic',true,'https://www.census.gov',true)
ON CONFLICT (code) DO NOTHING;
INSERT INTO public.instruments (market,symbol,company_name,is_active,asset_type,currency)
VALUES ('FX','USDTRY','ABD Doları / Türk Lirası',true,'fx','TRY')
ON CONFLICT (market,symbol) DO UPDATE SET company_name=excluded.company_name,is_active=excluded.is_active,asset_type=excluded.asset_type,currency=excluded.currency;
SELECT cron.schedule('lucrari-portfolio-chart-snapshots','55 * * * *','select private.capture_portfolio_chart_snapshots();');
SELECT cron.schedule('lucrari-diagnostics-weekly-cleanup','0 0 * * 0','select public.prune_mobile_diagnostics()');
do $schedule$
declare
    v_job_id bigint;
    v_command text;
begin
    if pg_catalog.to_regprocedure('cron.schedule(text,text,text)') is null
       or pg_catalog.to_regprocedure('cron.alter_job(bigint,text,text,text,text,boolean)') is null
       or pg_catalog.to_regprocedure('net.http_post(text,jsonb,jsonb,jsonb,integer)') is null
    then
        raise exception using errcode = '55000',
            message = 'notification_worker_cron_extensions_required';
    end if;

    v_command := $command$
        select net.http_post(
            url := (
                select decrypted_secret
                  from vault.decrypted_secrets
                 where name = 'push_worker_project_url'
            ) || '/functions/v1/push-notifications-worker',
            headers := pg_catalog.jsonb_build_object(
                'Content-Type', 'application/json',
                'apikey', (
                    select decrypted_secret
                      from vault.decrypted_secrets
                     where name = 'push_worker_publishable_key'
                ),
                'x-worker-secret', (
                    select decrypted_secret
                      from vault.decrypted_secrets
                     where name = 'push_worker_secret'
                )
            ),
            body := pg_catalog.jsonb_build_object('triggered_by', 'supabase_cron'),
            timeout_milliseconds := 120000
        ) as request_id;
    $command$;

    select jobid into v_job_id
      from cron.job
     where jobname = 'finbot-push-notifications-worker';

    if v_job_id is null then
        v_job_id := cron.schedule(
            'finbot-push-notifications-worker',
            '*/5 * * * *',
            v_command
        );
    else
        perform cron.alter_job(
            job_id := v_job_id,
            schedule := '*/5 * * * *',
            command := v_command,
            active := false
        );
    end if;

    perform cron.alter_job(job_id := v_job_id, active := false);
end;
$schedule$;
-- Match the current production service role permissions for public RPCs.
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO service_role;

-- Restore the restricted table ACLs from the original migration history.
REVOKE REFERENCES, TRIGGER, TRUNCATE, MAINTAIN ON TABLE
  public.inflation_benchmark_monthly, public.kap_member_mappings,
  public.market_benchmark_daily, public.mobile_diagnostic_logs,
  public.portfolio_cash_accounts, public.portfolio_snapshot_markets,
  public.portfolio_snapshot_positions, public.portfolio_snapshots,
  public.portfolio_transactions, public.user_watchlist_items
FROM anon, authenticated;
