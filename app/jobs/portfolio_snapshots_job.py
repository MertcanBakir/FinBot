import argparse
import logging
from datetime import date, datetime, timedelta, timezone
from typing import Any, List, Optional
from uuid import UUID
from zoneinfo import ZoneInfo

from app.core.database import get_db_connection
from app.models.job_tracking import JobRunContext, JobRunSpecification
from app.models.portfolio_snapshots import (
    PortfolioSnapshotFailure,
    PortfolioSnapshotJobResult,
)
from app.repositories.portfolio_snapshot_repository import PortfolioSnapshotRepository
from app.services.job_tracking.adapters.portfolio_snapshot_adapter import (
    PortfolioSnapshotResultAdapter,
)
from app.services.job_tracking.notification.policy import JobNotificationRule
from app.services.job_tracking.notification.renderer import (
    PortfolioSnapshotEmailRenderer,
)
from app.services.job_tracking.runner import TrackedJobRunner
from app.services.notifications.email_service import EmailService
from app.services.portfolio.portfolio_snapshots_report import (
    mask_portfolio_id,
)

logger = logging.getLogger(__name__)

SAFE_SNAPSHOT_ERRORS = {
    "portfolio_instrument_price_missing": "Açık pozisyonlardan en az birinin güncel fiyatı bulunamadı.",
    "portfolio_fx_price_missing": "Portföy değerlemesi için USD/TRY kuru bulunamadı.",
    "portfolio_invalid_snapshot_date": "Snapshot tarihi boş veya gelecekte.",
    "portfolio_snapshot_portfolio_not_found": "Portföy bulunamadı veya arşivlenmiş.",
}


def classify_snapshot_error(exc: Exception) -> tuple[str, str]:
    diag = getattr(exc, "diag", None)
    raw = getattr(diag, "message_primary", None) or str(exc)
    for code, message in SAFE_SNAPSHOT_ERRORS.items():
        if code in raw:
            return code, message
    return "portfolio_snapshot_unexpected_error", "Snapshot güvenli biçimde oluşturulamadı."


def _find_missing_price_symbols(portfolio_id: UUID, snapshot_date: date) -> List[str]:
    try:
        with get_db_connection() as conn:
            return PortfolioSnapshotRepository.find_missing_price_symbols(conn, portfolio_id, snapshot_date)
    except Exception as exc:
        logger.warning(
            "Missing-price diagnosis failed (portfolio_id=%s, error_type=%s)",
            portfolio_id,
            type(exc).__name__,
        )
        return []


def _finish_result(result: PortfolioSnapshotJobResult, started_at: datetime) -> None:
    finished_at = datetime.now(timezone.utc)
    result.finished_at = finished_at.isoformat()
    result.duration_seconds = max(0.0, (finished_at - started_at).total_seconds())


def run_job(
    argv: Optional[List[str]] = None,
    email_service: Optional[EmailService] = None,
    db_connection_factory: Optional[Any] = None,
) -> PortfolioSnapshotJobResult:
    parser = argparse.ArgumentParser(description="Build daily portfolio snapshots")
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--dry-run", action="store_true")
    modes.add_argument("--apply-db", action="store_true")
    parser.add_argument("--snapshot-date", type=date.fromisoformat)
    parser.add_argument("--no-email", action="store_true")
    args = parser.parse_args(argv)
    return execute_tracked_job(
        dry_run=not args.apply_db,
        no_email=args.no_email,
        snapshot_date=args.snapshot_date,
        email_service=email_service,
        db_connection_factory=db_connection_factory,
    )


def execute_tracked_job(
    *,
    dry_run: bool = True,
    no_email: bool = False,
    snapshot_date: date | None = None,
    email_service: EmailService | None = None,
    db_connection_factory: Any | None = None,
    run_context: JobRunContext | None = None,
) -> PortfolioSnapshotJobResult:
    email_svc = email_service or EmailService()

    runner = TrackedJobRunner(
        spec=JobRunSpecification(
            job_name="portfolio_snapshots_job",
            operation_type="portfolio_snapshot",
            scope="PORTFOLIO",
            provider_code=None,
        ),
        adapter=PortfolioSnapshotResultAdapter(),
        renderer=PortfolioSnapshotEmailRenderer(),
        notification_rule=JobNotificationRule.ALERT_ON_PARTIAL_OR_FAILED,
        email_service=email_svc,
        db_connection_factory=db_connection_factory or get_db_connection,
    )

    return runner.run(
        lambda _ctx: _execute_portfolio_snapshots_job(
            args=argparse.Namespace(apply_db=not dry_run, snapshot_date=snapshot_date),
        ),
        dry_run=dry_run,
        no_email=no_email,
        context=run_context,
    )


def _execute_portfolio_snapshots_job(
    args: argparse.Namespace,
) -> PortfolioSnapshotJobResult:
    started_at = datetime.now(timezone.utc)
    dry_run = not args.apply_db
    target = args.snapshot_date or (
        datetime.now(ZoneInfo("Europe/Istanbul")).date() - timedelta(days=1)
    )
    result = PortfolioSnapshotJobResult(
        status="success",
        snapshot_date=target,
        dry_run=dry_run,
        started_at=started_at.isoformat(),
    )

    try:
        with get_db_connection() as conn:
            portfolio_ids = PortfolioSnapshotRepository.list_active_portfolio_ids(conn)
        result.requested_count = len(portfolio_ids)

        for portfolio_id in portfolio_ids:
            try:
                with get_db_connection() as conn:
                    payload = PortfolioSnapshotRepository.resolve_daily_snapshot(conn, portfolio_id, target)
                    if dry_run:
                        conn.rollback()
                    else:
                        conn.commit()
                if payload.get("valuation_status") == "missing":
                    result.missing_snapshot_count += 1
                    result.warnings.append(
                        f"{mask_portfolio_id(portfolio_id)}: İstenen gün içinde kaydedilmiş "
                        "snapshot yok; güncel değerlerle geçmiş kayıt oluşturulmadı."
                    )
                    continue
                result.completed_count += 1
                if payload.get("reused", False):
                    result.reused_count += 1
                elif not dry_run:
                    result.database_write_executed = True
                if payload.get("valuation_status") == "partial":
                    result.partial_count += 1
                    for warning in payload.get("warnings") or []:
                        safe_warning = f"{mask_portfolio_id(portfolio_id)}: {warning}"
                        if safe_warning not in result.warnings:
                            result.warnings.append(safe_warning)
            except Exception as exc:
                code, safe_message = classify_snapshot_error(exc)
                missing_symbols = (
                    _find_missing_price_symbols(portfolio_id, target)
                    if code == "portfolio_instrument_price_missing"
                    else []
                )
                logger.error(
                    "Portfolio snapshot failed (portfolio_id=%s, error_code=%s, error_type=%s)",
                    portfolio_id,
                    code,
                    type(exc).__name__,
                )
                result.failed_count += 1
                result.failures.append(
                    PortfolioSnapshotFailure(
                        portfolio_id=portfolio_id,
                        code=code,
                        message=safe_message,
                        missing_symbols=missing_symbols,
                    )
                )
                result.errors.append(
                    f"Portfolio {mask_portfolio_id(portfolio_id)}: {safe_message}"
                )

        if result.failed_count:
            result.status = "failed" if result.completed_count == 0 else "partial"
        elif result.partial_count or result.missing_snapshot_count:
            result.status = "partial"

        _finish_result(result, started_at)
        return result
    except Exception as exc:
        logger.error("Snapshot job failed before processing (error_type=%s)", type(exc).__name__)
        result.status = "failed"
        result.errors.append("Portföy listesi güvenli biçimde okunamadı")
        result.failures.append(
            PortfolioSnapshotFailure(
                code="portfolio_list_read_failed",
                message="Portföy listesi güvenli biçimde okunamadı.",
            )
        )
        _finish_result(result, started_at)
        return result


def main() -> None:
    result = run_job()
    print(f"Mode: {'DRY RUN' if result.dry_run else 'APPLY DB'}")
    print(f"Status: {result.status.upper()} | Snapshot Date: {result.snapshot_date}")
    print(
        f"Requested: {result.requested_count} | Completed: {result.completed_count} | "
        f"Partial: {result.partial_count} | Failed: {result.failed_count} | "
        f"Reused: {result.reused_count} | Missing Snapshot: {result.missing_snapshot_count}"
    )
    raise SystemExit(1 if result.status == "failed" else 0)


if __name__ == "__main__":
    main()
