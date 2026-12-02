"""Official monthly CPI index feeds (BLS and TURKSTAT SDMX)."""

import re
import xml.etree.ElementTree as ET
from datetime import date
from decimal import Decimal

import httpx

BLS_URL = "https://api.bls.gov/publicAPI/v1/timeseries/data/"
TUIK_TOKEN_URL = "https://giris.tuik.gov.tr/realms/web/protocol/openid-connect/token"
TUIK_DATA_URL = "https://nsiws.tuik.gov.tr/rest/data/TR,DF_TUFE_SDMX_TT10,1.0"
TUIK_GENERAL_CPI_KEY = "TR.M.TUFE.1._Z.2025.2026_01._Z.0.F_TFE"
SDMX_GENERIC = "{http://www.sdmx.org/resources/sdmxml/schemas/v2_1/data/generic}"


def _positive(raw):
    value = Decimal(str(raw))
    if not value.is_finite() or value <= 0:
        raise ValueError("Invalid CPI index value")
    return value


def fetch_us_cpi(client: httpx.Client, start_year: int, end_year: int):
    response = client.post(
        BLS_URL,
        json={"seriesid": ["CUUR0000SA0"], "startyear": str(start_year), "endyear": str(end_year)},
    )
    response.raise_for_status()
    payload = response.json()
    if payload.get("status") != "REQUEST_SUCCEEDED":
        raise ValueError("BLS request failed")
    results = payload.get("Results", [])
    if isinstance(results, dict):
        series = results.get("series", [])
    elif isinstance(results, list) and len(results) == 1:
        series = results[0].get("series", [])
    else:
        series = []
    if len(series) != 1 or series[0].get("seriesID") != "CUUR0000SA0":
        raise ValueError("Unexpected BLS series")
    observations = []
    for row in series[0].get("data", []):
        period = row.get("period", "")
        if re.fullmatch(r"M(0[1-9]|1[0-2])", period):
            # BLS uses '-' with footnote X for months it could not publish.
            # Keep the historical gap; never manufacture a CPI index level.
            if row.get("value") == "-" and any(
                footnote.get("code") == "X" for footnote in row.get("footnotes", [])
            ):
                continue
            observations.append((date(int(row["year"]), int(period[1:]), 1), _positive(row["value"])))
    if not observations:
        raise ValueError("BLS CPI response is empty")
    return sorted(observations)


def fetch_tr_cpi(client: httpx.Client, api_key: str, series_key: str, start_month: str):
    if not api_key or not series_key or not re.fullmatch(r"[A-Za-z0-9_+.-]+", series_key):
        raise ValueError("TUIK API key or validated series key is missing")
    token_response = client.post(
        TUIK_TOKEN_URL,
        data={"grant_type": "password", "client_id": "nsi-ws-consumer", "api_key": api_key},
    )
    token_response.raise_for_status()
    token = token_response.json().get("access_token")
    if not token:
        raise ValueError("TUIK token is missing")
    response = client.get(
        f"{TUIK_DATA_URL}/{series_key}",
        params={"startPeriod": start_month},
        headers={"Authorization": f"Bearer {token}"},
    )
    response.raise_for_status()
    root = ET.fromstring(response.content)
    series = root.findall(f".//{SDMX_GENERIC}Series")
    if len(series) != 1:
        raise ValueError("TUIK CPI response is empty or ambiguous")
    values = [entry.get("value") for entry in series[0].findall(f"./{SDMX_GENERIC}SeriesKey/{SDMX_GENERIC}Value")]
    if values != series_key.split("."):
        raise ValueError("Unexpected TUIK CPI series")
    observations = []
    for obs in series[0].findall(f"./{SDMX_GENERIC}Obs"):
        time = obs.find(f"{SDMX_GENERIC}ObsDimension")
        value = obs.find(f"{SDMX_GENERIC}ObsValue")
        period = time.get("value", "") if time is not None else ""
        if not re.fullmatch(r"\d{4}-(0[1-9]|1[0-2])", period):
            raise ValueError("Unexpected TUIK observation period")
        if value is None:
            raise ValueError("TUIK CPI observation value is missing")
        observations.append((date.fromisoformat(period + "-01"), _positive(value.get("value"))))
    if not observations or len({month for month, _ in observations}) != len(observations):
        raise ValueError("TUIK CPI response is empty or ambiguous")
    return sorted(observations)
