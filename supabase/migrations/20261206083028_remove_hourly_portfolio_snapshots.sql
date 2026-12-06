SELECT cron.unschedule(jobid) FROM cron.job WHERE jobname = 'lucrari-portfolio-chart-snapshots';
DROP FUNCTION IF EXISTS private.capture_portfolio_chart_snapshots();
