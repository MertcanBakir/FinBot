"""Opt-in resolver tests against a disposable PostgreSQL cluster.

RUN_SNAPSHOT_POSTGRES=1 .venv/bin/python -m pytest --allow-hosts=127.0.0.1 -q tests/integration/test_daily_snapshot_postgres.py
"""
import os
import socket
import subprocess
from datetime import timedelta
from pathlib import Path
from uuid import uuid4

import psycopg
import pytest

from tests.conftest import REPO_ROOT

CONNECT = psycopg.connect

pytestmark = pytest.mark.skipif(os.environ.get('RUN_SNAPSHOT_POSTGRES') != '1', reason='Opt-in local PostgreSQL')


@pytest.fixture(scope='module')
def cluster(tmp_path_factory):
    binaries = Path(os.environ.get('TEST_PG_BIN', '/opt/homebrew/opt/postgresql@17/bin'))
    root = tmp_path_factory.mktemp('daily-snapshot-postgres')
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        port = sock.getsockname()[1]
    subprocess.run([str(binaries / 'initdb'), '-D', str(root / 'db'), '-U', 'postgres', '-A', 'trust', '--no-locale', '-E', 'UTF8'], check=True, capture_output=True)
    subprocess.run([str(binaries / 'pg_ctl'), '-D', str(root / 'db'), '-l', str(root / 'log'), '-o', f"-h 127.0.0.1 -p {port} -c unix_socket_directories=''", '-w', 'start'], check=True, capture_output=True)
    config = dict(host='127.0.0.1', port=port, user='postgres', dbname='postgres')
    try:
        with CONNECT(**config, autocommit=True) as conn:
            conn.execute('''
                CREATE SCHEMA private;
                CREATE TABLE public.portfolios(id uuid PRIMARY KEY, archived_at timestamptz);
                CREATE TABLE public.portfolio_snapshots(
                  id uuid PRIMARY KEY DEFAULT gen_random_uuid(), portfolio_id uuid,
                  snapshot_date date, calculation_version integer, captured_at timestamptz,
                  valuation_status text, total_value_base numeric, warnings jsonb,
                  UNIQUE(portfolio_id, snapshot_date));
                CREATE FUNCTION private.build_portfolio_snapshot(uuid,date) RETURNS jsonb
                  LANGUAGE sql AS $$ SELECT jsonb_build_object('valuation_status','success') $$;
                CREATE FUNCTION private.build_daily_portfolio_snapshot(p uuid,d date) RETURNS jsonb
                  LANGUAGE plpgsql AS $$
                  DECLARE sid uuid; BEGIN
                    INSERT INTO public.portfolio_snapshots(portfolio_id,snapshot_date,calculation_version,captured_at,valuation_status,total_value_base,warnings)
                    VALUES(p,d,3,((d+1)::timestamp + interval '30 minutes') AT TIME ZONE 'Europe/Istanbul','success',100,'[]')
                    ON CONFLICT(portfolio_id,snapshot_date) DO UPDATE SET calculation_version=3,captured_at=EXCLUDED.captured_at,valuation_status='success',total_value_base=100
                    RETURNING id INTO sid;
                    RETURN jsonb_build_object('snapshot_id',sid,'valuation_status','success');
                  END $$;
            ''', prepare=False)
            sql = (REPO_ROOT / 'supabase/migrations/20261206082944_daily_snapshot_at_0030.sql').read_text()
            start = sql.index('CREATE OR REPLACE FUNCTION private.resolve_daily_portfolio_snapshot')
            resolver = sql[start:]
            resolver = resolver.replace("v_local_time time := (pg_catalog.now() at time zone 'Europe/Istanbul')::time;", "v_local_time time := time '00:30';")
            conn.execute(resolver, prepare=False)
        yield config
    finally:
        subprocess.run([str(binaries / 'pg_ctl'), '-D', str(root / 'db'), '-m', 'fast', '-w', 'stop'], check=True, capture_output=True)


@pytest.fixture
def db(cluster):
    with CONNECT(**cluster) as conn:
        portfolio = uuid4()
        conn.execute('INSERT INTO public.portfolios(id) VALUES (%s)', (portfolio,))
        today = conn.execute("SELECT (now() AT TIME ZONE 'Europe/Istanbul')::date").fetchone()[0]
        yield conn, portfolio, today
        conn.rollback()


def resolve(conn, portfolio, day):
    return conn.execute('SELECT private.resolve_daily_portfolio_snapshot(%s,%s)', (portfolio,day)).fetchone()[0]


def test_yesterday_is_created_once_then_reused(db):
    conn, portfolio, today = db
    day = today - timedelta(days=1)
    first, second = resolve(conn, portfolio, day), resolve(conn, portfolio, day)
    assert first['reused'] is False and first['valuation_status'] == 'success'
    assert second['reused'] is True and first['snapshot_id'] == second['snapshot_id']
    assert conn.execute('SELECT count(*) FROM public.portfolio_snapshots WHERE portfolio_id=%s', (portfolio,)).fetchone()[0] == 1


def test_older_missing_day_is_not_created(db):
    conn, portfolio, today = db
    assert resolve(conn, portfolio, today - timedelta(days=2))['valuation_status'] == 'missing'
    assert conn.execute('SELECT count(*) FROM public.portfolio_snapshots WHERE portfolio_id=%s', (portfolio,)).fetchone()[0] == 0


def test_future_and_archived_portfolio_are_rejected(db):
    conn, portfolio, today = db
    with pytest.raises(psycopg.errors.RaiseException, match='portfolio_invalid_snapshot_date'), conn.transaction():
        resolve(conn, portfolio, today + timedelta(days=1))
    conn.execute('UPDATE public.portfolios SET archived_at=now() WHERE id=%s', (portfolio,))
    with pytest.raises(psycopg.errors.RaiseException, match='portfolio_snapshot_portfolio_not_found'), conn.transaction():
        resolve(conn, portfolio, today - timedelta(days=1))
