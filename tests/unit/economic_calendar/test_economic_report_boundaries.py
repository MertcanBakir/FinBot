"""Economic report presents every event transition and preserves source warnings."""
import pytest

from app.models.economic_calendar_refresh import (
    EconomicCalendarRefreshJobResult,
    EconomicEventChangeDetail,
    EconomicEventDiff,
    EconomicProviderRefreshOutcome,
)
from app.services.economic_calendar.economic_calendar_refresh_report import (
    _collect_unique_warnings,
    format_datetime_tr,
    format_economic_calendar_refresh_email_html,
    format_economic_calendar_refresh_email_text,
    format_economic_calendar_refresh_subject,
)


@pytest.mark.parametrize('raw,expected',[('', 'Belirtilmedi'),('bad','bad'),('2026-08-17T00:00:00+03:00','17 Ağustos 2026'),('2026-08-17T12:30:00+03:00','17 Ağustos 2026 • 12:30')])
def test_datetime_display(raw,expected):
    assert format_datetime_tr(raw)==expected

def make_result(kind='added',status='success',malformed=False):
    detail=EconomicEventChangeDetail(name='<Event>',country='TR',change_type=kind,old_scheduled_at_istanbul='2026-08-16T11:00:00+03:00',new_scheduled_at_istanbul='2026-08-17T12:00:00+03:00')
    return EconomicCalendarRefreshJobResult(generated_at='invalid' if malformed else '2026-08-17T07:30:00+03:00',coverage_start='bad' if malformed else '2026-08-17',coverage_end='bad' if malformed else '2026-11-17',status=status,sync_action='replaced',state_source='supabase',diff=EconomicEventDiff(added_count=int(kind=='added'),changed_count=int(kind=='changed'),removed_count=int(kind=='removed'),carried_forward_count=int(kind=='carried_forward'),final_event_count=1,details=[detail]),provider_outcomes=[EconomicProviderRefreshOutcome(provider_id='TUIK',provider_name='TÜİK',status='success',event_count=1,carried_forward_count=1,warnings=[' Warning ','Warning'],error='Other')],warnings=['Warning',' '])

@pytest.mark.parametrize('kind',['added','changed','removed','carried_forward'])
@pytest.mark.parametrize('malformed',[False,True])
def test_report_renders_each_transition(kind,malformed):
    result=make_result(kind,malformed=malformed)
    text=format_economic_calendar_refresh_email_text(result)
    html=format_economic_calendar_refresh_email_html(result)
    assert '<Event>' in text
    assert '&lt;Event&gt;' in html
    assert 'Warning' in text
    assert format_economic_calendar_refresh_subject(result)
    assert _collect_unique_warnings(result)==['Warning','Other']

@pytest.mark.parametrize('status,changes,expected',[('success',0,'Güncel'),('success',1,'1 değişiklik'),('success',2,'2 değişiklik'),('partial',0,'Kısmi başarı'),('partial',1,'Kısmi başarı'),('failed',0,'başarısız')])
def test_subject_status_and_change_count(status,changes,expected):
    result=make_result(status=status)
    result.diff.added_count=changes
    assert expected in format_economic_calendar_refresh_subject(result)


def test_database_failure_warning_is_reported_once():
    result=make_result()
    result.database_status='failed'
    result.database_error='timeout'
    assert any('timeout' in w for w in _collect_unique_warnings(result))
    assert 'başarısız' in format_economic_calendar_refresh_subject(result)
