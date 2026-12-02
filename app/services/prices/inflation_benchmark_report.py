"""Email report for the monthly US and Türkiye inflation benchmark job."""

import html
from datetime import datetime
from zoneinfo import ZoneInfo


def _status(result: dict) -> str:
    failures = sum(item["status"] == "failed" for item in result.values())
    return "failed" if failures == len(result) else "partial" if failures else "success"


def _date_label() -> str:
    return datetime.now(ZoneInfo("Europe/Istanbul")).strftime("%d.%m.%Y %H:%M")


def format_inflation_subject(result: dict) -> str:
    labels = {
        "failed": "❌ Güncelleme başarısız",
        "partial": "⚠️ Kısmi güncelleme",
        "success": "✅ Başarılı",
    }
    return f"{labels[_status(result)]} — FinBot Enflasyon Kıyaslama — {_date_label()}"


def format_inflation_email_text(result: dict) -> str:
    labels = {"US_CPI": "ABD TÜFE (BLS)", "TR_CPI": "Türkiye TÜFE (TÜİK)"}
    lines = ["FinBot Enflasyon Kıyaslama Raporu", "=" * 48, f"Durum: {_status(result).upper()}", f"Kontrol: {_date_label()}", "", "KAYNAK SONUÇLARI:"]
    for code, item in result.items():
        lines.extend([
            f"{labels.get(code, code)}: {item['status'].upper()}",
            f"  Alınan aylık gözlem: {item['observations']}",
            f"  Yazılan / güncellenen ay: {item['writes']}",
        ])
        if item["status"] == "failed":
            lines.append(f"  Hata türü: {item.get('error_type') or 'Kaynak veya kayıt hatası'}")
    lines.extend(["", "-" * 48, "FinBot Otomasyon Sistemi • Bu e-posta bilgilendirme amaçlıdır."])
    return "\n".join(lines)


def format_inflation_email_html(result: dict) -> str:
    status = _status(result)
    badge = {"failed": ("BAŞARISIZ", "#FEE2E2", "#991B1B"),
             "partial": ("KISMİ BAŞARI", "#FEF3C7", "#92400E"),
             "success": ("BAŞARILI", "#DCFCE7", "#166534")}[status]
    labels = {"US_CPI": "ABD TÜFE (BLS)", "TR_CPI": "Türkiye TÜFE (TÜİK)"}
    rows = []
    for code, item in result.items():
        name = html.escape(labels.get(code, code))
        state = "Başarılı" if item["status"] == "success" else "Başarısız"
        detail = f"Hata türü: {html.escape(str(item.get('error_type') or 'Kaynak veya kayıt hatası'))}" if item["status"] == "failed" else ""
        rows.append(f"""
        <tr style="border-bottom:1px solid #E5E7EB;">
          <td style="padding:12px 8px;color:#374151;">{name}<br><span style="font-size:12px;color:#6B7280;">{detail}</span></td>
          <td align="right" style="padding:12px 8px;color:{'#166534' if item['status'] == 'success' else '#991B1B'};font-weight:600;">{state}</td>
          <td align="right" style="padding:12px 8px;">{item['observations']}</td>
          <td align="right" style="padding:12px 8px;">{item['writes']}</td>
        </tr>""")
    total_writes = sum(item["writes"] for item in result.values())
    return f"""<!DOCTYPE html>
<html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1.0"><title>{html.escape(format_inflation_subject(result))}</title></head>
<body style="margin:0;padding:24px;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif;background-color:#F9FAFB;color:#111827;">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0"><tr><td align="center">
  <table role="presentation" width="600" cellpadding="0" cellspacing="0" border="0" style="max-width:600px;background-color:#FFFFFF;border:1px solid #E5E7EB;border-radius:12px;overflow:hidden;">
    <tr><td style="padding:24px;border-bottom:1px solid #E5E7EB;">
      <table role="presentation" width="100%"><tr><td style="font-size:12px;font-weight:600;text-transform:uppercase;letter-spacing:0.05em;color:#6B7280;">FinBot Ekonomik Veri Senkronizasyonu</td>
      <td align="right"><span style="display:inline-block;padding:4px 10px;font-size:12px;font-weight:600;border-radius:9999px;background-color:{badge[1]};color:{badge[2]};">{badge[0]}</span></td></tr></table>
      <h1 style="margin:12px 0 0;font-size:20px;">Enflasyon Kıyaslama Raporu</h1>
      <p style="margin:6px 0 0;font-size:13px;color:#6B7280;">Kontrol: {html.escape(_date_label())} (Türkiye saati)</p>
    </td></tr>
    <tr><td style="padding:20px 24px;">
      <h2 style="font-size:15px;color:#374151;">Kaynak Sonuçları</h2>
      <table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="font-size:13px;border-collapse:collapse;">
        <tr style="color:#6B7280;border-bottom:1px solid #E5E7EB;"><th align="left" style="padding:8px;">Seri</th><th align="right" style="padding:8px;">Durum</th><th align="right" style="padding:8px;">Gözlem</th><th align="right" style="padding:8px;">Kayıt</th></tr>
        {''.join(rows)}
      </table>
      <p style="font-size:13px;color:#4B5563;">Toplam yazılan/güncellenen ay: <strong>{total_writes}</strong></p>
    </td></tr>
    <tr><td style="padding:16px 24px;background-color:#F9FAFB;border-top:1px solid #E5E7EB;color:#6B7280;font-size:12px;">FinBot Otomasyon Sistemi • Bu e-posta bilgilendirme amaçlıdır.</td></tr>
  </table>
</td></tr></table></body></html>"""
