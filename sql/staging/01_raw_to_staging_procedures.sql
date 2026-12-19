-- =====================================================================
-- OLIST ETL: raw -> staging (pure Postgres)
-- Assumes raw tables: raw.customers, raw.sellers, raw.products,
--   raw.category_translation, raw.orders, raw.order_items, raw.order_payments,
--   raw.order_reviews
-- Works whether raw columns are TEXT or already typed (all cast via ::TEXT first).
--
-- E = SELECT ... FROM raw.xxx         (read from the source)
-- T = casts, trim, COALESCE, dedupe, calculated columns
-- L = INSERT INTO staging.xxx         (write the result)
-- =====================================================================

CREATE SCHEMA IF NOT EXISTS staging;

-- ---------------------------------------------------------------------
-- 1. TARGET TABLES (create missing objects and upgrade existing staging)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS staging.customers (
    customer_id          TEXT PRIMARY KEY,
    customer_unique_id   TEXT,
    zip_code_prefix      TEXT,
    city                 TEXT,
    state                CHAR(2)
);

CREATE TABLE IF NOT EXISTS staging.sellers (
    seller_id            TEXT PRIMARY KEY,
    zip_code_prefix      TEXT,
    city                 TEXT,
    state                CHAR(2)
);

CREATE TABLE IF NOT EXISTS staging.products (
    product_id           TEXT PRIMARY KEY,
    category_pt          TEXT,
    category_en          TEXT,
    weight_g             INT,
    length_cm            INT,
    height_cm            INT,
    width_cm             INT,
    product_photos_qty   INT
);

ALTER TABLE staging.products ADD COLUMN IF NOT EXISTS product_photos_qty INT;

CREATE TABLE IF NOT EXISTS staging.orders (
    order_id                 TEXT PRIMARY KEY,
    customer_id              TEXT,
    order_status             TEXT,
    purchase_ts              TIMESTAMP,
    approved_ts              TIMESTAMP,
    delivered_carrier_ts     TIMESTAMP,
    delivered_customer_ts    TIMESTAMP,
    estimated_delivery_ts    TIMESTAMP,
    delivery_days            INT,        -- calculated
    is_late                  BOOLEAN     -- calculated
);

CREATE TABLE IF NOT EXISTS staging.order_items (
    order_id             TEXT,
    order_item_id        INT,
    product_id           TEXT,
    seller_id            TEXT,
    shipping_limit_ts    TIMESTAMP,
    price                NUMERIC(10,2),
    freight_value        NUMERIC(10,2),
    total_amount         NUMERIC(10,2),  -- calculated
    PRIMARY KEY (order_id, order_item_id)
);

CREATE TABLE IF NOT EXISTS staging.reviews (
    order_id             TEXT PRIMARY KEY,   -- one review per order
    review_id            TEXT,
    review_score         INT,
    review_creation_ts   TIMESTAMP
);

-- Week 8 previously exposed payments and individual reviews as raw-backed views.
-- Keep the relation names so existing DW queries read the persisted snapshots.
DO $staging_tables$
DECLARE
    replace_payment_view BOOLEAN := EXISTS (
        SELECT 1 FROM pg_class
        WHERE oid = to_regclass('staging.order_payments') AND relkind = 'v'
    );
BEGIN
    IF replace_payment_view THEN
        ALTER VIEW staging.order_payments RENAME TO order_payments_raw_view;
    END IF;

    IF EXISTS (
        SELECT 1 FROM pg_class
        WHERE oid = to_regclass('staging.order_reviews') AND relkind = 'v'
    ) THEN
        DROP VIEW staging.order_reviews;
    END IF;

    CREATE TABLE IF NOT EXISTS staging.order_payments (
        order_id              VARCHAR(32),
        payment_sequential    INT,
        payment_type          VARCHAR(20),
        payment_installments  INT,
        payment_value         NUMERIC(10,2),
        PRIMARY KEY (order_id, payment_sequential)
    );

    CREATE TABLE IF NOT EXISTS staging.order_reviews (
        review_id             VARCHAR(32),
        order_id              VARCHAR(32),
        review_score          INT,
        review_creation_ts    TIMESTAMP,
        review_answer_ts      TIMESTAMP,
        PRIMARY KEY (review_id, order_id)
    );

    CREATE OR REPLACE VIEW staging.payment_types AS
    SELECT DISTINCT payment_type
    FROM staging.order_payments
    WHERE payment_type IS NOT NULL;

    IF replace_payment_view THEN
        DROP VIEW staging.order_payments_raw_view;
    END IF;
END;
$staging_tables$;

CREATE OR REPLACE VIEW staging.products_for_dw AS
SELECT product_id, category_pt, category_en, weight_g,
       product_photos_qty AS photos_qty
FROM staging.products;

-- ---------------------------------------------------------------------
-- 2. ONE PROCEDURE PER TABLE
-- ---------------------------------------------------------------------

-- ---- customers ------------------------------------------------------
CREATE OR REPLACE PROCEDURE staging.load_customers()
LANGUAGE plpgsql AS $$
DECLARE v_rows INT;
BEGIN
    TRUNCATE staging.customers;                              -- rerunnable

    INSERT INTO staging.customers                            -- L
    SELECT DISTINCT ON (customer_id)                         -- T: dedupe
           customer_id,
           customer_unique_id,
           NULLIF(TRIM(customer_zip_code_prefix::TEXT), ''),
           INITCAP(TRIM(customer_city)),
           UPPER(TRIM(customer_state))
    FROM raw.customers                                       -- E
    WHERE customer_id IS NOT NULL;

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    RAISE NOTICE 'staging.customers: % rows loaded', v_rows;
END $$;

-- ---- sellers --------------------------------------------------------
CREATE OR REPLACE PROCEDURE staging.load_sellers()
LANGUAGE plpgsql AS $$
DECLARE v_rows INT;
BEGIN
    TRUNCATE staging.sellers;

    INSERT INTO staging.sellers
    SELECT DISTINCT ON (seller_id)
           seller_id,
           NULLIF(TRIM(seller_zip_code_prefix::TEXT), ''),
           INITCAP(TRIM(seller_city)),
           UPPER(TRIM(seller_state))
    FROM raw.sellers
    WHERE seller_id IS NOT NULL;

    GET DIAGNOSTICS v_rows = ROW_COUNT;--how many rows the last INSERT, UPDATE or DELETE affected.
    RAISE NOTICE 'staging.sellers: % rows loaded', v_rows;--The message level /Send a message (or an error) from PL/pgSQL
END $$;

-- ---- products (join translation table) ------------------------------
CREATE OR REPLACE PROCEDURE staging.load_products()
LANGUAGE plpgsql AS $$
DECLARE v_rows INT;
BEGIN
    TRUNCATE staging.products;

    INSERT INTO staging.products (product_id, category_pt, category_en, weight_g,
                                  length_cm, height_cm, width_cm, product_photos_qty)
    SELECT DISTINCT ON (p.product_id)
           p.product_id,
           COALESCE(NULLIF(TRIM(p.product_category_name), ''), 'unknown'),
           COALESCE(t.product_category_name_english, 'unknown'),
           NULLIF(p.product_weight_g::TEXT, '')::NUMERIC::INT,
           NULLIF(p.product_length_cm::TEXT, '')::NUMERIC::INT,
           NULLIF(p.product_height_cm::TEXT, '')::NUMERIC::INT,
           NULLIF(p.product_width_cm::TEXT, '')::NUMERIC::INT,
           NULLIF(p.product_photos_qty::TEXT, '')::NUMERIC::INT
    FROM raw.products p
    LEFT JOIN raw.category_translation t
           ON TRIM(p.product_category_name) = t.product_category_name
    WHERE p.product_id IS NOT NULL;

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    RAISE NOTICE 'staging.products: % rows loaded', v_rows;
END $$;

-- ---- orders (calculated columns) ------------------------------------
CREATE OR REPLACE PROCEDURE staging.load_orders()
LANGUAGE plpgsql AS $$
DECLARE v_rows INT;
BEGIN
    TRUNCATE staging.orders;

    INSERT INTO staging.orders
    SELECT order_id,
           customer_id,
           LOWER(TRIM(order_status)),
           purchase_ts,
           approved_ts,
           carrier_ts,
           customer_ts,
           estimated_ts,
           (customer_ts::DATE - purchase_ts::DATE)            AS delivery_days,
           CASE WHEN customer_ts IS NULL THEN NULL
                ELSE customer_ts > estimated_ts END           AS is_late
    FROM (
        SELECT DISTINCT ON (order_id)
               order_id,
               customer_id,
               order_status,
               NULLIF(order_purchase_timestamp::TEXT, '')::TIMESTAMP          AS purchase_ts,
               NULLIF(order_approved_at::TEXT, '')::TIMESTAMP                 AS approved_ts,
               NULLIF(order_delivered_carrier_date::TEXT, '')::TIMESTAMP      AS carrier_ts,
               NULLIF(order_delivered_customer_date::TEXT, '')::TIMESTAMP     AS customer_ts,
               NULLIF(order_estimated_delivery_date::TEXT, '')::TIMESTAMP     AS estimated_ts
        FROM raw.orders
        WHERE order_id IS NOT NULL
    ) o
    -- filter invalid rows: delivered before purchase
    WHERE customer_ts IS NULL OR customer_ts >= purchase_ts;

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    RAISE NOTICE 'staging.orders: % rows loaded', v_rows;
END $$;

-- ---- order_items ----------------------------------------------------
CREATE OR REPLACE PROCEDURE staging.load_order_items()
LANGUAGE plpgsql AS $$
DECLARE v_rows INT;
BEGIN
    TRUNCATE staging.order_items;

    INSERT INTO staging.order_items
    SELECT order_id,
           order_item_id::INT,
           product_id,
           seller_id,
           NULLIF(shipping_limit_date::TEXT, '')::TIMESTAMP,
           price::NUMERIC(10,2),
           freight_value::NUMERIC(10,2),
           price::NUMERIC(10,2) + freight_value::NUMERIC(10,2)   -- total_amount
    FROM raw.order_items
    WHERE order_id IS NOT NULL
      AND price::NUMERIC >= 0                                    -- filter invalid
      AND freight_value::NUMERIC >= 0;

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    RAISE NOTICE 'staging.order_items: % rows loaded', v_rows;
END $$;

-- ---- payments (one row per order and payment sequence) --------------
CREATE OR REPLACE PROCEDURE staging.load_payments()
LANGUAGE plpgsql AS $$
DECLARE v_rows INT;
BEGIN
    TRUNCATE staging.order_payments;

    INSERT INTO staging.order_payments (order_id, payment_sequential, payment_type,
                                        payment_installments, payment_value)
    SELECT order_id, payment_sequential::INT, payment_type,
           NULLIF(payment_installments::TEXT, '')::INT,
           NULLIF(payment_value::TEXT, '')::NUMERIC(10,2)
    FROM raw.order_payments;

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    RAISE NOTICE 'staging.order_payments: % rows loaded', v_rows;
END $$;

-- ---- reviews (keep all review/order pairs and the latest per order) --
CREATE OR REPLACE PROCEDURE staging.load_reviews()
LANGUAGE plpgsql AS $$
DECLARE v_rows INT;
BEGIN
    TRUNCATE staging.order_reviews, staging.reviews;

    INSERT INTO staging.order_reviews (review_id, order_id, review_score,
                                       review_creation_ts, review_answer_ts)
    SELECT review_id, order_id, NULLIF(review_score::TEXT, '')::INT,
           NULLIF(review_creation_date::TEXT, '')::TIMESTAMP,
           NULLIF(review_answer_timestamp::TEXT, '')::TIMESTAMP
    FROM raw.order_reviews;

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    RAISE NOTICE 'staging.order_reviews: % rows loaded', v_rows;

    INSERT INTO staging.reviews (order_id, review_id, review_score, review_creation_ts)
    SELECT DISTINCT ON (order_id) order_id, review_id, review_score, review_creation_ts
    FROM staging.order_reviews
    ORDER BY order_id, review_answer_ts DESC NULLS LAST, review_id;

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    RAISE NOTICE 'staging.reviews: % rows loaded', v_rows;
END $$;

-- ---------------------------------------------------------------------
-- 3. MASTER PROCEDURE: run the whole ETL with one command
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE staging.run_etl()
LANGUAGE plpgsql AS $$
BEGIN
    RAISE NOTICE '--- ETL raw -> staging started at % ---', clock_timestamp();

    CALL staging.load_customers();
    CALL staging.load_sellers();
    CALL staging.load_products();
    CALL staging.load_orders();
    CALL staging.load_order_items();
    CALL staging.load_payments();
    CALL staging.load_reviews();

    RAISE NOTICE '--- ETL finished at % ---', clock_timestamp();
END $$;

-- ---------------------------------------------------------------------
-- 4. RUN IT
-- ---------------------------------------------------------------------
-- CALL staging.run_etl();

-- ---------------------------------------------------------------------
-- 5. VALIDATION: raw vs staging row counts
-- ---------------------------------------------------------------------
-- SELECT 'customers'   AS tbl, (SELECT COUNT(*) FROM raw.customers)    AS raw_rows, (SELECT COUNT(*) FROM staging.customers)   AS staging_rows
-- UNION ALL SELECT 'sellers',     (SELECT COUNT(*) FROM raw.sellers),       (SELECT COUNT(*) FROM staging.sellers)
-- UNION ALL SELECT 'products',    (SELECT COUNT(*) FROM raw.products),      (SELECT COUNT(*) FROM staging.products)
-- UNION ALL SELECT 'orders',      (SELECT COUNT(*) FROM raw.orders),        (SELECT COUNT(*) FROM staging.orders)
-- UNION ALL SELECT 'order_items', (SELECT COUNT(*) FROM raw.order_items),   (SELECT COUNT(*) FROM staging.order_items)
-- UNION ALL SELECT 'payments',    (SELECT COUNT(*) FROM raw.order_payments), (SELECT COUNT(*) FROM staging.order_payments)
-- UNION ALL SELECT 'reviews',     (SELECT COUNT(*) FROM raw.order_reviews), (SELECT COUNT(*) FROM staging.order_reviews);
