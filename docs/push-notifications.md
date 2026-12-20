# Push bildirimleri

Lucrari bildirimleri Supabase `notifications` şeması, Cron, `push-notifications-worker` Edge Function ve Expo üzerinden işlenir. `finbot-push-notifications-worker` Cron görevi beş dakikada bir çalışır. Zamanlama teslimatın cihaz ekranında kesin gösterim zamanı değildir.

## Bildirimler

| Tür | Zaman ve kapsam |
| --- | --- |
| `earnings_morning` | Saat 10.00, kullanıcının portföyündeki bilanço takvimi |
| `earnings_today` | Saat 10.15, katalogdaki bugünkü bilanço takvimi |
| `earnings_midday` | Saat 13.30'dan itibaren, şirket başına bildirim ve 15 dakika aralık |
| `watchlist_earnings` | Saat 14.30, izleme listesindeki bilançolar |
| `earnings_tomorrow` | Saat 20.00, ertesi günün bilanço takvimi |
| `economic_reminder` | Ekonomik olaydan 180, 60 ve 15 dakika önce |
| `daily_portfolio` | İstanbul 00.30'dan itibaren, uygun günlük snapshot |

Saatler kullanıcı tercihindeki saat dilimine göre değerlendirilir. Günlük portföy özeti İstanbul takvim gününe bağlıdır. Bilanço bildirimleri için kaynak yenileme durumu ve olay güncelliği dikkate alınır. Ekonomik olaylarda ülke ve önem seviyesi tercihleri uygulanır. Bildirim süreleri dolduğunda işleme alınmaz.

## Veri ve erişim

`notifications.devices`, `preferences`, `event_importance`, `outbox` ve `deliveries` tabloları cihaz, tercih, olay sınıflandırması, bildirim ve cihaz bazlı teslimat durumlarını saklar. Kullanıcı erişimi yetkilendirilmiş RPC'ler üzerinden yapılır.

Mobil entegrasyon `register_push_device`, `unregister_push_device`, `get_notification_preferences_v2` ve `set_notification_preferences_v2` RPC'lerini kullanır. Kullanıcı kimliği oturumdan alınır.

| RPC | Girdiler ve sonuç |
| --- | --- |
| `register_push_device` | Kurulum UUID'si, Expo proje UUID'si, environment ve token alır. Cihaz UUID'si döndürür |
| `unregister_push_device` | Cihaz UUID'si alır |
| `get_notification_preferences_v2` | Saat dilimi, yedi bildirim tercihi, ülkeler ve en düşük önem seviyesini döndürür |
| `set_notification_preferences_v2` | Saat dilimi, yedi bildirim tercihi, ülkeler ve en düşük önem seviyesini kaydeder |

Tercih alanları `earnings_morning`, `earnings_midday`, `daily_portfolio`, `watchlist_earnings`, `economic_reminders`, `earnings_today` ve `earnings_tomorrow` değerleridir. Ülkeler TR ve US, önem seviyesi 1–3 aralığındadır. İşlevlerin tam parametre adları ve yetkileri migration ve SQL testlerinde tanımlıdır. Uygulama cihaz token'ı değiştiğinde kaydı günceller ve çıkışta cihaz kaydını kaldırır. Token ve kimlik bilgileri loglanmaz. RPC imzaları ve yetki kuralları migration dosyaları ile SQL testlerinde tanımlıdır.

Bildirim payload'ında şema sürümü, tür, olay tarihi ve bildirim kimliği bulunur. Türe göre enstrüman, olay, portföy veya snapshot kimlikleri eklenebilir. Bildirim açıldığında istemci güncel oturumu ve erişim yetkisini doğrular.

## Teslim akışı

Edge worker uygun bildirimleri hazırlar ve her çalışmada sınırlı sayıda gönderim veya receipt işlemi yapar. Outbox ve teslimat benzersizlik kuralları tekrarları sınırlar. Kısa transaction, claim ve token ile sahiplik korunur. Expo HTTP isteği sırasında veritabanı kilidi tutulmaz.

Expo ticket kaydedilir ve receipt kontrol edilir. Belirsiz ağ sonucu `unknown` durumuna alınır. Expo veya APNs/FCM kabulü, cihazda gösterim veya okunduğu anlamına gelmez. Kaydı geçersizleşen cihaz yalnız ilgili token sürümü için devre dışı bırakılır.

`daily_portfolio` için başarılı günlük snapshot gerekir. Günlük kâr/zarar, iki snapshot'ın `absolute_pnl_base` değerleri arasındaki farktır. Bu alan gerçekleşmiş ve gerçekleşmemiş kâr/zararı kapsar. Manuel nakit değişimi kâr olarak değerlendirilmez. Hesaplama sürümü ve başarı kontrolü bildirim eligibility ve claim fonksiyonlarında uygulanır.

Boş olmayan worker batch'leri `jobs.refresh_runs` içinde `push_notifications_batch` olarak takip edilir. Boş çağrılar takip satırı oluşturmaz. Edge ortamında `PUSH_WORKER_SECRET`, `EXPO_PROJECT_ID`, `PUSH_ENVIRONMENT` ve gerekiyorsa `EXPO_ACCESS_TOKEN` kullanılır. Servis rolü anahtarı yalnız sunucu tarafındadır. Cron ve Edge secret değerleri belgelerde veya kaynak kontrolünde tutulmaz.

Teknik kaynaklar `supabase/functions/push-notifications-worker`, `app/jobs/push_notifications_worker.py`, ilgili migration'lar ve `supabase/tests/notification_worker_rpc_test.sql` dosyalarıdır.
