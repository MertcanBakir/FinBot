"""KAP calendar parsing, request recovery, and disclosure provenance."""
import json
from unittest.mock import AsyncMock, MagicMock

import httpx
import pytest

from app.models.earnings import KapEarningsFetchMetrics
from app.providers.earnings.kap_provider import (
    KapEarningsProvider,
    normalize_date_strict,
    normalize_publish_date,
    parse_kap_financial_calendar_html,
)


@pytest.mark.parametrize('raw,result',[(None,None),(' ',None),('-',None),('null',None),('17/08/2026','2026-08-17'),('2026-08-17','2026-08-17'),('text',None)])
def test_date_normalization(raw,result):
    assert normalize_date_strict(raw)==result

@pytest.mark.parametrize('raw',['31/02/2026','2026/13/01','invalid-date'])
def test_invalid_dates(raw):
    with pytest.raises(ValueError):
        normalize_date_strict(raw)

@pytest.mark.parametrize('raw,result',[(None,None),(1723852800,'2024-08-17'),(1723852800000,'2024-08-17'),('2026-08-17T12:00:00Z','2026-08-17'),('31/02/2026',None)])
def test_publish_dates(raw,result):
    assert normalize_publish_date(raw)==result

@pytest.mark.parametrize('codes,expected,warning', [({'mkkMemberOid':'oid','stockCodes':'OTHER'},'AAK',None),({'stockCodes':' AAK.IS; OTHER '},'AAK',None),({'relatedStocks':['BBK.IS','OTHER']},'BBK',None),({'stockCodes':['AAK','BBK']},None,'Ambiguous'),({'stockCodes':'OTHER'},None,'Unmappable')])
def test_symbol_provenance(codes,expected,warning):
    p=KapEarningsProvider()
    metrics=KapEarningsFetchMetrics()
    sym,reason=p._extract_matched_symbol(codes,{'oid':'AAK'},{'AAK','BBK'},metrics)
    assert sym==expected
    assert (warning in reason) if warning else reason is None

@pytest.mark.asyncio
@pytest.mark.parametrize('method,search,status,outcome,retry', [('GET',True,200,'ok',False),('POST',False,200,'ok',False),('GET',True,200,'json',False),('POST',False,200,'json',False),('GET',True,404,'http',False),('POST',False,404,'http',False),('GET',True,503,'http',True),('POST',False,429,'http',True),('GET',True,0,'timeout',True),('POST',False,0,'timeout',True)])
async def test_http_failure_counters(method,search,status,outcome,retry):
    p=KapEarningsProvider()
    p.sleep_backoff_fn=AsyncMock()
    client=MagicMock()
    response=MagicMock(status_code=status)
    response.json.side_effect=json.JSONDecodeError('bad','x',0) if outcome=='json' else None
    response.json.return_value={'accepted':True}
    get=AsyncMock(side_effect=httpx.ReadTimeout('timeout')) if outcome=='timeout' else AsyncMock(return_value=response)
    client.get=get
    client.post=get
    metrics=KapEarningsFetchMetrics()
    result=await p._http_request(client,method,'https://kap.invalid/test',max_retries=int(retry),metrics=metrics,is_search=search)
    assert result==({'accepted':True} if outcome=='ok' else None)
    prefix='search' if search else 'detail'
    assert getattr(metrics,f'{prefix}_request_count')==1
    assert getattr(metrics,f'{prefix}_retry_count')==int(retry)
    assert getattr(metrics,f'{prefix}_failure_count')==int(outcome!='ok')

HEADER='<tr><th>Period Beginning</th><th>Period Ending</th><th>Planned</th></tr>'
@pytest.mark.parametrize('fragment,warning',[('', 'Empty disclosureBody'),('<p>No calendar</p>','No <table>'),('<table><tr><td>Other</td></tr></table>','Unrecognized table')])
def test_parser_structure(fragment,warning):
    result=parse_kap_financial_calendar_html(fragment)
    assert result.parser_failed and warning in result.warnings[0]

@pytest.mark.parametrize('start,end,period',[('01/01/2026','31/03/2026','Q1'),('01/04/2026','30/06/2026','Q2'),('01/07/2026','30/09/2026','Q3'),('01/01/2026','31/12/2026','FY')])
def test_semantic_header_infers_period(start,end,period):
    result=parse_kap_financial_calendar_html(f'<table>{HEADER}<tr><td>{start}</td><td>{end}</td><td>20/08/2026</td></tr></table>')
    assert not result.parser_failed and result.rows[0]['fiscal_period']==period

@pytest.mark.parametrize('start,end,planned,failed',[('','','',False),('01/01/2026','31/03/2026','',False),('','31/03/2026','20/08/2026',True),('01/01/2026','','20/08/2026',True),('31/02/2026','31/03/2026','20/08/2026',True)])
def test_missing_period_fields(start,end,planned,failed):
    html=f'<table class="financial-calender"><tr class="oda_FirstQuarter data-input-row"><td>oda_FirstQuarter</td><td>{start}</td><td>{end}</td><td>{planned}</td></tr></table>'
    assert parse_kap_financial_calendar_html(html).parser_failed is failed

@pytest.mark.asyncio
async def test_partition_saturation_and_partial_failure():
    p=KapEarningsProvider()
    p._http_request=AsyncMock(side_effect=[list({'id':i} for i in range(2000)),[{'id':1}],None])
    result=await p._fetch_by_criteria_partitioned(None,['oid'],'2026-08-17','2026-08-18',KapEarningsFetchMetrics())
    assert result.completed_oids=={'oid'} and result.incomplete_oids=={'oid'} and len(result.envelopes)==1
    p._http_request=AsyncMock(side_effect=[list(range(2000)),[],list(range(2000))])
    result=await p._fetch_by_criteria_partitioned(None,['first','second'],'2026-08-17','2026-08-17',KapEarningsFetchMetrics())
    assert result.completed_oids=={'first'} and result.saturated_oids=={'second'} and not result.envelopes

@pytest.mark.asyncio
@pytest.mark.parametrize('answer,expected_state',[
    ([{'companyCode':'AAK','mkkMemberOid':'oid','title':'Company'}],'resolved'),
    ([{'companyCode':'OTHER','mkkMemberOid':'oid'}],'unresolved'),
    ([{'companyCode':'AAK'}],'unresolved'),
    (None,'unresolved'),
    ({'unexpected':'shape'},'unresolved'),
])
async def test_member_lookup_resolves_only_exact_identity(answer,expected_state):
    p=KapEarningsProvider()
    p.load_member_mappings=MagicMock(return_value={})
    p.save_member_mappings=MagicMock()
    p._http_request=AsyncMock(return_value=answer)
    mappings,warnings,resolved,unresolved,states=await p.get_member_mappings(None,['AAK'])
    assert states['AAK']==expected_state
    if expected_state=='resolved':
        assert mappings['AAK']['mkk_member_oid']=='oid' and resolved==['AAK']
        p.save_member_mappings.assert_called_once()
    else:
        assert unresolved==['AAK'] and warnings
        p.save_member_mappings.assert_not_called()


def test_member_candidate_ambiguity_and_empty_list():
    p=KapEarningsProvider()
    assert p.resolve_best_member_candidate('AAK',[]) is None
    assert p.resolve_best_member_candidate('AAK',[{'code':'AAK'},{'companyCode':'AAK'}]) is None
    assert p.resolve_best_member_candidate('AAK',[{'code':'AAK'}])=={'code':'AAK'}

@pytest.mark.parametrize('period,expected',[('oda_FirstQuarter','Q1'),('oda_SecondQuarter','Q2'),('oda_ThirdQuarter','Q3'),('oda_Annual','FY'),('First Quarter','Q1'),('Second Quarter','Q2'),('Third Quarter','Q3'),('Annual','FY'),('Explanation 2. Çeyrek',None),('n/a',None)])
def test_fiscal_row_labels_do_not_confuse_narrative_with_schedule(period,expected):
    from app.providers.earnings.kap_provider import extract_fiscal_period_from_row
    class Row:
        def get(self, name, default=None):
            return []
    assert extract_fiscal_period_from_row(Row(),[period])==expected

@pytest.mark.asyncio
@pytest.mark.parametrize('status',['success','partial','failed'])
@pytest.mark.parametrize('existing_warning',[False,True])
async def test_earnings_wrapper_preserves_warning_order_without_duplicates(status,existing_warning):
    from datetime import datetime, timezone

    from app.models.earnings import KapEarningsFetchResult, KapSymbolEarningsStatus
    p=KapEarningsProvider()
    unavailable=KapSymbolEarningsStatus(symbol='AAK',is_complete=False)
    summary={'partial':'KAP earnings fetch completed partially; unavailable symbols: AAK', 'failed':'KAP earnings fetch failed; no complete symbol results available. Unavailable symbols: AAK'}.get(status)
    warnings=[summary] if existing_warning and summary else []
    p.get_earnings_result=AsyncMock(return_value=KapEarningsFetchResult(status=status,warnings=warnings,symbol_results=[unavailable]))
    events,reported=await p.get_earnings_events(datetime(2026,8,17,tzinfo=timezone.utc),datetime(2026,8,18,tzinfo=timezone.utc))
    assert events==[]
    assert reported==([summary] if summary else [])

@pytest.mark.asyncio
async def test_earnings_result_passes_date_coverage_to_calendar():
    from datetime import date, datetime, timezone
    p=KapEarningsProvider()
    p.fetch_calendar=AsyncMock(return_value='result')
    assert await p.get_earnings_result(datetime(2026,8,17,tzinfo=timezone.utc),date(2026,8,18))=='result'
    kwargs=p.fetch_calendar.call_args.kwargs
    assert kwargs['coverage_start']==date(2026,8,17)
    assert kwargs['coverage_end']==date(2026,8,18)
    assert (kwargs['published_to']-kwargs['published_from']).days==365

@pytest.mark.parametrize('token,period',[('oda_FirstQuarter','Q1'),('oda_SecondQuarter','Q2'),('oda_ThirdQuarter','Q3'),('oda_Annual','FY')])
def test_taxonomy_in_nonfirst_cell_is_still_fiscal(token,period):
    from app.providers.earnings.kap_provider import extract_fiscal_period_from_row
    assert extract_fiscal_period_from_row(object(),['metadata',token])==period

@pytest.mark.parametrize('row,expected_rows',[
 ('<tr><td>oda_ExplanationTextBlock</td><td>01/01/2026</td><td>31/03/2026</td><td>20/08/2026</td></tr>',0),
 ('<tr><td></td><td>01/01/2026</td><td>31/03/2026</td><td>20/08/2026</td></tr>',0),
 ('<tr class="data-input-row"><td>no quarter</td><td>01/01/2026</td><td>31/03/2026</td><td>20/08/2026</td></tr>',0),
 ('<tr class="oda_FirstQuarter"><td>oda_FirstQuarter</td><td>01/01/2026</td><td>31/03/2026</td><td>20/08/2026</td></tr>',1),
])
def test_taxonomy_table_ignores_metadata_and_duplicate_rows(row,expected_rows):
    html=f'<table class="financial-calender">{row}</table>'
    result=parse_kap_financial_calendar_html(html)
    assert not result.parser_failed and len(result.rows)==expected_rows

@pytest.mark.parametrize('label,expected',[('1. çeyrek şirketimiz',None),('2. çeyrek şirketimiz',None),('3. çeyrek şirketimiz',None),('yıllık şirketimiz',None),('unrelated long label '*4,None)])
def test_narrative_quarter_label_not_treated_as_schedule(label,expected):
    from app.providers.earnings.kap_provider import extract_fiscal_period_from_row
    assert extract_fiscal_period_from_row(object(),[label])==expected


@pytest.mark.asyncio
@pytest.mark.parametrize('outcome,status', [('ok',200),('json',200),('http',404),('retry',503),('timeout',0)])
async def test_http_request_without_metrics(outcome,status):
    provider=KapEarningsProvider()
    provider.sleep_backoff_fn=AsyncMock()
    response=MagicMock(status_code=status)
    response.json.return_value={'ok':True}
    if outcome=='json':
        response.json.side_effect=json.JSONDecodeError('bad','x',0)
    client=MagicMock()
    client.get=AsyncMock(side_effect=httpx.ReadTimeout('timeout')) if outcome=='timeout' else AsyncMock(return_value=response)
    result=await provider._http_request(client,'GET','https://kap.invalid/test',max_retries=int(outcome in ('retry','timeout')))
    assert result==({'ok':True} if outcome=='ok' else None)


@pytest.mark.parametrize('start,end,period',[('01/01/2026','30/06/2026','Q2'),('01/01/2026','30/09/2026','Q3'),('02/01/2026','31/12/2026',None)])
def test_semantic_header_infers_additional_period_shapes(start,end,period):
    result=parse_kap_financial_calendar_html(f'<table>{HEADER}<tr><td>{start}</td><td>{end}</td><td>20/08/2026</td></tr></table>')
    if period is None:
        assert result.parser_failed and 'missing required period' in result.warnings[0]
    else:
        assert result.rows[0]['fiscal_period']==period


@pytest.mark.parametrize('fragment',[('<table class="financial-calender"><tr class="oda_FirstQuarter"><td>oda_FirstQuarter</td></tr></table>'),('<table class="financial-calender"></table>')])
def test_fiscal_table_without_complete_rows(fragment):
    assert not parse_kap_financial_calendar_html(fragment).rows


def test_unrecognized_table_before_recognized_header():
    html='<table><tr><td>unrelated</td></tr></table>' + f'<table>{HEADER}<tr><td>01/01/2026</td><td>31/03/2026</td><td>20/08/2026</td></tr></table>'
    assert parse_kap_financial_calendar_html(html).rows[0]['fiscal_period']=='Q1'


def test_taxonomy_table_skips_header_and_empty_row():
    html='<table class="financial-calender"><tr></tr><tr><td>unrelated</td></tr><tr class="oda_FirstQuarter"><td>oda_FirstQuarter</td><td>01/01/2026</td><td>31/03/2026</td><td>20/08/2026</td></tr></table>'
    assert len(parse_kap_financial_calendar_html(html).rows)==1


def test_empty_table_precedes_semantic_calendar():
    html='<table></table>' + f'<table>{HEADER}<tr><td>01/01/2026</td><td>31/03/2026</td><td>20/08/2026</td></tr></table>'
    assert len(parse_kap_financial_calendar_html(html).rows)==1


def test_malformed_unix_publish_timestamp_is_ignored():
    assert normalize_publish_date(10**30) is None
