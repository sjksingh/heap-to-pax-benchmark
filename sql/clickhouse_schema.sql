-- ClickHouse schema — MergeTree, ordered by (town_city, date_transacted) since
-- that's the sort key our aggregation query benefits from.
CREATE TABLE uk_property_prices (
    transaction_id String,
    price UInt32,
    date_transacted DateTime,
    postcode String,
    property_type String,
    new_build String,
    tenure String,
    paon String,
    saon String,
    street String,
    locality String,
    town_city String,
    district String,
    county String,
    ppd_category_type String,
    record_status String
) ENGINE = MergeTree()
ORDER BY (town_city, date_transacted);
