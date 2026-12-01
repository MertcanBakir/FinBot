begin;

create table public.inflation_benchmark_monthly (
    series_code text not null check (series_code in ('US_CPI', 'TR_CPI')),
    reference_month date not null check (extract(day from reference_month) = 1),
    index_value numeric(30,12) not null check (index_value > 0),
    base_period text not null,
    provider_code text not null check (provider_code in ('BLS', 'TUIK')),
    first_observed_at timestamptz not null default now(),
    fetched_at timestamptz not null default now(),
    primary key (series_code, reference_month),
    constraint inflation_benchmark_source check (
        (series_code = 'US_CPI' and provider_code = 'BLS') or
        (series_code = 'TR_CPI' and provider_code = 'TUIK')
    )
);

alter table public.inflation_benchmark_monthly enable row level security;
revoke all on public.inflation_benchmark_monthly from public, anon, authenticated;
grant select on public.inflation_benchmark_monthly to authenticated;
create policy "Authenticated users read inflation benchmarks"
    on public.inflation_benchmark_monthly for select to authenticated using (true);

commit;
