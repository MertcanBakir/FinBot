# Monthly CPI benchmarks

The `inflation-benchmark-daily.yml` GitHub Actions workflow runs once daily at
16:30 UTC. It writes the US CPI-U all-items, not seasonally adjusted index
(`CUUR0000SA0`, BLS, 1982–84=100) and the Türkiye general CPI index (TÜİK,
2025=100) to `public.inflation_benchmark_monthly`. It does not create daily
observations or assign historical release dates. `first_observed_at` means the
first time FinBot saw the value, not its official publication timestamp.

Configuration in GitHub repository settings:

- Actions secret `SUPABASE_DATABASE_URL`: existing Supabase transaction pooler DSN.
- Actions secret `TUIK_API_KEY`: personal API key from the TÜİK Data Portal after SMS verification.
- Actions secrets `EMAIL_USER`, `EMAIL_APP_PASSWORD`, `EMAIL_TO`: existing
  FinBot alert mail settings. Partial and failed runs send an alert through the
  shared tracked job runner. Local `--no-email` explicitly disables alerts.
- The verified 2025=100 general index level series key
  `TR.M.TUFE.1._Z.2025.2026_01._Z.0.F_TFE` is configured in the provider.
  `TUIK_CPI_SERIES_KEY` may optionally override it when TÜİK changes the
  series revision. Verify the replacement against the dataflow metadata first.

The TÜİK job deliberately fails if the API key is missing.
The two providers run independently: one may still save data if the other
fails. The workflow exits unsuccessfully if either provider fails, and records
both outcomes in the central job tracking tables. Manual `workflow_dispatch`
can retry it. Keep the API key out of logs and commits.

The first successful execution populates observations from 2020 onward. New
observations and revisions update by `(series_code, reference_month)` without
resetting `first_observed_at`. Consumers must avoid comparing different
`base_period` values as a single index series.
