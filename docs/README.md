# FinBot sistem belgeleri

Bu dizin, FinBot'un kod ve yapılandırma sözleşmesini konu bazında açıklar. Bir değişikliğe başlamadan önce ilgili belgeyi ve bağlantı verilen kaynak kodunu birlikte okuyun. Canlı kaynakların durumu zamanla değişebilir. Canlı işlem öncesinde AWS, GitHub Actions ve Supabase üzerindeki güncel yapılandırmayı doğrulayın.

| Belge | Konu |
| --- | --- |
| [Mimari ve veri modeli](architecture.md) | Bileşenler, veri akışı, şemalar ve güvenlik sınırları |
| [Job envanteri](jobs.md) | Zamanlamalar, giriş noktaları ve job sahipleri |
| [Piyasa fiyatları](market-data.md) | Fiyat kaynakları, güncellik ve kıyaslama serileri |
| [Takvim ve enflasyon](calendars.md) | Ekonomik ve bilanço takvimleri, enflasyon verileri |
| [Portföy](portfolio.md) | İşlemler, bakiyeler, snapshot ve grafikler |
| [Analiz performansı](memory-evaluation.md) | FinBotAgents hafızası ve değerlendirme job'u |
| [Push bildirimleri](push-notifications.md) | Bildirim tipleri, mobil RPC ve teslim akışı |
| [Operasyon ve geliştirme](operations.md) | Ayarlar, takip, testler, paketleme ve güvenlik |
| [HTTP API](api.md) | HTTP uç noktaları ve veri bağımlılıkları |

Kaynak kodu ve migration dosyaları uygulama davranışının teknik referansıdır. Gizli değerler bu belgelerde bulunmaz.
