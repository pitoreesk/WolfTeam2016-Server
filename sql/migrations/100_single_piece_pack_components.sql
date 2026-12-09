-- A package component may grant a single piece.
--
-- wpack_product_components could express "thirty days of one thing" or "a stack
-- of more than one", but not "one piece, no duration". An operator who wanted a
-- package to hand out one coupon had to write days = 1, and a coupon cannot be
-- timed: using one consumes the record, so a one-day coupon is a single coupon
-- that also expires tomorrow. Worse, a repeat open of the package then
-- *extended that expiry* instead of stacking a second coupon - grantInventoryRow
-- treats any component with days > 0 as a duration grant - so a player who
-- opened the package eleven times owned one coupon with eleven days on it, saw
-- the day count on the tile and read it as eleven pieces, and lost the lot on
-- the first use.
--
-- Migration 078 repaired exactly this for K-Paketi 7 and recorded itself in
-- applied_fixes. The repair was undone on 2026-09-06 by three panel saves of
-- that package (admin_audit_log 204, 219, 226), which rewrote every component
-- from the form - and the form could not express one piece either. 078 cannot
-- run again by design, so the constraint itself has to change or this returns
-- with the next edit.

ALTER TABLE wpack_product_components
    DROP CONSTRAINT IF EXISTS wpack_product_components_days_check;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint WHERE conname = 'wpack_product_components_days_check'
    ) THEN
        -- Days and quantity stay mutually exclusive; that half is still carried
        -- by wpack_product_components_quantity_check (quantity = 1 OR days = 0).
        -- What goes is only the clause that made quantity 1 illegal without a
        -- duration.
        ALTER TABLE wpack_product_components
            ADD CONSTRAINT wpack_product_components_days_check
            CHECK (days >= 0 AND days <= 3650);
    END IF;
END
$$;

-- Added 2026-09-12. This was the one marker-bearing file that read
-- applied_fixes without creating it. 010_core_account_schema.sql creates the
-- table and always sorts first, so nothing was broken -- but the dependency
-- was invisible and one renumbering away from being real.
CREATE TABLE IF NOT EXISTS applied_fixes (name text PRIMARY KEY);

-- The repair, once. Keyed on the coupon items rather than on the package, so a
-- package later pointed at a different coupon cannot quietly reintroduce it.
DO $$
DECLARE
    repaired_components int;
    repaired_rows int;
BEGIN
    IF EXISTS (SELECT 1 FROM applied_fixes WHERE name = '100_single_piece_pack_components') THEN
        RETURN;
    END IF;

    -- One open grants one coupon, and this covers the whole coupon family
    -- rather than the four the K package happens to carry today. Every id
    -- in 15001-15114 is in couponCredits: using one consumes the record and
    -- credits gold, WC or Gelisim Puani, so none of them can have a
    -- duration. A timed row for any of them is a misconfiguration, and
    -- since the consume route now refuses a timed coupon rather than
    -- destroying it, leaving one behind means the player cannot spend it.
    UPDATE wpack_product_components
    SET days = 0, quantity = 1
    WHERE item_id BETWEEN 15001 AND 15114
      AND days > 0
      AND quantity = 1;
    GET DIAGNOSTICS repaired_components = ROW_COUNT;

    -- Reshape the rows the timed definition handed out. The elapsed span is the
    -- open count: each open added exactly one day to the same row, so a row
    -- acquired on the 6th and expiring on the 11th is five opens and must become
    -- a stack of five. Rows already permanent are left alone, and the WHERE is
    -- narrow enough that a replay finds nothing.
    UPDATE inventory
    SET quantity = GREATEST(1, LEAST(65535, round(
            EXTRACT(EPOCH FROM (to_timestamp(expiry, 'YYYYMMDDHH24MISS') - acquired_at)) / 86400
        )::int)),
        expiry = 'permanent'
    WHERE item_id BETWEEN 15001 AND 15114
      AND expiry NOT IN ('permanent', '20991231235959')
      AND quantity = 1;
    GET DIAGNOSTICS repaired_rows = ROW_COUNT;

    RAISE NOTICE 'single-piece pack repair: % components, % inventory rows',
        repaired_components, repaired_rows;

    INSERT INTO applied_fixes(name) VALUES ('100_single_piece_pack_components')
    ON CONFLICT (name) DO NOTHING;
END
$$;
