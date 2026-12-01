INSERT INTO jobs.data_providers (code, name, provider_type, official_source, base_url, is_active)
VALUES ('CENSUS', 'U.S. Census Bureau Economic Indicators', 'economic', true, 'https://www.census.gov', true)
ON CONFLICT (code) DO UPDATE SET
    name = EXCLUDED.name,
    provider_type = EXCLUDED.provider_type,
    official_source = EXCLUDED.official_source,
    base_url = EXCLUDED.base_url,
    is_active = EXCLUDED.is_active;

INSERT INTO notifications.event_importance (event_code, importance) VALUES
    ('US_ECI', 2),
    ('US_RETAIL_SALES', 2),
    ('US_DURABLE_GOODS', 2),
    ('US_HOUSING_STARTS', 2),
    ('US_FOMC_MINUTES', 2),
    ('US_INDUSTRIAL_PRODUCTION', 2)
ON CONFLICT (event_code) DO UPDATE SET importance = EXCLUDED.importance;
