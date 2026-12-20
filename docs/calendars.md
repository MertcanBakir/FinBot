# Takvim ve enflasyon verileri

## Ekonomik takvim

Ekonomik takvim job'u Türkiye ve ABD için tanımlı ekonomik olayları resmi kaynaklardan derler. Kaynaklar arasında TÜİK, TCMB, BLS, Census Bureau, BEA ve Federal Reserve bulunur. Veri `public.economic_events` üzerinde tutulur. API okumaları veritabanı durumundan yapılır.

Job, bugünden itibaren 91 takvim günlük kapsamı işler. Sağlayıcı sonuçları bağımsız ele alınır. Güvenilir veri geçici olarak alınamazsa mevcut kayıtlar uygun koşullarda `carried_forward` ve `stale` işaretleriyle korunabilir. İş kodu `app/jobs/economic_calendar_refresh_job.py`, sağlayıcılar ve normalizasyon `app/services/economic_calendar` altındadır.

## Bilanço takvimi

`app/jobs/earnings_refresh_job.py` BIST ve ABD bilanço tarihlerinin gelecek 91 günlük görünümünü `public.earnings_events` içinde tutar. ABD tarafında Yahoo Finance earnings verisi kullanılır. BIST tarafında KAP finansal takvim bildirimleri ve desteklenen şirketlerin resmi yatırımcı ilişkileri kaynakları kullanılır. Tarih, şirketin açıkladığı planlı ilan tarihidir.

Aktiflik, kapsam ve kaynak tazeliği uygulamada ayrı değerlendirilir. İstemciler ve bildirimler tarihi yayımlanmış sonuç olarak yorumlamamalıdır. HTTP uçları [API belgesinde](api.md) listelenir.

## Aylık enflasyon kıyaslaması

`app/jobs/inflation_benchmark_job.py`, BLS ABD CPI-U ve TÜİK Türkiye genel TÜFE endekslerini `public.inflation_benchmark_monthly` tablosunda aylık kayıtlar olarak tutar. Kaynaklar bağımsız çalışır, kaynağın hata durumu takip sonucunda görünür.

Kayıt anahtarı seri kodu ve referans ayıdır. `first_observed_at`, FinBot'un değeri ilk gözlemlediği zamanı gösterir. Endekslerin `base_period` bilgisi dikkate alınmalıdır. TÜİK erişimi ve ilgili opsiyonel seri seçimi ortam ayarları [operasyon belgesinde](operations.md) açıklanır.
