# Operasyon ve geliştirme

## Yapılandırma

Job ayarları `app/core/config.py`, ilgili CLI ve Lambda handler'larında tanımlıdır. Üretim bağlantısı Supabase transaction pooler üzerinden `SUPABASE_DATABASE_URL` ile sağlanır. E-posta bildirimleri için `EMAIL_USER`, `EMAIL_APP_PASSWORD` ve `EMAIL_TO` kullanılır. SMTP host ve port için yapılandırma desteklenir. TÜİK erişimi `TUIK_API_KEY`, opsiyonel seri seçimi `TUIK_CPI_SERIES_KEY` ile yapılır. Push worker değişkenleri [bildirim belgesindedir](push-notifications.md).

Kimlik bilgilerini yalnız yetkili secret ve ortam değişkeni depolarında tutun. Bunları kaynak koduna, belgelere, test fixture'larına veya loglara koymayın. Canlı ve yerel ortam yapılandırmalarını doğrulayın.

## Takip ve bildirim

`TrackedJobRunner`, `JobRunSpecification` ve ilgili adapter job sonuçlarını `jobs.refresh_runs` tablosuna yazar. Sağlayıcı bazlı takip kullanılan işlerde `jobs.provider_run_results` kullanılır. Çalışma durumu, operasyon türü, kapsam, metrikler ve güvenli hata bilgileri kayıt altındadır. Partial veya failed durumlarında job politikasına göre e-posta gönderilir.

Lambda ortak handler'ı zamanlanmış çağrının `schedule_arn` ve `scheduled_time` alanlarını kullanır. Manuel canlı çağrı UUID `request_id` ister. Çalışma kilidi ve idempotency anahtarı eş zamanlı ve tekrarlanan çağrıların yönetiminde kullanılır. Scheduler teslim retry ayarları ile uygulamanın sağlayıcı retry politikası ayrı mekanizmalardır.

`public.get_mobile_system_health()` job sağlık özetini yetkili kullanıcıya sunar. Katalog ve istemci sözleşmesi SQL fonksiyonu ve `supabase/tests/mobile_health_rpc_test.sql` ile doğrulanır.

## Yerel test

```bash
python -m pip install -r requirements/dev.txt
python -m ruff check .
python -m pytest -q
```

`tests/integration` içindeki PostgreSQL testleri izole geçici sunucu gerektirir. Memory Evaluation için:

```bash
RUN_MEMORY_POSTGRES=1 python -m pytest --allow-hosts=127.0.0.1 -q tests/integration/test_memory_evaluation_postgres.py
```

`TEST_PG_BIN` PostgreSQL araç dizinini seçebilir. `scripts/test_db_integration.sh`, yerel Supabase ve SQL entegrasyon paketini çalıştırır. CI iş akışı `.github/workflows/ci.yml` içinde lint, kapsam, veritabanı ve snapshot testlerini tanımlar. Başarılı mock testleri gerçek PostgreSQL veya sağlayıcı erişimini tek başına doğrulamaz.

## Lambda paketleme

```bash
python scripts/build_lambda_package.py memory-evaluation
unzip -t finbot-memory-evaluation-lambda.zip
```

Paketleme aracı `requirements/jobs/` altındaki sabitlenmiş bağımlılıkları ve `app` kaynaklarını Python 3.12 x86_64 Lambda için birleştirir. Diğer anahtarlar `scripts/build_lambda_package.py` içinde listelenir. Paket, ortam değişkenleri, çalışma rolü, handler, zamanlayıcı ve veritabanı şeması birlikte doğrulanmalıdır. Migration durumu için Supabase CLI dry-run veya yetkili migration geçmişi kullanılır.
