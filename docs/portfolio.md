# Portföy

## Temel model

Kullanıcı TRY veya USD baz para birimli birden fazla portföy oluşturabilir. Alım ve satım işlemleri istek bazında tekrar gönderime dayanıklı işlenir. İşlem reversal'ı desteklenir. Pozisyon ve gerçekleşmiş kâr/zarar hesapları ağırlıklı ortalama maliyet kullanır. Nakit bakiyeleri kullanıcı tarafından yönetilir. Alım ve satım kaydı nakit bakiyesini otomatik değiştirmez.

Mobil erişimde sahiplik denetimleri ve kullanıcı kimliği, Supabase RPC'leri ve RLS üzerinden uygulanır. Portföy, pozisyon, nakit ve işlem ayrıntılarının sözleşmesi `supabase/migrations` içindeki fonksiyonlarda ve `supabase/tests` altındaki SQL testlerinde bulunur.

## Günlük snapshot

`app/jobs/portfolio_snapshots_job.py` günlük portföy değerlemesini yürütür. AWS Scheduler her gün İstanbul saatiyle 00.30'da Lambda'yı tetikler. Snapshot, önceki İstanbul takvim gününe ait değerleme görünümüdür. Fiyat, kur ve portföy state'i yakalama zamanında mevcut verilere dayanır. `portfolio_snapshots` ve `portfolio_snapshot_positions` sonuçları tutar. Durum ve uyarılar eksik veya güvenilir olmayan verinin belirtilmesini sağlar.

Günlük bildirim, uygun ve başarılı değerleme sonucuna bağlıdır. Uygunluk ve teslim kuralları [push bildirimleri](push-notifications.md) belgesindedir.

## Grafikler ve getiri

Portföy grafik RPC'leri saklanan snapshot değerleri ve kullanıcının yetkili portföy verileriyle çalışır. Getiri ve kıyaslama fonksiyonları için `public.get_portfolio_chart`, `public.market_benchmark_daily` ve ilgili SQL testleri teknik referanstır. Kıyaslama serileri [piyasa verilerinde](market-data.md) açıklanır.
