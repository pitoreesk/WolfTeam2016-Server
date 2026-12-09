-- Lucky Box (Big Hit Box): the bonus tables and the 1+50 grant.
--
-- Kept below 080 on purpose. 080_market_catalog_revision.sql attaches its
-- revision trigger to fifteen catalog tables by name, two of which are
-- lucky_box_purchase_bonuses and lucky_box_open_bonuses. CREATE TRIGGER
-- against a table that does not exist raises, ON_ERROR_STOP=1 kills the
-- migrate job, and every service that gates on it never starts.
--
--   072  the three tables and the 68-box open bonus
--   075  the 1+50 purchase bonus for a single box
--   076  the same +50 for the ten-box stack, derived from 075's rows
--   081  tier 0 for boxes 17004 and 17005, which have no tier 1 in
--        bighitboxitem.dat (marker 081_lucky_box_bonus_tier_repair)
--
-- 076's header cites 'migration 073'; it means 075. Left as written.
--
-- Merged from: 072_lucky_box_bonus_system.sql, 075_lucky_box_plus_fifty.sql, 076_lucky_box_plus_fifty_ten_pack.sql, 081_lucky_box_bonus_tier_repair.sql

-- --------------------------------------------------------------------------
-- from 072_lucky_box_bonus_system.sql

-- Lucky Box ("Big Hit Box") bonus systems: the purchase "+N" grant and the
-- full-moon milestone jackpot.
--
-- THE WIRE THIS SERVES
-- --------------------
-- Everything below exists to fill fields the shipped CShell.dll already reads.
-- Nothing here invents a packet.
--
-- 0x1422  RequestUseBigHitBox   builder sub_707CA790, 5 body bytes
--     +0  u32  inventory unique (2_000_000_000 + box item ID for stacks)
--     +4  u8   low byte of the item ID (client truncates a DWORD into a char;
--              not authoritative - the server derives the box from the unique)
--
-- 0x1423  ReplyUseBigHitBox     parser sub_707CA8A0, 21 bytes after the
--                               common ACK status byte the master pump eats
--     +0   u32  box unique                 -> state+0
--     +4   u16  reward item ID             -> state+8   (message line 0)
--     +6   u16  reward days / uses         -> printed with string 171/172
--     +8   u16  second item ID             -> state+10, its NAME is message
--                                             line 1 (sub_707C95E0 ->
--                                             sub_7052DED0 is an item-name
--                                             lookup, not a string table one)
--     +10  u16  BONUS item ID              -> state+16
--     +12  u16  BONUS days                 -> state+18
--     +14  u8   moon sprite frame          -> state+21 -> sub_707757D0
--     +15  u32  next-full-moon gauge       -> sub_707754A0 prints
--                                             floor(value / 100 * 5), so the
--                                             wire value is percent * 20
--     +19  u8   main reward animation flag -> sub_7059DD90; < 2 selects
--                                             Jackpot_MainItem_ani_%d.dtx
--     +20  u8   bonus reward animation flag-> state+20; >= 2 selects
--                                             Jackpot_BonusItem_ani_%d.dtx
--
-- 0x1424  RequestGetBigHitBox   builder sub_707CA820, u32 box unique
-- 0x1425  ReplyGetBigHitBox     parser sub_707CAC50, 16 bytes after status
--     +0 u32 unique, +4 u16 remaining, +6 u16 item, +8 u16 days,
--     +10 u16 second item ID, +12..15 skipped by the parser
--
-- WHY THE BONUS FIELDS MATTER
-- ---------------------------
-- WBigHitBox's OK handler (sub_707C9A20, event 0x06000000) does NOT send
-- 0x1424 while state+16 (the bonus item) is non-zero and the bonus popup has
-- not been shown yet. It first calls sub_707C9760, which:
--   * plays WT_Snd\Interface\bonusjackpot.wav,
--   * forces the moon sprite to frame 8, and
--   * renders the bonus item with its own animation.
-- Only the second OK press sends 0x1424. So a bonus is a purely server-driven
-- decision that the client is already built to present.
--
-- THE MOON FRAMES
-- ---------------
-- BigHitMessageBox.txt names the nine "Moon" sprite rects in order:
--   0 no moon, 1 crescent, 2 waxing 1, 3 waxing 2, 4 FULL MOON,
--   5 waning 2, 6 waning 1, 7 old moon, 8 bonus box.
-- sub_707757D0 clamps the index to the sprite count, and the bonus popup
-- hard-codes 8, so the server drives 0..4: the gauge waxes across the cycle
-- and shows the full moon on the open that pays the bonus.

-- ---------------------------------------------------------------------------
-- 1. Purchase bonus - the "1+50" / "10+30" products.
--
-- shopdata.dat already sells every lucky box through pricing mode 4/5 with the
-- explicit quantity slots set to 1 and 10 (verified for all 80 records in the
-- 17001..17918 range), and purchaseGrant() turns that into a permanent stack
-- of 1 or 10 boxes. This table adds the extra copies that arrive in the gift
-- box, keyed by the quantity actually bought.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS lucky_box_purchase_bonuses (
    box_item_id integer NOT NULL CHECK (box_item_id BETWEEN 1 AND 65535),
    -- The stack size the shop grants, i.e. the explicit-quantity slot value.
    purchase_quantity integer NOT NULL CHECK (purchase_quantity BETWEEN 1 AND 65535),
    -- Extra boxes posted to the gift box. One gift row carries all of them:
    -- gifts.quantity is a UInt16 and the mailbox only holds 100 rows.
    bonus_quantity integer NOT NULL CHECK (bonus_quantity BETWEEN 1 AND 65535),
    enabled boolean NOT NULL DEFAULT true,
    updated_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (box_item_id, purchase_quantity)
);

-- ---------------------------------------------------------------------------
-- 2. Milestone (full-moon) bonus - "open ten of the same box, get an extra".
--
-- The reward is rolled out of the box's own reward table. bighitboxitem.dat
-- stores five independent, gap-free probability tables per box (column 8 is
-- the tier). Measured over the shipped file: tier 0 exists for all 68 boxes
-- and always ends at 10000; tier 1 exists for 66 of them and also ends at
-- 10000 (box 17017's tier 1 ends at 50000). Tier 0 is what a normal open
-- rolls, so tier 1 is the natural bonus table and is the default here.
-- reward_tier is configurable because that mapping is a design choice, not a
-- protocol fact.
--
-- bonus_item_id > 0 pins a fixed reward instead of rolling.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS lucky_box_open_bonuses (
    box_item_id integer PRIMARY KEY CHECK (box_item_id BETWEEN 1 AND 65535),
    enabled boolean NOT NULL DEFAULT true,
    -- Opens per cycle. The bonus fires on the last open of every cycle.
    opens_required integer NOT NULL DEFAULT 10 CHECK (opens_required BETWEEN 2 AND 1000),
    -- Which bighitboxitem.dat tier the bonus is rolled from when no fixed
    -- reward is pinned.
    reward_tier smallint NOT NULL DEFAULT 1 CHECK (reward_tier BETWEEN 0 AND 4),
    -- 0 = roll from reward_tier. Otherwise this exact item is granted.
    bonus_item_id integer NOT NULL DEFAULT 0 CHECK (bonus_item_id BETWEEN 0 AND 65535),
    bonus_days integer NOT NULL DEFAULT 0 CHECK (bonus_days BETWEEN 0 AND 3650),
    bonus_quantity integer NOT NULL DEFAULT 1 CHECK (bonus_quantity BETWEEN 1 AND 65535),
    updated_at timestamptz NOT NULL DEFAULT now(),
    -- grantInventoryRow refuses a timed grant with a quantity, so the two can
    -- never be combined. Keeping the rule here stops an operator configuring a
    -- reward that would fail at claim time.
    CONSTRAINT lucky_box_open_bonuses_duration_quantity_check
        CHECK (bonus_days = 0 OR bonus_quantity = 1)
);

-- ---------------------------------------------------------------------------
-- 3. Per-account progress. This is the state that must survive logout,
--    reconnect and a container restart: the client keeps nothing, it only
--    renders the moon frame and the gauge the server sends in 0x1423.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS lucky_box_open_progress (
    user_id integer NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    box_item_id integer NOT NULL CHECK (box_item_id BETWEEN 1 AND 65535),
    -- Opens completed inside the current cycle, always < opens_required.
    opens_in_cycle integer NOT NULL DEFAULT 0 CHECK (opens_in_cycle >= 0),
    total_opens bigint NOT NULL DEFAULT 0 CHECK (total_opens >= 0),
    bonuses_awarded integer NOT NULL DEFAULT 0 CHECK (bonuses_awarded >= 0),
    updated_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, box_item_id)
);

CREATE INDEX IF NOT EXISTS lucky_box_open_progress_box_idx
    ON lucky_box_open_progress (box_item_id, total_opens DESC);

-- ---------------------------------------------------------------------------
-- 4. Seed. The milestone rule the operator asked for - ten opens of the same
--    box award an extra reward - is switched on for every box the shipped
--    bighitboxitem.dat defines (68 of them, IDs read straight out of that
--    file). ON CONFLICT DO NOTHING so re-running the migration never
--    overwrites an edit made in the admin panel.
--
--    The purchase bonus is deliberately NOT seeded: which box is sold as
--    "1+50" and which as "10+30" is a pricing decision with no source in the
--    client data, so it is left to the admin panel.
-- ---------------------------------------------------------------------------
INSERT INTO lucky_box_open_bonuses (box_item_id, enabled, opens_required, reward_tier)
SELECT box_item_id, true, 10,
       CASE WHEN box_item_id IN (17004, 17005) THEN 0 ELSE 1 END
FROM (VALUES
    (17001), (17002), (17003), (17004), (17005), (17006), (17007), (17008),
    (17009), (17010), (17011), (17012), (17013), (17014), (17015), (17016),
    (17017), (17018), (17019), (17020), (17021), (17022), (17023), (17024),
    (17025), (17026), (17027), (17028), (17029), (17030), (17031), (17033),
    (17034), (17035), (17037), (17038), (17039), (17041), (17042), (17043),
    (17048), (17051), (17055), (17056), (17057), (17058), (17059), (17060),
    (17061), (17062), (17901), (17902), (17903), (17904), (17905), (17906),
    (17907), (17908), (17909), (17910), (17911), (17912), (17913), (17914),
    (17915), (17916), (17917), (17918)
) AS shipped(box_item_id)
ON CONFLICT (box_item_id) DO NOTHING;

COMMENT ON TABLE lucky_box_purchase_bonuses IS
    'Extra lucky boxes posted to the gift box when a shop stack of the matching '
    'size is bought. One gift row carries the whole bonus because the mailbox '
    'holds only 100 rows.';

COMMENT ON TABLE lucky_box_open_bonuses IS
    'Full-moon milestone: every opens_required opens of the same box award an '
    'extra reward, sent in 0x1423 fields +10/+12 so CShell shows its bonus '
    'jackpot popup (sub_707C9760).';

COMMENT ON TABLE lucky_box_open_progress IS
    'Per-account milestone counter. The client stores nothing; the moon frame '
    'and the next-full-moon gauge in 0x1423 are rendered from these values.';

-- --------------------------------------------------------------------------
-- from 075_lucky_box_plus_fifty.sql

-- Every lucky box is sold as "1+50": one bought box, fifty more in the gift
-- box. Requested by the operator for the whole family - the chests
-- ("Saldiri Sandigi" 17025, "Savunma Sandigi" 17026, "Kurt Sandigi" 17027 and
-- the rest) are lucky boxes like any other, they only differ by name.
--
-- WHY purchase_quantity = 1
-- -------------------------
-- shopdata.dat prices every 17xxx box through pricing mode 4/5 with the
-- explicit-value slots set to 1 and 10, and purchaseGrant() turns the chosen
-- slot into a permanent stack of that size. The server keys the bonus on the
-- stack size it actually granted, so a single-box purchase matches the row
-- below. The ten-box stack is deliberately left unconfigured: no "10+N" value
-- was specified, and inventing one would change the shop's pricing on its own.
--
-- WHAT THE CLIENT SHOWS
-- ---------------------
-- CShell has a purchase-confirmation panel for exactly this - ShopMessageBox
-- carries PlusEventText, PlusEventItemTitle, BonusItemBG0/1,
-- BonusItemListBox0/1 (5x2 and 3x2 item tiles) and PeriodBonusText, painted on
-- mb_plus_bg.dtx / mb_plus_small_bg.dtx, bound in sub_70763890 and filled in
-- sub_70763520.
--
-- That panel is NOT driven by a packet. sub_70763520 reads the list out of a
-- client-side map inside the item database (itemDB+0xD8, keyed by item ID and
-- then by duration slot, each entry three UInt16s) BEFORE any purchase request
-- is sent, and hides every control and shrinks the popup to 400x425 when the
-- lookup misses. A scan of the whole image finds only readers of that map -
-- sub_7059C680 / sub_705967A0 and their eight callers - and no writer at all,
-- so nothing in the shipped CShell.dll ever fills it. The bonus below is
-- therefore granted correctly and arrives in the gift box, but that panel
-- cannot be lit up from the server; the shipped stringtable.txt is also
-- missing captions 1377 and 1378, which are its two labels.

INSERT INTO lucky_box_purchase_bonuses (box_item_id, purchase_quantity, bonus_quantity, enabled)
SELECT box_item_id, 1, 50, true
FROM (VALUES
    (17001), (17002), (17003), (17004), (17005), (17006), (17007), (17008),
    (17009), (17010), (17011), (17012), (17013), (17014), (17015), (17016),
    (17017), (17018), (17019), (17020), (17021), (17022), (17023), (17024),
    (17025), (17026), (17027), (17028), (17029), (17030), (17031), (17033),
    (17034), (17035), (17037), (17038), (17039), (17041), (17042), (17043),
    (17048), (17051), (17055), (17056), (17057), (17058), (17059), (17060),
    (17061), (17062), (17901), (17902), (17903), (17904), (17905), (17906),
    (17907), (17908), (17909), (17910), (17911), (17912), (17913), (17914),
    (17915), (17916), (17917), (17918)
) AS shipped(box_item_id)
ON CONFLICT (box_item_id, purchase_quantity) DO NOTHING;

-- --------------------------------------------------------------------------
-- from 076_lucky_box_plus_fifty_ten_pack.sql -- derives from 075's rows

-- The ten-box stack gets the same "+50" as the single box.
--
-- Migration 073 only configured purchase_quantity = 1, which left the shop
-- inconsistent: shopdata prices every 17xxx box at exactly ten times the single
-- price for the ten-pack (17025 is 5000 / 50000 AP), so a ten-pack buyer paid
-- the same money and received nothing extra, while ten separate single
-- purchases earned ten bonuses. Buying the pack was strictly worse.
--
-- The operator's rule is "+50 per purchase", so the ten-pack pays 10 + 50 = 60
-- boxes, which is what they observed and accepted. Every row stays editable at
-- /luckybox; delete this row to turn the ten-pack bonus back off.
INSERT INTO lucky_box_purchase_bonuses (box_item_id, purchase_quantity, bonus_quantity, enabled)
SELECT box_item_id, 10, 50, true
FROM lucky_box_purchase_bonuses
WHERE purchase_quantity = 1
ON CONFLICT (box_item_id, purchase_quantity) DO NOTHING;

-- --------------------------------------------------------------------------
-- from 081_lucky_box_bonus_tier_repair.sql

-- bighitboxitem.dat has only tier 0 for boxes 17004 and 17005. Migration 072
-- measured this 66/68 split but originally seeded tier 1 for all 68 boxes.
-- Make the stored definition name the table the server can actually roll.
-- The narrow predicate keeps repeat runs idempotent and does not touch pinned
-- rewards or any other operator setting. Player progress and gifts are not
-- changed.
--
-- Guarded 2026-09-05 anyway: reward_tier is editable at /luckybox, so replaying
-- this reverted an operator who set tier 1 on those two boxes. Tier 1 does not
-- exist for them in bighitboxitem.dat and would roll nothing - but that is a
-- warning to give, not a setting to overwrite on every restart.
CREATE TABLE IF NOT EXISTS applied_fixes (name text PRIMARY KEY);

DO $m081_1$
BEGIN
    IF EXISTS (SELECT 1 FROM applied_fixes WHERE name = '081_lucky_box_bonus_tier_repair') THEN
        RETURN;
    END IF;

    UPDATE lucky_box_open_bonuses
    SET reward_tier = 0, updated_at = now()
    WHERE box_item_id IN (17004, 17005)
      AND reward_tier = 1
      AND bonus_item_id = 0;

    INSERT INTO applied_fixes (name) VALUES ('081_lucky_box_bonus_tier_repair');
END $m081_1$;
