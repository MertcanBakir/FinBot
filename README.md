# FinBot

FinBot; fiyat, ekonomik takvim ve bilanço verilerini toplayan, portföy değerlemesini çalıştıran ve analiz sonuçlarını değerlendiren Python ve Supabase tabanlı finans servisidir. Mobil uygulama olan Lucrari ve analiz üreticisi FinBotAgents ile ortak Supabase üzerinden çalışır.

Sistem belgeleri [docs/README.md](docs/README.md) içindedir. Güncel job envanteri, veri kaynakları, operasyon ve test adımları ilgili konu belgelerinde tutulur.

```bash
python -m pip install -r requirements/dev.txt
python -m pytest -q
python -m ruff check .
```

Üretim kimlik bilgilerini repoya, örnek komutlara veya loglara yazmayın.
