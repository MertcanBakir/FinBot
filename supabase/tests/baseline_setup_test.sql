-- Required application setup that schema-only migration squash does not preserve.
begin;
do $$
begin
 if not exists(select 1 from pg_roles where rolname='lucrari_analysis_backend' and not rolcanlogin and not rolbypassrls and not rolsuper) then
   raise exception 'analysis backend role missing or unsafe';
 end if;
 if not exists(select 1 from analysis_backend.schema_revision where singleton and revision=2) then
   raise exception 'analysis backend revision missing';
 end if;
 if not exists(select 1 from storage.buckets where id='analysis-reports' and not public and file_size_limit=2097152 and allowed_mime_types=array['application/json']) then
   raise exception 'private analysis reports bucket missing';
 end if;
 if (select count(*) from notifications.event_importance where event_code in ('TR_CPI','US_FOMC','US_RETAIL_SALES','US_INDUSTRIAL_PRODUCTION')) <> 4 then
   raise exception 'notification event importance missing';
 end if;
 if not exists(select 1 from jobs.data_providers where code='CENSUS') or not exists(select 1 from jobs.data_providers where code='BINANCE') then
   raise exception 'required providers missing';
 end if;
 if not exists(select 1 from public.instruments where market='FX' and symbol='USDTRY' and currency='TRY' and is_active) then
   raise exception 'USDTRY instrument missing';
 end if;
 if exists(select 1 from cron.job where jobname='lucrari-portfolio-chart-snapshots') then
   raise exception 'hourly portfolio chart cron job still exists';
 end if;
 if to_regprocedure('private.build_daily_portfolio_snapshot(uuid,date)') is null then
   raise exception 'daily portfolio snapshot builder missing';
 end if;
 if not exists(select 1 from cron.job where jobname='lucrari-diagnostics-weekly-cleanup' and schedule='0 0 * * 0' and active) then
   raise exception 'diagnostics cron job missing';
 end if;
 if not exists(select 1 from cron.job where jobname='finbot-push-notifications-worker' and schedule='*/5 * * * *' and not active) then
   raise exception 'push worker cron job missing or enabled by default';
 end if;
end $$;
rollback;
