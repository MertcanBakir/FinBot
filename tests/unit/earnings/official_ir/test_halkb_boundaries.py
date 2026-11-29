"""HALKB investor relations parser and fallback safety conditions."""
from unittest.mock import AsyncMock, MagicMock, patch

import httpx
import pytest

from app.providers.earnings.official_ir.halkb import HalkbIrProvider


@pytest.mark.parametrize('html', ['', '<table><tr><td>2026</td></tr></table>'])
def test_primary_rejects_missing_structure(html):
    result=HalkbIrProvider().parse_primary_html(html)
    assert result.status=='failed' and result.parser_failed

@pytest.mark.parametrize('date,title,expected', [
 ('17 Ağustos 2026','2026 Yılı 2. Çeyrek Finansal Sonuçlar','success'),
 ('invalid','2026 Yılı 2. Çeyrek Finansal Sonuçlar','failed'),
 ('17 Mart 2026','2026 Yılı 2. Çeyrek Finansal Sonuçlar','failed'),
 ('17 Ağustos 2026','Telekonferans','failed'),
 ('17 Ağustos 2026','Bilinmeyen haber','failed'),
 ('17 Mart 2027','2026 Yılı Yıl Sonu Finansal Sonuçlar','success'),
])
def test_primary_row_classification(date,title,expected):
    html=f'<div class="cmp-accordion__panel"><table><tr><td>{date}</td><td>{title}</td></tr></table></div>'
    result=HalkbIrProvider().parse_primary_html(html)
    assert result.status==expected

@pytest.mark.parametrize('html', ['', '<p>no table</p>', '<table><tr><td>unknown</td><td>other</td></tr></table>'])
def test_secondary_rejects_missing_calendar(html):
    result=HalkbIrProvider().parse_secondary_html(html)
    assert result.status=='failed'

@pytest.mark.parametrize('cell,expected', [('17 Ağustos 2026','success'),('invalid','failed'),('17 Mart 2026','failed'),('-', 'failed'),('Telekonferans','failed')])
def test_secondary_matrix_rejects_bad_cells(cell,expected):
    html=f'<table><tr><th>Yıl</th><th>2. Çeyrek</th></tr><tr><td>2026</td><td>{cell}</td></tr></table>'
    result=HalkbIrProvider().parse_secondary_html(html)
    assert result.status==expected

@pytest.mark.asyncio
@pytest.mark.parametrize('status,exception,retries',[(200,None,0),(404,None,0),(503,None,1),(0,httpx.ReadTimeout('timeout'),1),(0,ValueError('unexpected'),0)])
async def test_fetch_retry_and_failure(status,exception,retries):
    provider=HalkbIrProvider(max_retries=2)
    client=MagicMock()
    response=MagicMock(status_code=status,text='<p>bad</p>')
    client.get=AsyncMock(side_effect=exception if exception else None,return_value=response)
    with patch('app.providers.earnings.official_ir.halkb.asyncio.sleep',new_callable=AsyncMock):
        result=await provider._fetch_single_url(client,provider.primary_url,provider.parse_primary_html)
    assert result.retry_count==retries
    assert result.status=='failed'

@pytest.mark.parametrize('primary_status,secondary_status,same_date,expected',[
    ('failed','failed',True,'failed'),
    ('success','failed',True,'partial'),
    ('failed','success',True,'partial'),
    ('success','success',True,'success'),
    ('success','success',False,'partial'),
    ('partial','success',True,'partial'),
])
def test_fallback_reconciliation_prefers_primary_calendar(primary_status,secondary_status,same_date,expected):
    from app.models.earnings import BistEarningsEvent, OfficialIrProviderResult
    p=HalkbIrProvider()
    def result(status,day):
        event=BistEarningsEvent(symbol='HALKB',company_name='Halkbank',fiscal_year=2026,fiscal_period='Q2',earnings_date=day)
        return OfficialIrProviderResult(symbol='HALKB',source_provider=p.source_provider,status=status,events=[] if status=='failed' else [event])
    primary=result(primary_status,'2026-08-17')
    secondary=result(secondary_status,'2026-08-17' if same_date else '2026-08-18')
    merged=p.merge_primary_and_fallback(primary,secondary)
    assert merged.status==expected
    if primary_status!='failed':
        assert merged.events[0].earnings_date=='2026-08-17'

@pytest.mark.parametrize('html,expected',[
 ('<table><tr><td>2026</td><td>2. Çeyrek</td><td>17 Ağustos 2026</td></tr></table>','failed'),
 ('<table><tr><td>2026</td><td>2. Çeyrek</td><td>invalid</td></tr></table>','failed'),
 ('<table><tr><td>2026</td><td>2. Çeyrek</td><td>17 Mart 2026</td></tr></table>','failed'),
 ('<table><tr><td>not a year</td><td>2. Çeyrek</td></tr></table>','failed'),
])
def test_secondary_row_fallback_handles_dates_and_year(html,expected):
    assert HalkbIrProvider().parse_secondary_html(html).status==expected
