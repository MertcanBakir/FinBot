"""Monthly CPI persistence; retain the first observation timestamp on revisions."""


def save_monthly_indices(conn, series_code, provider_code, base_period, observations):
    if not observations:
        return 0
    with conn.cursor() as cursor:
        cursor.executemany(
            """insert into public.inflation_benchmark_monthly
               (series_code, reference_month, index_value, base_period, provider_code)
               values (%s, %s, %s, %s, %s)
               on conflict (series_code, reference_month) do update
               set index_value = excluded.index_value,
                   base_period = excluded.base_period,
                   fetched_at = now()
               where public.inflation_benchmark_monthly.index_value is distinct from excluded.index_value
                  or public.inflation_benchmark_monthly.base_period is distinct from excluded.base_period""",
            [(series_code, month, value, base_period, provider_code) for month, value in observations],
        )
        return max(cursor.rowcount, 0)
