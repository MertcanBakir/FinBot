# HTTP API

FastAPI uygulamasının giriş noktası `app/main.py` dosyasıdır. Ekonomik ve bilanço takvim router'ları burada kaydedilir. Bu uçlar takvim verilerini Supabase'deki job durumundan okur.

| Yol | İşlev |
| --- | --- |
| `GET /health` | Uygulama sağlık yanıtı |
| `GET /api/economic-calendar/today` | Günün ekonomik olayları |
| `GET /api/economic-calendar/week` | Seçilen hafta için olaylar |
| `GET /api/economic-calendar/month` | Seçilen ay için olaylar |
| `GET /api/economic-calendar` | Tarih aralığına göre olaylar |
| `GET /api/earnings/bist100` | Tarih aralığında BIST bilanço takvimi |
| `GET /api/earnings/nasdaq100` | Tarih aralığında ABD bilanço takvimi |
| `GET /api/earnings` | Birleşik bilanço takvimi |

Bilanço uçlarının `today`, `week` ve `month` varyantları da bulunur. Parametre ve yanıt şemaları için `app/api/market.py`, `app/api/earnings.py` ve uygulamanın OpenAPI çıktısını okuyun. Portföy ve kullanıcı bildirim işlemlerinin ana sözleşmesi Supabase RPC'leridir.
