# Piyasa verileri

## Katalog ve son fiyatlar

`public.instruments` piyasa, sembol, varlık türü, para birimi ve aktiflik bilgilerini tutar. `public.instrument_latest_prices` her enstrümanın son fiyat, zaman ve güncellik durumunu tutar. Kaynaklardan gelen kayıtlar servis katmanında doğrulanır ve repository katmanında yazılır.

| Job | Kaynak | Kapsam ve fiyat |
| --- | --- | --- |
| BIST | Yahoo Finance | BIST kataloğu, TRY |
| NASDAQ | Yahoo Finance | ABD hisse kataloğu, USD |
| Kripto | Binance Spot | USDT pariteleri, USD için 1 USDT = 1 USD varsayımı |
| TEFAS | TEFAS ve `pytefas` | Fon fiyatları, TRY |
| FX | Yahoo Finance `TRY=X` | USD/TRY |

Fiyat ve katalog doğrulaması başarısız olduğunda job'ın kendi güvenlik kontrolleri geçerli satırları korur. Eksik fiyatlar `is_stale` ve gerekçe ile işaretlenebilir. Pasif enstrümanlar için `instrument_inactive` kullanılabilir. BIST, NASDAQ ve kripto doğrulama kuralları ve tamlık eşikleri kendi servislerinde tanımlıdır. Kripto servisinin katalog sözleşmesi varsayılan olarak 100 kayıt ve %80 tamlık eşiği kullanır. Bu sayıları diğer job'lara genellemeyin.

## Günlük kıyaslama serileri

`public.market_benchmark_daily` üç sabit seri saklar.

| Seri | Yahoo sembolü | Para birimi | Takvim |
| --- | --- | --- | --- |
| BIST100 | `XU100.IS` | TRY | XIST |
| NASDAQ100 | `^NDX` | USD | NASDAQ |
| USDTRY | `TRY=X` | TRY | UTC gün bazlı |

BIST, NASDAQ ve FX job'ları tamamlanmış günlük verileri ekler. Hisselerde seans kapanışına 10 dakika güvenlik payı uygulanır. Eksik benchmark serisi ilgili fiyat job'ında partial durumu oluşturabilir. İş kuralı `app/services/prices/market_benchmarks.py` içindedir.

Analiz performansı job'u rapordaki SPY veya XU100.IS benchmark verisini Yahoo'dan ayrıca alır. Bu veri akışının kuralları [analiz performansı belgesinde](memory-evaluation.md) açıklanır.
