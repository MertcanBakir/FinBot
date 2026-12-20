# Analiz performansı değerlendirmesi

Memory Evaluation Job, FinBotAgents tarafından `analysis_backend.memory` tablosuna yazılan uygun analiz raporlarını vade sonunda değerlendirir. Research görüşü ve Trader planı ayrı hesaplanır. Gerçek emir ve LLM çağrısı yoktur. FinBotAgents ve FinBot ortak Supabase üzerinden iletişim kurar.

## Çalışma

AWS Lambda `finbot-memory-evaluation`, Python 3.12 x86_64, 1024 MB bellek, 512 MB geçici disk, 600 saniye timeout ve reserved concurrency 1 ile yapılandırılmıştır. `finbot-memory-evaluation-daily` Scheduler her gün İstanbul saatiyle 01.00 için etkin, esnek zaman penceresi kapalıdır. Handler `app.lambda_handlers.memory_evaluation.lambda_handler` ve canlı mod `MEMORY_EVALUATION_JOB_MODE=apply-db` kullanılır.

İş UTC kesim anını sabitler. Planlanmamış kayıtları piyasa takvimine göre planlar. Vadesi ve yeniden değerlendirme zamanı gelmiş kayıtları sınırlı gruplarda alır. Kayıt sahipliği `user_id`, `analysis_id` ve süreli token ile korunur. Trader sonucu ve ana sonuç tek transaction'da yazılır. Sahiplik kaybı yazımı engeller. Ağ çağrıları sırasında satır kilidi tutulmaz. Lambda bitişine 45 saniye kala yeni işlem almaktan kaçınır.

| Durum | Anlamı |
| --- | --- |
| `PENDING` | Planlama veya vade bekleyen rapor |
| `EVALUATING` | Süreli token ile sahiplenilmiş rapor |
| `RETRY` | Geçici hata sonrası uygun zamanı bekleyen rapor |
| `FAILED` | Kalıcı hata veya iki başarısız değerlendirme günü |
| `EVALUATED` | Sonucu kaydedilmiş rapor |
| `EXCLUDED` | Üretici tarafından değerlendirme dışı tutulan rapor |
| `LEGACY` | Merkezi canlı rapor sözleşmesi dışında kalan kayıt |

## Vade ve fiyat

| Vade | İşlem günü | Nötr eşik |
| --- | ---: | ---: |
| `short_1m` | 21 | %2 |
| `medium_3m` | 63 | %5 |
| `long_12m` | 252 | %10 |

Gün sıfır, analiz tarihi ile oluşturulma anının piyasa tarihinden geç olanıdır. Sonraki ilk seans birinci gündür. Hisselerde XIST veya NASDAQ takvimi ve kapanışa 10 dakika güvenlik payı kullanılır. Kripto günlük mumları UTC gününü tamamlamalıdır. Vade kapanışından sonraki fiyat hareketleri performansa katılmaz.

Piyasa çözümlemesinde rapor, uygun sembol biçimi ve gerektiğinde `public.instruments` metadata'sı kullanılır. Eksik ABD piyasa metadata'sında `MARKET_METADATA_MISSING` ile planlama ertelenir. Uyumsuz piyasa ve para birimi güvenli hata kodlarıyla yönetilir.

Yahoo günlük OHLC, düzeltilmiş kapanış ve kurumsal aksiyon verisi kullanılır. Referans kapanış için göreli tolerans %0,1'dir. Research hesaplaması temettü dahil düzeltilmiş kapanışa, Trader ise bölünme ölçeğindeki OHLC'ye dayanır. Eksik seans ileri taşınmaz. Hatalı OHLC, çelişkili mum veya doğrulanamayan ölçek sonuç üretimine engel olur.

Fiyat serileri çalışma boyunca `(symbol, market)` bazında önbelleklenir. Daha geniş aralık gerekiyorsa yeniden alınır. Başarısız genişletme mevcut geçerli dar aralığı silmez. Her seri için en fazla üç başarısız sağlayıcı isteği vardır. Farklı raporlar aynı serinin verisini ve bütçesini paylaşır.

## Research

Yüzde alanında `12`, %12 anlamındadır. Hesaplamada Decimal hassasiyeti korunur ve sınıflandırmadan önce yuvarlama yapılmaz.

- `stock_return_pct = 100 × (vade düzeltilmiş kapanışı / referans düzeltilmiş kapanışı − 1)`.
- `benchmark_return_pct` aynı tarihler arasındaki benchmark getirisidir. `alpha_pct`, hisse getirisinden benchmark getirisinin çıkarılmasıyla yüzde puanı olarak hesaplanır.
- Buy için +T üzeri başarı, −T altı başarısızlık, aralık nötrdür. Sell için yön tersidir. Hold için −T ile +T dahil başarıdır.
- `max_drawdown_pct`, referans dahil düzeltilmiş kapanışların hareketli zirvesinden en büyük düşüştür. `period_high`, `period_low` ve `max_upside_pct` dönem fiyat hareketini özetler.

Desteklenen kayıtlı benchmarklar ABD için SPY ve BIST için XU100.IS'dir. Piyasa uyuşmazlığında benchmark kullanılmaz. Benchmark sağlayıcısı üç denemede sonuç vermezse Research ve Trader tamamlanır. Benchmark fiyatları, getirisi, alpha ve göreceli sonuç NULL kalır. `outcome.benchmark_reason` alanında `BENCHMARK_PROVIDER_UNAVAILABLE` gibi güvenli bir neden bulunur.

## Trader

| Plan | Davranış |
| --- | --- |
| Hold + wait | İşlem açılmaz, fırsat maliyeti ve zamanlama ölçülür |
| Buy | Uzun pozisyon simülasyonu |
| Sell + short | Kısa pozisyon simülasyonu |
| Sell + exit | Uzun pozisyondan çıkış avantajı |
| Conditional | Yapılandırılmış `close_above` veya `close_below` koşulu kesin eşitsizlikle kapanışta ölçülür |
| Eksik veya doğrulanamayan plan | `NOT_EVALUABLE`, Research sonucu korunur |

Trigger kapanışta gerçekleştiğinde giriş sonraki seans açılışındandır. Referans kapanışına dayanan `act_now` da ilk seans açılışını kullanır. Son gün tetiklenirse işlem açılmaz. Yapılandırılmış seviyeyle uyuşmayan veya ek koşul içeren metin doğrulanamaz. Açık emir türü olmayan bağımsız giriş seviyesi tahmin edilmez.

Uzun pozisyonda Low, kısa pozisyonda High stop seviyesine değerse stop uygulanır. Önceden açık pozisyon stopun ötesinde açılırsa çıkış o açılıştandır. Stop gerçekleşmezse çıkış vade kapanışıdır. İşlem getirisi yön katsayısı kullanılarak giriş ve çıkıştan hesaplanır. Komisyon ve slippage sıfırdır. Stop gününde sırası bilinmeyen lehte uç değer için MFE boş bırakılabilir.

## Retry ve gözlem

Sağlayıcı serisi için ilk çağrı ve gerekirse 5 ve 15 saniye sonra iki çağrı yapılır. Esas hisse fiyatı ilk değerlendirme gününde alınamazsa `RETRY`, ikinci başarısız değerlendirme gününde `FAILED` olur. `evaluation_attempts` günlük değerlendirme sayısını en fazla ikiye kadar tutar. Retry zamanı çalışmanın başladığı İstanbul takvim gününü izleyen günün 01.00'idir. Kalıcı rapor hataları doğrudan `FAILED` olabilir. Lambda süre sınırı nedeniyle ele alınamayan kayıt başarısız sayılmaz.

`jobs.refresh_runs` içindeki `memory_evaluation_job` metrikleri `planned`, `due`, `completed`, `retry`, `failed`, `remaining`, `lost`, `planning_errors`, `planning_deferred`, `scan_incomplete`, `simulated`, `not_triggered`, `not_evaluable`, `provider_requests`, `provider_retries`, `provider_cache_hits`, `provider_exhausted_symbols` ve `benchmark_unavailable` değerlerini içerir. Hata kodları güvenli kısa kodlardır. Bildirim politikası partial ve failed sonuçlarında e-posta gönderir.

Kilit süresi 90 saniyedir. Hata durumunun yazımı da başarısız olursa kilidin süresi dolduğunda kurtarma yolu kullanılabilir. Bağlantı, yetki ve şema hataları job seviyesindedir. Tamamlanan işlem metrikleri korunur.

## Manuel kullanım

```bash
python -m app.jobs.memory_evaluation_job --dry-run
python -m app.jobs.memory_evaluation_job --analysis-id <UUID> --dry-run
python -m app.jobs.memory_evaluation_job --apply-db --no-email
python -m app.jobs.memory_evaluation_job --analysis-id <UUID> --retry-failed --apply-db
```

Bayraksız CLI dry-run'dır. CLI dry-run iş verisi, tracking ve e-posta üretmez. Lambda dry-run ortak handler'ın geçici job kilidini kullanabilir. `--retry-failed`, tek UUID ve `--apply-db` gerektirir. Tamamlanmış rapor yeniden yazılmaz.

Kaynaklar `app/services/memory_evaluation`, `app/repositories/memory_evaluation_repository.py` ve `tests/unit/test_memory_evaluation.py` dosyalarıdır. PostgreSQL entegrasyon kontrolleri `tests/integration/test_memory_evaluation_postgres.py` içindedir.
