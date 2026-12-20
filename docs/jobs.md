# Job envanteri ve zamanlama

AWS EventBridge Scheduler ve Supabase Cron durumları canlı yapılandırmadan doğrulandı. GitHub Actions zamanları repodaki workflow tanımlarından alınmıştır. Cron zamanları ilgili satırdaki saat dilimindedir. Çalışma sonucu ve güncellik `jobs.refresh_runs` üzerinden izlenir.

| İş | Giriş noktası | Çalışma ortamı | Zamanlama |
| --- | --- | --- | --- |
| BIST fiyatları | `app.jobs.bist_latest_prices_job` | AWS Lambda | Hafta içi 11.00–18.00 saat başı, İstanbul |
| ABD hisse fiyatları | `app.jobs.nasdaq_latest_prices_job` | AWS Lambda | Hafta içi 10.15–16.15 saat başı, New York |
| Kripto fiyatları | `app.jobs.binance_crypto_latest_prices_job` | AWS Lambda | Her saat başı, İstanbul |
| TEFAS fiyatları | `app.jobs.tefas_latest_prices_job` | AWS Lambda | Hafta içi 21.00, İstanbul |
| USD/TRY | `app.jobs.fx_latest_price_job` | AWS Lambda | Hafta içi 10.00–17.00 saat başı, İstanbul |
| Portföy snapshot | `app.jobs.portfolio_snapshots_job` | AWS Lambda | Her gün 00.30, İstanbul |
| Analiz performansı | `app.jobs.memory_evaluation_job` | AWS Lambda | Her gün 01.00, İstanbul |
| Ekonomik takvim | `app.jobs.economic_calendar_refresh_job` | GitHub Actions | Her gün 04.30 UTC |
| Bilanço takvimi | `app.jobs.earnings_refresh_job` | GitHub Actions | Her gün 05.00 UTC |
| Enflasyon kıyaslama | `app.jobs.inflation_benchmark_job` | GitHub Actions | Her gün 16.30 UTC |
| Push worker | `supabase/functions/push-notifications-worker` | Supabase Cron ve Edge | Beş dakikada bir |
| Tanılama temizliği | `public.prune_mobile_diagnostics()` | Supabase Cron | Pazar 00.00 UTC |

Lambda isimleri sırasıyla `finbot-bist-prices`, `finbot-nasdaq-prices`, `finbot-crypto-prices`, `finbot-tefas-prices`, `finbot-fx-prices`, `finbot-portfolio-snapshots` ve `finbot-memory-evaluation` şeklindedir. Lambda'ların handler'ları `app/lambda_handlers` altındadır. EventBridge zamanlayıcıları, Lambda'ya `finbot.scheduler` kaynağıyla zamanlayıcı ARN'sini ve planlanan zamanı iletir.

Zamanlayıcıyla çalışması bir piyasanın açık olduğu anlamına gelmez. BIST ve ABD fiyat akışları seans ve tatil kontrollerini ayrıca uygular. Manuel çalıştırmaların parametrelerini ilgili job'ın `--help` çıktısından kontrol edin. `app.jobs.database_health_check` veritabanı bağlantı kontrolü, `app.jobs.official_ir_smoke_job` resmî yatırımcı ilişkileri kaynakları için tanılama aracıdır.

Job durumları, partial davranışı ve işlem anahtarları için [operasyon belgesine](operations.md) bakın.
