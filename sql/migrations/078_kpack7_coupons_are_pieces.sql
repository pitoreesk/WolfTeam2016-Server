-- K-Paketi 7's coupons are thirty pieces, not thirty days.
--
-- Migration 071 wrote 15061, 15075 and 15113 as timed components (days 30,
-- quantity 1). A coupon cannot be timed: using one consumes the record and
-- credits a currency, so a thirty-day coupon is a single coupon that happens to
-- expire in a month. The package promises thirty of each, and what arrived was
-- one - which then vanished on its first use, correctly, because the row was
-- gone and the reply reported nothing remaining.
--
-- These three sit in shopdata's category 15 with no priced option at all, so
-- IsPieceCountedItem cannot recognise them and the wire description has to come
-- from the grant itself. itemListPayload already settles that on the row's own
-- quantity, and InventoryGrantPayload now does the same.
--
-- ---------------------------------------------------------------------------
-- Guarded 2026-09-05, because this is a repair and repairs must not keep
-- happening.
--
-- The compose migrate job replays every file on startup, and the inventory
-- statement below rewrote *any* timed single row of these three items into a
-- permanent stack of thirty. That was right for the rows migration 071 handed
-- out and wrong for every row created afterwards: an operator who set the
-- package to give one coupon watched the player's single coupon become thirty
-- on the next restart. The "already permanent" test made it inert for rows it
-- had itself converted, which hid the problem - it only ever fired on rows that
-- were new.
--
-- The marker row is the real guard. What is below is the historical repair and
-- it has already run everywhere it was needed.

CREATE TABLE IF NOT EXISTS applied_fixes (name text PRIMARY KEY);

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM applied_fixes WHERE name = '078_kpack7_coupons_are_pieces') THEN
        RETURN;
    END IF;

    UPDATE wpack_product_components
    SET days = 0, quantity = 30
    WHERE product_item_id = 14907
      AND item_id IN (15061, 15075, 15113)
      AND quantity = 1;

    -- Reshape the records the timed definition already handed out. A coupon
    -- with an expiry is the wrong shape outright, so any timed row for these
    -- three came from that definition; there is no other way to hold one.
    UPDATE inventory
    SET expiry = '20991231235959', quantity = 30
    WHERE item_id IN (15061, 15075, 15113)
      AND expiry NOT IN ('permanent', '20991231235959')
      AND quantity = 1;

    INSERT INTO applied_fixes (name) VALUES ('078_kpack7_coupons_are_pieces');
END $$;
