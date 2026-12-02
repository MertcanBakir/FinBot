import logging
import re
from datetime import date, datetime, time
from typing import List, Optional, Set, Tuple
from zoneinfo import ZoneInfo

import httpx
from bs4 import BeautifulSoup, Tag

from app.models.market import EconomicEvent
from app.providers.calendar.base import (
    BaseCalendarProvider,
    CalendarProviderFetchResult,
)
from app.providers.calendar.http_retry import describe_exception, http_get_with_retry
from app.providers.calendar.tracked_events import CANONICAL_EVENT_CODES

logger = logging.getLogger(__name__)

HEADERS = {
    "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
}

MONTH_MAP_EN = {
    "JANUARY": 1, "FEBRUARY": 2, "MARCH": 3, "APRIL": 4, "MAY": 5, "JUNE": 6,
    "JULY": 7, "AUGUST": 8, "SEPTEMBER": 9, "OCTOBER": 10, "NOVEMBER": 11, "DECEMBER": 12,
    "JAN": 1, "FEB": 2, "MAR": 3, "APR": 4, "JUN": 6,
    "JUL": 7, "AUG": 8, "SEP": 9, "OCT": 10, "NOV": 11, "DEC": 12
}


class FedCalendarProvider(BaseCalendarProvider):
    provider_id: str = "FED"
    provider_name: str = "Federal Reserve FOMC Calendar"
    url: str = "https://www.federalreserve.gov/monetarypolicy/fomccalendars.htm"
    release_url: str = "https://www.federalreserve.gov/newsevents/{year}-{month}.htm"

    @staticmethod
    def _scheduled_releases(html: str, year: int, month: int, url: str):
        """Read the dated release entries in the Fed monthly calendar."""
        soup = BeautifulSoup(html, "html.parser")
        content = soup.find("main") or soup.find(id="content") or soup
        lines = [s.strip() for s in content.get_text("\n").splitlines() if s.strip()]
        if not any("Calendar" in line for line in lines) or not any(
            "Statistical Releases" in line for line in lines
        ):
            raise ValueError("Fed monthly calendar structure not recognized")
        clock = re.compile(r"^\d{1,2}:\d{2}\s*(?:a\.m\.|p\.m\.|AM|PM)$", re.I)
        day = re.compile(r"^\d{1,2}$")
        targets = {
            "FOMC Minutes": ("Fed FOMC Tutanakları", "US_FOMC_MINUTES"),
            "G.17 - Industrial Production and Capacity Utilization": ("ABD Sanayi Üretimi", "US_INDUSTRIAL_PRODUCTION"),
        }
        results = []
        for index, title in enumerate(lines):
            if title not in targets:
                continue
            # Fed calendar displays time, title, optional meeting description, then day(s).
            time_text = next((s for s in reversed(lines[max(0, index - 4):index]) if clock.fullmatch(s)), None)
            day_text = next((s for s in lines[index + 1:index + 6] if day.fullmatch(s)), None)
            if not time_text or not day_text:
                raise ValueError(f"Fed monthly calendar entry missing date or time: {title}")
            hour = datetime.strptime(time_text.upper().replace(".", ""), "%I:%M %p").time()
            name, code = targets[title]
            meeting = next((s for s in lines[index + 1:index + 6] if s.startswith("Meeting of ")), None)
            ref = f"{year}-{month:02d}"
            if meeting and code == "US_FOMC_MINUTES":
                meeting_month = next((number for label, number in MONTH_MAP_EN.items()
                                      if meeting.upper().startswith(f"MEETING OF {label} ")), None)
                meeting_year = year - 1 if meeting_month and meeting_month > month else year
                ref = f"{meeting_year}:{meeting}"
            results.append((name, code, datetime.combine(date(year, month, int(day_text)), hour), ref, url))
        return results

    def __init__(self, timeout: float = 10.0):
        self.timeout = timeout

    async def fetch_events(self, start: datetime, end: datetime) -> CalendarProviderFetchResult:
        tz_ny = ZoneInfo("America/New_York")
        tz_tr = ZoneInfo("Europe/Istanbul")

        if start.tzinfo is None:
            start = start.replace(tzinfo=tz_tr)
        else:
            start = start.astimezone(tz_tr)
        if end.tzinfo is None:
            end = end.replace(tzinfo=tz_tr)
        else:
            end = end.astimezone(tz_tr)

        events: List[EconomicEvent] = []
        warnings: List[str] = []
        structure_validated = False
        observed_candidate_count = 0
        candidate_count = 0
        malformed_count = 0
        release_candidates = []

        years_to_search: Set[int] = {start.year, end.year}

        try:
            async with httpx.AsyncClient(timeout=self.timeout, follow_redirects=True, headers=HEADERS) as client:
                res = await http_get_with_retry(client, self.url)
                res.raise_for_status()

                soup = BeautifulSoup(res.text, "html.parser")

                panels = soup.find_all(class_=re.compile(r"panel", re.I))
                matched_panels: List[Tuple[int, Tag]] = []

                for p in panels:
                    heading = p.find(class_=re.compile(r"panel-heading|heading", re.I))
                    heading_text = heading.get_text(" ", strip=True) if heading else ""
                    for yr in years_to_search:
                        if str(yr) in heading_text and "FOMC" in heading_text.upper():
                            matched_panels.append((yr, p))

                if not matched_panels:
                    warnings.append(f"{self.provider_name} sayfa yapısı doğrulanamadı (FOMC yıl panelleri bulunamadı)")
                    return CalendarProviderFetchResult(
                        events=events,
                        warnings=warnings,
                        structure_validated=False,
                        observed_candidate_count=0,
                        candidate_count=0,
                        malformed_count=0
                    )

                structure_validated = True

                for yr, panel in matched_panels:
                    # Select only elements with the exact 'fomc-meeting' CSS class
                    raw_meetings = panel.select(".fomc-meeting")
                    meetings = [
                        el for el in raw_meetings
                        if isinstance(el, Tag) and "fomc-meeting" in el.get("class", [])
                    ]

                    if not meetings:
                        continue

                    for ordinal, m in enumerate(meetings, start=1):
                        observed_candidate_count += 1
                        month_elem = m.find(class_=re.compile(r"month", re.I))
                        date_elem = m.find(class_=re.compile(r"date", re.I))

                        if not month_elem or not date_elem:
                            malformed_count += 1
                            warnings.append(f"{self.provider_name}: FOMC toplantı satırında ay veya gün elementi eksik ({yr}, sıra {ordinal})")
                            continue

                        raw_month = month_elem.get_text(" ", strip=True)
                        raw_date = date_elem.get_text(" ", strip=True)

                        # Clean asterisks / footnotes: e.g. "17-18*" -> "17-18"
                        clean_date = re.sub(r"[^\d\-/\s]", "", raw_date).strip()

                        decision_day: Optional[int] = None
                        decision_month_str: str = raw_month

                        if "-" in clean_date:
                            parts = clean_date.split("-")
                            try:
                                decision_day = int(parts[-1].strip())
                            except ValueError:
                                pass
                        else:
                            try:
                                decision_day = int(clean_date.strip())
                            except ValueError:
                                pass

                        if "/" in raw_month:
                            month_parts = raw_month.split("/")
                            decision_month_str = month_parts[-1].strip()

                        month_upper = decision_month_str.upper().strip()
                        month_num = MONTH_MAP_EN.get(month_upper)

                        if not month_num or decision_day is None:
                            malformed_count += 1
                            warnings.append(f"{self.provider_name}: '{raw_month} {raw_date}' ({yr}) için tarih ayrıştırılamadı")
                            continue

                        try:
                            # Policy announcement time: 14:00 America/New_York
                            decision_date = date(yr, month_num, decision_day)
                            dt_ny = datetime.combine(decision_date, time(14, 0), tzinfo=tz_ny)
                            dt_tr = dt_ny.astimezone(tz_tr)

                            if start <= dt_tr <= end:
                                candidate_count += 1
                                std_name = "Fed Faiz Kararı (FOMC)"
                                ev_code = CANONICAL_EVENT_CODES.get(std_name, "US_FOMC")
                                source_id = f"FED:US_FOMC:{yr}-N{ordinal:02d}"

                                events.append(EconomicEvent(
                                    name=std_name,
                                    country="US",
                                    scheduled_at=dt_ny.isoformat(),
                                    scheduled_at_istanbul=dt_tr.isoformat(),
                                    source="Federal Reserve",
                                    provider_id=self.provider_id,
                                    event_code=ev_code,
                                    reference_period=f"{yr}-{month_num:02d}",
                                    source_event_id=source_id,
                                    source_url=self.url
                                ))
                        except Exception as e:
                            malformed_count += 1
                            warnings.append(f"{self.provider_name}: '{raw_month} {raw_date}' için tarih oluşturulamadı: {describe_exception(e)}")
                            continue

                # Upcoming minutes and G.17 releases are published in monthly calendars.
                months = {(start.year, start.month), (end.year, end.month)}
                cursor_year, cursor_month = start.year, start.month
                while (cursor_year, cursor_month) <= (end.year, end.month):
                    months.add((cursor_year, cursor_month))
                    cursor_year, cursor_month = (cursor_year + 1, 1) if cursor_month == 12 else (cursor_year, cursor_month + 1)
                for year, month in sorted(months):
                    month_url = self.release_url.format(year=year, month=date(year, month, 1).strftime("%B").lower())
                    try:
                        monthly = await http_get_with_retry(client, month_url)
                        monthly.raise_for_status()
                        release_candidates.extend(self._scheduled_releases(monthly.text, year, month, month_url))
                    except httpx.HTTPStatusError as exc:
                        # A future monthly news calendar can legitimately be unpublished;
                        # FOMC meetings are fetched from the separate annual schedule.
                        if exc.response.status_code == 404 and (year, month) > (start.year, start.month):
                            continue
                        warnings.append(f"Fed monthly calendar {year}-{month:02d} unavailable: {describe_exception(exc)}")
                    except Exception as exc:
                        warnings.append(f"Fed monthly calendar {year}-{month:02d} unavailable: {describe_exception(exc)}")

                for name, code, naive_dt, ref, url in release_candidates:
                    observed_candidate_count += 1
                    dt_ny = naive_dt.replace(tzinfo=tz_ny)
                    dt_tr = dt_ny.astimezone(tz_tr)
                    if start <= dt_tr <= end:
                        candidate_count += 1
                        events.append(EconomicEvent(
                            name=name, country="US", scheduled_at=dt_ny.isoformat(),
                            scheduled_at_istanbul=dt_tr.isoformat(), source="Federal Reserve",
                            provider_id=self.provider_id, event_code=code,
                            reference_period=ref, source_event_id=f"FED:{code}:{ref}", source_url=url,
                        ))


        except httpx.HTTPError as http_err:
            msg = f"{self.provider_name} HTTP isteği başarısız: {describe_exception(http_err)}"
            logger.warning(msg)
            warnings.append(msg)
        except Exception as e:
            msg = f"{self.provider_name} beklenmeyen hata: {describe_exception(e)}"
            logger.warning(msg)
            warnings.append(msg)

        events.sort(key=lambda x: datetime.fromisoformat(x.scheduled_at_istanbul))
        return CalendarProviderFetchResult(
            events=events,
            warnings=warnings,
            structure_validated=structure_validated,
            observed_candidate_count=observed_candidate_count,
            candidate_count=candidate_count,
            malformed_count=malformed_count
        )
