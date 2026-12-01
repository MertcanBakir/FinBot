import argparse
import logging
import sys
from datetime import datetime
from typing import Any, List, Optional

from app.core.database import get_db_connection
from app.core.error_sanitization import contains_sensitive_price_error
from app.models.job_tracking import JobRunContext, JobRunSpecification
from app.models.nasdaq_prices import (
    NasdaqPricesJobResult,
)
from app.providers.nasdaq.yahoo_nasdaq_provider import (
    YahooNasdaqCalendarError,
    YahooNasdaqPriceFetchError,
    YahooNasdaqPriceProvider,
)
from app.services.job_tracking.adapters.nasdaq_adapter import (
    NasdaqPricesResultAdapter,
)
from app.services.job_tracking.notification.policy import JobNotificationRule
from app.services.job_tracking.notification.renderer import (
    NasdaqPricesEmailRenderer,
)
from app.services.job_tracking.runner import TrackedJobRunner
from app.services.notifications.email_service import EmailService
from app.services.prices.market_benchmarks import capture_benchmark
from app.services.prices.nasdaq_prices_service import (
    NasdaqPricesService,
)
from app.use_cases.prices.nasdaq_price import (
    execute_nasdaq_price_refresh as _execute_nasdaq_prices_job,
)

logger = logging.getLogger(__name__)


def sanitize_error_message(exc: Exception) -> str:
    """Convert raw exception into a clean, safe, secret-free message."""
    if not exc:
        return "Bilinmeyen bir hata oluştu."
    msg = str(exc)

    lower_msg = msg.lower()
    if contains_sensitive_price_error(msg, include_cookies=True):
        return "Veritabanı veya servis erişim hatası."

    if isinstance(exc, (ValueError, RuntimeError, YahooNasdaqCalendarError, YahooNasdaqPriceFetchError)):
        if "Safety check failed" in msg:
            return msg
        if "Catalog validation failed" in msg:
            return msg
        if "No active NASDAQ" in msg or "Completeness safety check failed" in msg:
            return msg
        if "Failed to query NASDAQ calendar" in msg:
            return "NASDAQ takvim servisi sorgulanamadı."
        if "Failed to download NASDAQ" in msg:
            return "Yahoo Finance veri indirme servisi hatası."

    if "timeout" in lower_msg or "timed out" in lower_msg:
        return "Bağlantı zaman aşımına uğradı."
    if "connection" in lower_msg or "could not connect" in lower_msg or "unreachable" in lower_msg:
        return "Veritabanı bağlantısı kurulamadı."
    if "transaction" in lower_msg or "rollback" in lower_msg:
        return "Veritabanı işlem (transaction) hatası."
    return "Operasyonel hata oluştu."


def _print_summary(res: NasdaqPricesJobResult) -> None:
    """Print clean CLI execution summary to standard output."""
    mode_str = "DRY RUN" if res.dry_run else "APPLY DB"
    status_str = res.status.upper()

    print(f"Mode: {mode_str}")
    print(f"Status: {status_str}")
    if res.skip_reason:
        print(f"Skip Reason: {res.skip_reason}")
    if res.trading_date:
        print(f"NASDAQ Trading Date: {res.trading_date}")
    if res.execution_window:
        print(f"Execution Window: {res.execution_window}")
    print(f"Duration: {res.duration_seconds:.2f}s")
    print(
        f"Requested Active: {res.requested_active_count} | Response: {res.response_count} | "
        f"Valid: {res.valid_count} | Invalid: {res.invalid_count} | Duplicates: {res.duplicate_count}"
    )
    print(
        f"Matched: {res.matched_count} | Missing: {res.missing_count} | Unmatched: {res.unmatched_count} | "
        f"Prev Close Matched: {res.previous_close_matched_count} | Prev Close Missing: {res.previous_close_missing_count}"
    )
    if res.dry_run:
        print(
            f"Would Insert/Update: {res.inserted_or_updated_count} | "
            f"Would Remain Unchanged: {res.unchanged_count} | "
            f"Would Skip As Older: {res.stale_skipped_count}"
        )
        print(
            f"Would Mark price_not_published: {res.price_not_published_stale_count} | "
            f"Would Mark instrument_inactive: {res.instrument_inactive_stale_count}"
        )
        print("Database writes executed: 0 (dry-run)")
        print("Email delivery executed: 0 (dry-run)")
    else:
        print(
            f"Inserted/Updated: {res.inserted_or_updated_count} | "
            f"Unchanged: {res.unchanged_count} | "
            f"Skipped Older: {res.stale_skipped_count}"
        )
        print(
            f"Marked price_not_published: {res.price_not_published_stale_count} | "
            f"Marked instrument_inactive: {res.instrument_inactive_stale_count}"
        )
        if res.email_status:
            print(f"Email Status: {res.email_status.upper()}")

    if res.error:
        print(f"Error: {res.error}")

    if res.warnings:
        print(f"Warnings ({len(res.warnings)}):")
        for w in res.warnings[:10]:
            print(f"  • {w}")
        if len(res.warnings) > 10:
            print(f"  ... and {len(res.warnings) - 10} more warnings")


def run_job(
    argv: Optional[List[str]] = None,
    provider: Optional[YahooNasdaqPriceProvider] = None,
    service: Optional[NasdaqPricesService] = None,
    email_service: Optional[EmailService] = None,
    reference_time: Optional[datetime] = None,
    db_connection_factory: Optional[Any] = None,
    run_context: Optional[JobRunContext] = None,
) -> NasdaqPricesJobResult:
    parser = argparse.ArgumentParser(
        description="Fetch and synchronize NASDAQ100 stock latest prices from Yahoo Finance to Supabase."
    )
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument(
        "--dry-run",
        action="store_true",
        help="Fetch and calculate pricing/stale metrics without database writes or emails (default).",
    )
    modes.add_argument(
        "--apply-db",
        action="store_true",
        help="Apply verified prices and stale statuses to Supabase in a single transaction and email on partial/failed.",
    )
    parser.add_argument("--no-email", action="store_true", help="Disable email delivery.")
    args = parser.parse_args(argv)
    return execute_tracked_job(
        dry_run=not args.apply_db, no_email=args.no_email,
        provider=provider, service=service, email_service=email_service, reference_time=reference_time, db_connection_factory=db_connection_factory, run_context=run_context,
    )


def execute_tracked_job(
    *,
    dry_run: bool = True,
    no_email: bool = False,
    provider: Optional[YahooNasdaqPriceProvider] = None,
    service: Optional[NasdaqPricesService] = None,
    email_service: Optional[EmailService] = None,
    reference_time: Optional[datetime] = None,
    db_connection_factory: Optional[Any] = None,
    run_context: Optional[JobRunContext] = None,
) -> NasdaqPricesJobResult:


    email_svc = email_service or EmailService()

    runner = TrackedJobRunner(
        spec=JobRunSpecification(
            job_name="nasdaq_latest_prices_job",
            operation_type="prices_sync",
            scope="NASDAQ100",
            provider_code="YAHOO_FINANCE",
        ),
        adapter=NasdaqPricesResultAdapter(),
        renderer=NasdaqPricesEmailRenderer(),
        notification_rule=JobNotificationRule.ALERT_ON_PARTIAL_OR_FAILED,
        email_service=email_svc,
        db_connection_factory=db_connection_factory or get_db_connection,
    )

    def execute(_ctx):
        outcome = _execute_nasdaq_prices_job(
            apply_db=not dry_run,
            provider=provider,
            service=service,
            reference_time=reference_time,
            db_connection_factory=db_connection_factory or get_db_connection,
            sanitize_error_message=sanitize_error_message,
        )
        if not dry_run and outcome.status in ("success", "partial"):
            try:
                capture_benchmark("NASDAQ100", db_connection_factory or get_db_connection, now=reference_time)
            except Exception as exc:
                logger.warning("NASDAQ100 benchmark capture failed (error_type=%s)", type(exc).__name__)
                outcome.warnings.append("NASDAQ100 endeks kapanışı kaydedilemedi.")
                outcome.status = "partial"
        return outcome

    result = runner.run(
        execute,
        dry_run=dry_run,
        no_email=no_email,
        context=run_context,
    )
    _print_summary(result)
    return result

if __name__ == "__main__":
    res = run_job(sys.argv[1:])
    sys.exit(0 if res.status in ("success", "partial", "skipped") else 1)
