begin;

create table public.market_benchmark_daily (
    series_code text not null check (series_code in ('BIST100', 'NASDAQ100', 'USDTRY')),
    price_date date not null,
    close_value numeric(30,12) not null check (close_value > 0),
    currency text not null check (currency in ('TRY', 'USD')),
    provider_code text not null check (provider_code = 'YAHOO_FINANCE'),
    fetched_at timestamptz not null default now(),
    primary key (series_code, price_date),
    constraint market_benchmark_currency check (
        (series_code in ('BIST100', 'USDTRY') and currency = 'TRY') or
        (series_code = 'NASDAQ100' and currency = 'USD')
    )
);

alter table public.market_benchmark_daily enable row level security;
revoke all on public.market_benchmark_daily from public, anon, authenticated;
grant select on public.market_benchmark_daily to authenticated;
create policy "Authenticated users read benchmark prices"
    on public.market_benchmark_daily for select to authenticated using (true);

commit;
