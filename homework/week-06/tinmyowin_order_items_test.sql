BEGIN;

-- Refresh updated orders

CALL staging.load_orders_incremental();

-- Step 1: backup
DROP TABLE IF EXISTS staging.watermark_backup;
CREATE TABLE staging.watermark_backup AS
SELECT * FROM staging.etl_control WHERE table_name = 'order_items';

-- prepare test data
CREATE TEMP TABLE test_ids AS
SELECT
    (SELECT order_id   FROM staging.orders   LIMIT 1) AS order_id,
    (SELECT product_id FROM staging.products LIMIT 1) AS product_id;

-- rename original table to restore later and copy it with no data to test
ALTER TABLE raw.order_items RENAME TO order_items_original;
CREATE TABLE raw.order_items AS
SELECT * FROM raw.order_items_original WITH NO DATA;

-- add 2029-12-31 watermark to test 2030's data
INSERT INTO staging.etl_control (table_name, last_loaded_ts)
VALUES ('order_items', TIMESTAMP '2029-12-31')
ON CONFLICT (table_name) DO UPDATE SET last_loaded_ts = EXCLUDED.last_loaded_ts;

-- Insert test data

-- 900 clean
INSERT INTO raw.order_items (order_id, order_item_id, product_id, shipping_limit_date, price, freight_value)
SELECT order_id, 900, product_id, TIMESTAMP '2030-01-01', 100, 10 FROM test_ids;

-- 901 NULL_KEY
INSERT INTO raw.order_items (order_id, order_item_id, product_id, shipping_limit_date, price, freight_value)
SELECT NULL, 901, product_id, TIMESTAMP '2030-01-01', 10, 1 FROM test_ids;

-- 902 INVALID_PRICE
INSERT INTO raw.order_items (order_id, order_item_id, product_id, shipping_limit_date, price, freight_value)
SELECT order_id, 902, product_id, TIMESTAMP '2030-01-01', 0, 1 FROM test_ids;

-- 903 NEGATIVE_FREIGHT
INSERT INTO raw.order_items (order_id, order_item_id, product_id, shipping_limit_date, price, freight_value)
SELECT order_id, 903, product_id, TIMESTAMP '2030-01-01', 10, -1 FROM test_ids;

-- 904 ORPHAN_ORDER
INSERT INTO raw.order_items (order_id, order_item_id, product_id, shipping_limit_date, price, freight_value)
SELECT 'missing_order', 904, product_id, TIMESTAMP '2030-01-01', 10, 1 FROM test_ids;

-- 905 ORPHAN_PRODUCT
INSERT INTO raw.order_items (order_id, order_item_id, product_id, shipping_limit_date, price, freight_value)
SELECT order_id, 905, 'missing_product', TIMESTAMP '2030-01-01', 10, 1 FROM test_ids;

-- 906 duplicate
INSERT INTO raw.order_items (order_id, order_item_id, product_id, shipping_limit_date, price, freight_value)
SELECT order_id, 906, product_id, TIMESTAMP '2030-01-01', 20, 2 FROM test_ids;
INSERT INTO raw.order_items (order_id, order_item_id, product_id, shipping_limit_date, price, freight_value)
SELECT order_id, 906, product_id, TIMESTAMP '2030-01-02', 30, 3 FROM test_ids;

-- Load first time
CALL staging.load_order_items_incremental();

-- Load second time
CALL staging.load_order_items_incremental();

-- Test 6: forced failure
-- add new rows
INSERT INTO raw.order_items (order_id, order_item_id, product_id, shipping_limit_date, price, freight_value)
SELECT order_id, 907, product_id, TIMESTAMP '2030-01-03', 10, 1 FROM test_ids;
INSERT INTO raw.order_items (order_id, order_item_id, product_id, shipping_limit_date, price, freight_value)
SELECT order_id, 908, product_id, TIMESTAMP '2030-01-03', 0, 1 FROM test_ids;

-- hide order_items table
ALTER TABLE staging.order_items RENAME TO order_items_hidden;

-- Load third time to upsert to throw error
CALL staging.load_order_items_incremental();
-- recover order_items table
ALTER TABLE staging.order_items_hidden RENAME TO order_items;

-- Tests 2 and 4: loaded rows
SELECT order_item_id, price, freight_value, total_amount, shipping_limit_ts
FROM staging.order_items
WHERE order_item_id >= 900
ORDER BY order_item_id;

-- Test 7: clean up
DROP TABLE raw.order_items;
ALTER TABLE raw.order_items_original RENAME TO order_items;
DELETE FROM staging.order_items WHERE order_item_id >= 900;

DELETE FROM staging.etl_control WHERE table_name = 'order_items';
INSERT INTO staging.etl_control (table_name, last_loaded_ts)
SELECT table_name, last_loaded_ts FROM staging.watermark_backup;

DROP TABLE staging.watermark_backup;
DROP TABLE test_ids;

COMMIT;

-- Tests 3, 5, 6 and counts: etl_log
SELECT log_id, status, rows_read, rows_loaded, rows_rejected,
       rows_read = rows_loaded + rows_rejected AS counts_match,
       watermark_from, watermark_to, message
FROM staging.etl_log
WHERE step_name = 'load_order_items_incremental'
ORDER BY log_id DESC LIMIT 3;

-- Test 3: rejected_rows
SELECT business_key, reason
FROM staging.rejected_rows
WHERE table_name = 'order_items'
ORDER BY reject_id DESC LIMIT 5;
