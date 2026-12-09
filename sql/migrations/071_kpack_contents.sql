-- K-Paketi 1-7 contents, and the column needed to express them.
--
-- The K packages are the database-owned W-Packs (14901-14907) the client
-- reserves dynamic slots for; PurchaseItem routes 14901-14999 through
-- wpackDefinition rather than shopdata, so their contents live here.
--
-- wpack_product_components could only carry days, and several of these
-- components are piece-counted goods rather than timed ones - shopdata's
-- IsPieceCountedItem returns true for 19002, 19502 and the 17006-17029 family.
-- Writing "100" into days for those would have granted a hundred-DAY item
-- instead of a hundred pieces, so the column is added rather than overloaded.
--
-- Days and quantity stay exclusive: grantInventoryRow rejects a grant that
-- claims both, so a timed component keeps quantity 1 and a piece-counted one
-- keeps days 0.

-- Everything below is one transaction. The first attempt at this migration was
-- not, and its DELETE committed while the INSERT failed a constraint, leaving
-- six packages with no contents at all.
BEGIN;

ALTER TABLE wpack_product_components
    ADD COLUMN IF NOT EXISTS quantity integer NOT NULL DEFAULT 1;

-- The original check demanded days >= 1, which a piece-counted component
-- cannot satisfy: it grants pieces and no time.
ALTER TABLE wpack_product_components
    DROP CONSTRAINT IF EXISTS wpack_product_components_days_check;
-- Relaxed to match 100, which is now the current truth.
--
-- This used to re-add "days > 0 OR quantity > 1". Migrations replay on every
-- boot and this file runs BEFORE 100, so once 100 had rewritten the coupon
-- components to days = 0, quantity = 1, this line failed against its own
-- table and ON_ERROR_STOP aborted the whole run - every migration after it,
-- 100 included, stopped applying. game depends on market-deploy depends on
-- migrate, each on success, so the stack could not be restarted at all.
--
-- The mutual exclusion the dropped clause protected is still carried by
-- wpack_product_components_quantity_check (quantity = 1 OR days = 0).
ALTER TABLE wpack_product_components
    ADD CONSTRAINT wpack_product_components_days_check
    CHECK (days >= 0 AND days <= 3650);

ALTER TABLE wpack_product_components
    DROP CONSTRAINT IF EXISTS wpack_product_components_quantity_check;
ALTER TABLE wpack_product_components
    ADD CONSTRAINT wpack_product_components_quantity_check
    CHECK (quantity >= 1 AND (quantity = 1 OR days = 0));

-- Compose intentionally replays every migration. Only replace the exact 67-row
-- seed written by migration 054; a different fingerprint is operator-owned
-- catalogue data and must survive a restart. Empty or partially edited lists
-- are deliberately not inferred to be the old failed migration: the editor's
-- validation/audit flow is the safe place to repair an ambiguous catalogue.
CREATE TABLE IF NOT EXISTS applied_fixes (name text PRIMARY KEY);

DO $$
DECLARE
    component_count integer;
    component_fingerprint text;
BEGIN
    IF EXISTS (SELECT 1 FROM applied_fixes WHERE name = '071_kpack_contents_seed_v2') THEN
        RETURN;
    END IF;

    SELECT count(*),
           md5(COALESCE(string_agg(
               format('%s:%s:%s:%s:%s', product_item_id, position, item_id, days, quantity),
               ',' ORDER BY product_item_id, position), ''))
      INTO component_count, component_fingerprint
      FROM wpack_product_components
     WHERE product_item_id IN (14901, 14902, 14903, 14904, 14906, 14907);

    IF component_count = 67
       AND component_fingerprint = 'ae5bc3f2e948e2222aef0925866c1358' THEN
        -- K-Paketi 5 (14905) is deliberately untouched; the operator did not
        -- respecify it.
        DELETE FROM wpack_product_components
        WHERE product_item_id IN (14901, 14902, 14903, 14904, 14906, 14907);

        INSERT INTO wpack_product_components (product_item_id, position, item_id, days, quantity)
        VALUES
            -- K-Paketi 1
            (14901, 0, 3206, 30, 1),
            (14901, 1, 3207, 30, 1),
            (14901, 2, 3255, 30, 1),
            (14901, 3, 7161, 30, 1),
            (14901, 4, 6071, 30, 1),

            -- K-Paketi 2
            (14902, 0, 21131, 30, 1),
            (14902, 1, 20115, 30, 1),
            (14902, 2, 12255, 30, 1),
            (14902, 3, 19601, 30, 1),
            (14902, 4, 18004, 30, 1),
            (14902, 5, 19614, 30, 1),
            (14902, 6, 19611, 30, 1),

            -- K-Paketi 3
            (14903, 0, 30002, 30, 1),
            (14903, 1, 14105, 30, 1),
            (14903, 2, 30004, 30, 1),
            (14903, 3, 14107, 30, 1),
            (14903, 4, 3091, 30, 1),
            (14903, 5, 7506, 30, 1),

            -- K-Paketi 4
            (14904, 0, 30182, 30, 1),
            (14904, 1, 14497, 30, 1),
            (14904, 2, 30183, 30, 1),
            (14904, 3, 14498, 30, 1),
            (14904, 4, 7122, 30, 1),

            -- K-Paketi 6: the last two are piece-counted
            (14906, 0, 10004, 30, 1),
            (14906, 1, 10005, 30, 1),
            (14906, 2, 10006, 30, 1),
            (14906, 3, 10007, 30, 1),
            (14906, 4, 10027, 30, 1),
            (14906, 5, 19002, 0, 100),
            (14906, 6, 19502, 0, 100),

            -- K-Paketi 7: coupons are corrected to pieces by migration 078;
            -- the 17006-17029 family is already piece-counted here.
            (14907, 0, 15075, 30, 1),
            (14907, 1, 15061, 30, 1),
            (14907, 2, 15113, 30, 1),
            (14907, 3, 17006, 0, 30),
            (14907, 4, 17007, 0, 30),
            (14907, 5, 17016, 0, 30),
            (14907, 6, 17021, 0, 30),
            (14907, 7, 17029, 0, 30),
            (14907, 8, 17025, 0, 30),
            (14907, 9, 17026, 0, 30);
    ELSE
        RAISE NOTICE 'K-Package seed fingerprint differs from migration 054; existing catalogue preserved';
    END IF;

    INSERT INTO applied_fixes (name) VALUES ('071_kpack_contents_seed_v2');
END $$;

COMMIT;
