-- Filter the slim Open Food Facts extract down to the published set (EU-27 + UK, valid GTIN,
-- complete and consistent nutrition, a name), report how many products each step keeps, and write
-- the tab-separated input for the packer.
-- Run from data/:  duckdb -no-agent < ../extract.sql
--
-- Source: Open Food Facts (https://world.openfoodfacts.org), database under ODbL 1.0, contents DbCL 1.0.

CREATE OR REPLACE MACRO nut(list, key) AS
    list_extract(list_transform(list_filter(list, lambda x: x.name = key), lambda x: x."100g"), 1);

-- EU-27 + UK, as Open Food Facts country tags (both spellings where OFF has two).
CREATE OR REPLACE TABLE eu_uk(tag VARCHAR);
INSERT INTO eu_uk VALUES
 ('en:austria'),('en:belgium'),('en:bulgaria'),('en:croatia'),('en:cyprus'),('en:czech-republic'),
 ('en:czechia'),('en:denmark'),('en:estonia'),('en:finland'),('en:france'),('en:germany'),('en:greece'),
 ('en:hungary'),('en:ireland'),('en:italy'),('en:latvia'),('en:lithuania'),('en:luxembourg'),('en:malta'),
 ('en:netherlands'),('en:poland'),('en:portugal'),('en:romania'),('en:slovakia'),('en:slovenia'),
 ('en:spain'),('en:sweden'),('en:united-kingdom');

CREATE OR REPLACE TABLE p AS
SELECT
    code,
    countries_tags,
    coalesce(obsolete, false) AS obsolete,
    coalesce(unique_scans_n, 0) AS scans,
    trim(coalesce(
        list_extract(list_transform(list_filter(product_name, lambda x: x.lang = 'main'), lambda x: x."text"), 1),
        list_extract(list_transform(list_filter(product_name, lambda x: x.lang = 'en'), lambda x: x."text"), 1),
        list_extract(list_transform(product_name, lambda x: x."text"), 1), '')) AS name,
    trim(coalesce(split_part(brands, ',', 1), '')) AS brand,
    coalesce(nut(nut, 'energy-kcal'), nut(nut, 'energy-kj') / 4.184, nut(nut, 'energy') / 4.184) AS kcal,
    nut(nut, 'proteins') AS protein,
    nut(nut, 'carbohydrates') AS carbs,
    nut(nut, 'fat') AS fat,
    CASE WHEN lower(coalesce(product_quantity_unit, '')) = 'ml' THEN 1 ELSE 0 END AS is_ml,
    TRY_CAST(serving_quantity AS DOUBLE) AS serving_g
FROM 'off-slim.parquet';

-- Valid GTIN: 8, 12 or 13 digits with a correct check digit. Stored as a 13-digit key (UPC-A gets a
-- leading 0); EAN-8 keeps its 8 digits.
CREATE OR REPLACE MACRO gtin_ok(c) AS
    regexp_full_match(c, '[0-9]{8}|[0-9]{12}|[0-9]{13}') AND (
        (10 - (list_sum(list_transform(range(length(c) - 1), lambda i:
            CAST(substr(reverse(c), i + 2, 1) AS INTEGER) * CASE WHEN i % 2 = 0 THEN 3 ELSE 1 END)) % 10)) % 10
        = CAST(right(c, 1) AS INTEGER));

CREATE OR REPLACE TABLE steps(step INTEGER, label VARCHAR, n BIGINT);
INSERT INTO steps SELECT 1, 'All Open Food Facts products', count(*) FROM p;

CREATE OR REPLACE TABLE s2 AS SELECT * FROM p WHERE NOT obsolete
    AND len(list_intersect(countries_tags, (SELECT list(tag) FROM eu_uk))) > 0;
INSERT INTO steps SELECT 2, 'Sold in EU-27 or UK, not obsolete', count(*) FROM s2;

CREATE OR REPLACE TABLE s3 AS SELECT * FROM s2 WHERE gtin_ok(code);
INSERT INTO steps SELECT 3, 'Valid EAN-13 / EAN-8 / UPC-A barcode', count(*) FROM s3;

CREATE OR REPLACE TABLE s4 AS SELECT * FROM s3
    WHERE kcal IS NOT NULL AND protein IS NOT NULL AND carbs IS NOT NULL AND fat IS NOT NULL;
INSERT INTO steps SELECT 4, 'kcal, protein, carbs and fat per 100 g all present', count(*) FROM s4;

-- Plausible values, and a label consistency rule: the Atwater
-- estimate 4P + 4C + 9F must fall within [0.80 E − 15, 1.12 E + 10].
CREATE OR REPLACE TABLE s5 AS SELECT * FROM s4
    WHERE kcal BETWEEN 0 AND 950 AND protein BETWEEN 0 AND 100 AND carbs BETWEEN 0 AND 100
      AND fat BETWEEN 0 AND 100 AND protein + carbs + fat <= 105
      AND 4 * protein + 4 * carbs + 9 * fat BETWEEN kcal * 0.80 - 15 AND kcal * 1.12 + 10;
INSERT INTO steps SELECT 5, 'Values plausible and energy matches macros', count(*) FROM s5;

CREATE OR REPLACE TABLE s6 AS SELECT * FROM s5 WHERE name <> '';
INSERT INTO steps SELECT 6, 'Has a product name', count(*) FROM s6;

-- One row per barcode key; the most-scanned wins.
CREATE OR REPLACE TABLE final AS
SELECT * EXCLUDE (rn) FROM (
    SELECT *, CASE WHEN length(code) = 12 THEN '0' || code ELSE code END AS key,
           row_number() OVER (PARTITION BY CASE WHEN length(code) = 12 THEN '0' || code ELSE code END
                              ORDER BY scans DESC) AS rn
    FROM s6) WHERE rn = 1;
INSERT INTO steps SELECT 7, 'Unique barcodes (published)', count(*) FROM final;

.mode markdown
SELECT step, label, n FROM steps ORDER BY step;

-- Per-country coverage of the bundled set (a product sold in several countries counts in each).
SELECT replace(t.tag, 'en:', '') AS country, count(*) AS products
FROM final, unnest(countries_tags) AS t(tag)
WHERE t.tag IN (SELECT tag FROM eu_uk)
GROUP BY 1 ORDER BY 2 DESC;

-- How much of the published set anyone actually scans.
SELECT count(*) FILTER (WHERE scans >= 1) AS scanned_at_least_once,
       count(*) FILTER (WHERE scans >= 10) AS scanned_10_plus,
       count(*) AS total
FROM final;

COPY (
    SELECT key, replace(replace(name, chr(9), ' '), chr(10), ' '), replace(replace(brand, chr(9), ' '), chr(10), ' '),
           round(kcal, 1), round(protein, 1), round(carbs, 1), round(fat, 1), is_ml,
           coalesce(CAST(round(serving_g, 1) AS VARCHAR), '')
    FROM final
) TO 'eu-products.tsv' (DELIMITER E'\t', HEADER false, QUOTE '');
