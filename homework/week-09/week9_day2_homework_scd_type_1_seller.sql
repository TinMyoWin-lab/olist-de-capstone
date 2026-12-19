-- Week 9 Day 2 Homework 1: SCD Type 1 on dw.dim_seller.
-- Run as a script after loading staging.sellers and creating the Week 8 DW.
BEGIN;

-- Week 8 already declares seller_id UNIQUE. Add it only if needed.
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_constraint AS constraint_info
        JOIN pg_attribute AS seller_id_column
          ON seller_id_column.attrelid = constraint_info.conrelid
         AND seller_id_column.attname = 'seller_id'
        WHERE constraint_info.conrelid = 'dw.dim_seller'::regclass
          AND constraint_info.contype IN ('u', 'p')
          AND constraint_info.conkey = ARRAY[seller_id_column.attnum]
          AND NOT constraint_info.condeferrable
    ) THEN
        ALTER TABLE dw.dim_seller ADD UNIQUE (seller_id);
    END IF;
END;
$$;

CREATE OR REPLACE PROCEDURE dw.upsert_dim_seller()
LANGUAGE sql
AS $$
    INSERT INTO dw.dim_seller AS seller (seller_id, zip_code_prefix, city, state)
    SELECT seller_id, zip_code_prefix, city, state
    FROM staging.sellers
    WHERE seller_id <> 'UNKNOWN'
    ON CONFLICT (seller_id) DO UPDATE
    SET zip_code_prefix = EXCLUDED.zip_code_prefix,
        city = EXCLUDED.city,
        state = EXCLUDED.state
    WHERE (seller.zip_code_prefix, seller.city, seller.state)
          IS DISTINCT FROM
          (EXCLUDED.zip_code_prefix, EXCLUDED.city, EXCLUDED.state);
$$;

CALL dw.upsert_dim_seller();

-- Verify a real seller's city change, then undo the temporary test values.
SAVEPOINT seller_city_test;

DO $$
DECLARE
    seller_before RECORD;
    seller_after RECORD;
    test_city TEXT;
    rows_before BIGINT;
    rows_after BIGINT;
BEGIN
    SELECT seller.seller_id, seller.seller_key, seller.city
    INTO seller_before
    FROM dw.dim_seller AS seller
    JOIN staging.sellers AS source ON source.seller_id = seller.seller_id
    WHERE seller.seller_key <> -1
    ORDER BY seller.seller_id
    LIMIT 1;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Load at least one seller into staging.sellers before running this homework';
    END IF;

    SELECT COUNT(*) INTO rows_before FROM dw.dim_seller;

    test_city := CASE WHEN seller_before.city IS DISTINCT FROM 'Sao Paulo'
                     THEN 'Sao Paulo' ELSE 'Campinas' END;
    UPDATE staging.sellers SET city = test_city WHERE seller_id = seller_before.seller_id;
    CALL dw.upsert_dim_seller();

    -- STRICT requires exactly one warehouse row for the selected seller.
    SELECT seller_key, city INTO STRICT seller_after
    FROM dw.dim_seller
    WHERE seller_id = seller_before.seller_id;

    SELECT COUNT(*) INTO rows_after FROM dw.dim_seller;
    IF seller_after.city IS DISTINCT FROM test_city
       OR seller_after.seller_key IS DISTINCT FROM seller_before.seller_key
       OR rows_after <> rows_before THEN
        RAISE EXCEPTION 'SCD Type 1 check failed for seller %', seller_before.seller_id;
    END IF;

    RAISE NOTICE 'PASS: seller % has one row, city % -> %, key % -> %, total rows % -> %',
        seller_before.seller_id, seller_before.city, seller_after.city,
        seller_before.seller_key, seller_after.seller_key, rows_before, rows_after;
END;
$$;

ROLLBACK TO SAVEPOINT seller_city_test;
COMMIT;
