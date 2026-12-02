"""U.S. Census Bureau economic indicator release calendar."""

import logging
import re
from datetime import datetime
from urllib.parse import urljoin
from zoneinfo import ZoneInfo

import httpx
from bs4 import BeautifulSoup

from app.models.market import EconomicEvent
from app.providers.calendar.base import (
    BaseCalendarProvider,
    CalendarProviderFetchResult,
)
from app.providers.calendar.http_retry import describe_exception, http_get_with_retry

logger = logging.getLogger(__name__)

CALENDAR_URL = "https://www.census.gov/economic-indicators/calendar-listview-{year}.html"
CURRENT_CALENDAR_URL = "https://www.census.gov/economic-indicators/calendar-listview.html"
TRACKED = {
    "Advance Monthly Sales for Retail and Food Services": ("ABD Perakende Satışlar", "US_RETAIL_SALES"),
    "Advance Report on Durable Goods--Manufacturers' Shipments, Inventories, and Orders": ("ABD Dayanıklı Mal Siparişleri", "US_DURABLE_GOODS"),
    "New Residential Construction (Building Permits, Housing Starts, and Housing Completions)": ("ABD Konut Başlangıçları ve İzinleri", "US_HOUSING_STARTS"),
}


class CensusCalendarProvider(BaseCalendarProvider):
    provider_id = "CENSUS"
    provider_name = "U.S. Census Bureau Economic Indicators"

    def __init__(self, timeout: float = 12.0):
        self.timeout = timeout

    async def fetch_events(self, start: datetime, end: datetime) -> CalendarProviderFetchResult:
        ny = ZoneInfo("America/New_York")
        tr = ZoneInfo("Europe/Istanbul")
        start = start.replace(tzinfo=tr) if start.tzinfo is None else start.astimezone(tr)
        end = end.replace(tzinfo=tr) if end.tzinfo is None else end.astimezone(tr)
        events = []
        warnings = []
        observed = candidate = malformed = 0
        validated = False
        async with httpx.AsyncClient(timeout=self.timeout, follow_redirects=True) as client:
            for year in range(start.year, end.year + 1):
                url = CALENDAR_URL.format(year=year)
                try:
                    response = await http_get_with_retry(client, url)
                    response.raise_for_status()
                    soup = BeautifulSoup(response.text, "html.parser")
                    tables = [table for table in soup.find_all("table") if
                              "indicator" in table.get_text(" ", strip=True).lower() and
                              "release date" in table.get_text(" ", strip=True).lower()]
                    if not tables:
                        # The current year is published at an unversioned URL before
                        # its year-specific page becomes available.
                        current = await http_get_with_retry(client, CURRENT_CALENDAR_URL)
                        current.raise_for_status()
                        current_soup = BeautifulSoup(current.text, "html.parser")
                        year_heading = current_soup.find(string=re.compile(rf"\b{year}\s+Economic Indicator Calendar\b"))
                        if year_heading:
                            tables = [table for table in current_soup.find_all("table") if
                                      "indicator" in table.get_text(" ", strip=True).lower() and
                                      "release date" in table.get_text(" ", strip=True).lower()]
                            if tables:
                                url = CURRENT_CALENDAR_URL
                        if not tables:
                            warnings.append(f"Census {year}: release schedule table not found")
                            continue
                    validated = True
                    for table in tables:
                        for row in table.find_all("tr"):
                            cells = row.find_all(["td", "th"], recursive=False)
                            if len(cells) < 4:
                                continue
                            title = cells[0].get_text(" ", strip=True)
                            normalized_title = re.sub(r"\s+", " ", title).replace("’", "'").replace("–", "-")
                            matched = TRACKED.get(normalized_title)
                            if matched is None:
                                continue
                            observed += 1
                            date_text = cells[1].get_text(" ", strip=True)
                            time_text = cells[2].get_text(" ", strip=True)
                            period = cells[3].get_text(" ", strip=True)
                            try:
                                clean = re.sub(r"\s+", " ", f"{date_text} {time_text}").strip()
                                dt_ny = datetime.strptime(clean, "%B %d, %Y %I:%M %p").replace(tzinfo=ny)
                                dt_tr = dt_ny.astimezone(tr)
                                if not start <= dt_tr <= end:
                                    continue
                                candidate += 1
                                name, code = matched
                                # The covered period remains stable if the publication date changes.
                                ref = period or None
                                source_id = f"CENSUS:{code}:{ref}" if ref else None
                                link = cells[0].find("a", href=True)
                                events.append(EconomicEvent(
                                    name=name, country="US", scheduled_at=dt_ny.isoformat(),
                                    scheduled_at_istanbul=dt_tr.isoformat(), source="CENSUS",
                                    provider_id=self.provider_id, event_code=code,
                                    reference_period=ref, source_event_id=source_id,
                                    source_url=urljoin(url, link["href"]) if link else url,
                                ))
                            except ValueError:
                                malformed += 1
                                warnings.append(f"Census {year}: invalid schedule date for {title}: {date_text} {time_text}")
                except Exception as exc:
                    warnings.append(f"Census {year} unavailable: {describe_exception(exc)}")
                    logger.warning("Census calendar fetch failed for %s: %s", year, type(exc).__name__)
        events.sort(key=lambda ev: ev.scheduled_at_istanbul)
        return CalendarProviderFetchResult(
            events=events, warnings=warnings, structure_validated=validated,
            observed_candidate_count=observed, candidate_count=candidate, malformed_count=malformed,
        )
