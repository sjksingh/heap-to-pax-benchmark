-- CrateDB schema — note the FULLTEXT index on `street`, which is what lets
-- MATCH() use Lucene's inverted index instead of a linear scan.
CREATE TABLE uk_property_prices (
    transaction_id STRING PRIMARY KEY,
    price INTEGER,
    date_transacted TIMESTAMP WITH TIME ZONE,
    postcode STRING,
    property_type STRING,
    new_build BOOLEAN,
    tenure STRING,
    paon STRING,
    saon STRING,
    street STRING INDEX USING FULLTEXT WITH (analyzer = 'standard'),
    locality STRING,
    town_city STRING,
    district STRING,
    county STRING,
    ppd_category_type STRING,
    record_status STRING
);
