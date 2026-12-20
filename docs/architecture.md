# Mimari ve veri modeli

FinBot, harici kaynaklardan finansal veri alır, doğrular ve Supabase PostgreSQL'e yazar. Lucrari kullanıcıya ait portföy ve bildirim işlemlerine yetkilendirilmiş Supabase RPC'leri üzerinden erişir. FinBotAgents analiz raporlarını özel `analysis_backend` şemasına yazar. Memory Evaluation Job, bu raporların vade sonu sonuçlarını aynı veritabanında hesaplar.

```mermaid
flowchart TD
    A[Finansal veri kaynakları] --> B[FinBot jobları]
    B --> C[Supabase PostgreSQL]
    D[FinBotAgents] --> C
    C --> E[Lucrari]
    C --> F[Push bildirim işleyicisi]
```

## Kod yapısı

| Dizin | Sorumluluk |
| --- | --- |
| `app/providers` | Harici sağlayıcılarla iletişim |
| `app/services` | İş kuralları, hesaplama ve doğrulama |
| `app/repositories` | Veritabanı sorguları ve transaction sınırları |
| `app/jobs` | Manuel ve zamanlanmış iş girişleri |
| `app/lambda_handlers` | AWS Lambda girişleri ve ortak çalışma kilidi |
| `app/api` | FastAPI okuma uçları |
| `supabase/migrations` | PostgreSQL şeması, RPC, yetki ve indeks değişiklikleri |
| `supabase/functions` | Supabase Edge Function kaynakları |
| `tests` | Birim, entegrasyon ve sözleşme testleri |

## Veri alanları

`public.instruments` enstrüman kataloğudur. `public.instrument_latest_prices` son fiyatları, `public.market_benchmark_daily` belirli günlük kıyaslama serilerini tutar. `public.economic_events` ve `public.earnings_events` takvim durumudur. Portföy tabloları işlem, nakit, pozisyon ve snapshot bilgilerini içerir. `public.inflation_benchmark_monthly` aylık enflasyon endekslerini tutar.

`jobs.refresh_runs` merkezi job takibidir. `jobs.provider_run_results` sağlayıcı seviyesinde sonuçları barındırır. Lambda tekrar kontrolünde `jobs.lambda_job_leases` ve `jobs.job_execution_keys` kullanılır.

`analysis_backend.memory` analiz ve değerlendirme durumunu, `analysis_backend.trader_evaluations` Trader planını ve değerlendirmesini, `analysis_backend.analysis_stats` analiz üretim metriklerini tutar. `notifications` şeması cihaz, tercih, outbox ve teslimat kayıtlarını içerir.

## Güvenlik

Kullanıcıya ait verilere erişimde Supabase kimliği, RPC yetkileri, sahiplik ve RLS kuralları uygulanır. Özel şemalara mobil istemcinin doğrudan yazma yetkisi yoktur. Job bağlantıları ve servis anahtarları yalnız sunucu tarafında tutulur. Bağlantı dizeleri, kimlik bilgileri, tam raporlar ve kullanıcı kimlikleri log veya bildirim içeriğine yazılmamalıdır.
