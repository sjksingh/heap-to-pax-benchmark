-- PostgreSQL 17 schema (also used as-is for CedarDB, which speaks the Postgres wire protocol)
CREATE TABLE IF NOT EXISTS uk_property_prices (
    transaction_id TEXT PRIMARY KEY,
    price INTEGER,
    date_transacted TIMESTAMPTZ,
    postcode TEXT,
    property_type TEXT,
    new_build BOOLEAN,
    tenure TEXT,
    paon TEXT,
    saon TEXT,
    street TEXT,
    locality TEXT,
    town_city TEXT,
    district TEXT,
    county TEXT,
    ppd_category_type TEXT,
    record_status TEXT
);
