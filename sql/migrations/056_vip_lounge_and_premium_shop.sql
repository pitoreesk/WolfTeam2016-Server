-- The two hidden storefronts: the VIP Lounge and the Premium Shop.
--
-- Eight files that only ever edited each other. The sequence is kept whole
-- and in order, because every step after the first is a migration in the
-- real sense -- it reshapes what the step before it built, and a database
-- that stopped anywhere along the chain still has to be able to walk the
-- rest of it:
--
--   056  creates the ten tables; all three lounge categories disabled
--   057  turns the categories on and fills in every row and item
--   058  renames vip_lounge_rows.row_number to tickets, drops
--        vip_lounge_tickets.tickets/.awarded and vip_lounge_grades
--        .tickets_awarded, and retunes the level ladder
--   059  closes the WolfCoin category (marker 059_close_wolfcoin_lounge)
--   060  adds vip_lounge_tickets.position and rebuilds its primary key
--   061  adds repeat_awards and derives each row's ticket cost
--   065  replaces the premium catalogue with cash-priced items
--   066  rebases premium duration_slot from 0-based to 1-based
--
-- 058's and 060's Item Forge halves are NOT here. They belonged to the forge
-- chain, they were dead there, and they are gone; see 062_item_forge.sql.
--
-- Two statements in 057 look overridden and are not: the UPDATE that enables
-- the lounge categories (nothing later re-enables them -- 059 only disables
-- category 2), and the UPDATE that enables premium_shop_config for currency
-- 1, which 065 never writes. Deleting either closes the storefront for good.
--
-- Merged from: 056_vip_lounge_and_premium_shop.sql, 057_vip_lounge_and_premium_shop_content.sql, 058_vip_levels_and_forge_rewards.sql, 059_close_wolfcoin_lounge.sql, 060_level_tickets_and_forge_icons.sql, 061_vip_tickets_earned_per_spend.sql, 065_premium_shop_prices.sql, 066_premium_duration_slot_base.sql

-- --------------------------------------------------------------------------
-- from 056_vip_lounge_and_premium_shop.sql -- system account moved to 010

-- The two hidden storefronts: the VIP Lounge and the Premium Shop.
--
-- Both are entirely server driven. Neither has a client-side .dat catalogue -
-- CShell ships only the artwork (WT_Interface\VipLounge\*.dtx,
-- WT_Interface\Inven_shop\iv_PremiumShop.dtx, premium_num.dtx) and the layout
-- scripts under wt_interface\attributes\section\viplounge. Every row, price and
-- ticket in both shops arrives over the wire, so all of it lives here.
--
--
-- VIP LOUNGE
-- ==========
--
-- sub_70828290 formats a row's leading UInt32 with string 154 "%d C", 153
-- "%d G" or 187 "%d WC" chosen by the packet's first byte, so that byte is the
-- CURRENCY, not the tab: 0 Cash, 1 Gold, 2 WolfCoin. The second byte is the
-- ticket grade, matching the ten tab buttons in viplounge.txt - Identity 0..7
-- are FirstBuyer, Daily, Weekly, Monthly, Quarter, HalfYear, Year and VVip
-- (grade names are strings 9490..9497); Identity 8 and 9 are the intro and
-- best-buyer pages, which carry no item list.
--
-- Guide string 9482 states the rule the ticket tables implement: "the target
-- amount per grade - when each amount is reached a ticket is issued once".
-- 9485 adds that tickets are deleted when the event period ends. Purchase cost
-- is fixed by string 12021: the ticket balance falls by the NUMBER OF ITEMS
-- granted, so a single item costs one ticket and an N-item set costs N.
--
--
-- PREMIUM SHOP
-- ============
--
-- String 1343 describes the gate: a shop "specially provided to VIP customers
-- who have spent more than N Cash in the daily purchase total", and 1344 adds
-- that the spend resets every 24 hours. 0x146D carries the target and the
-- player's current spend, which premiumshoppage.txt renders as
-- TargetAmountCash and MyCurrentUsedCash.
--
-- Purchases reuse the ordinary shop buy path; there is no premium buy opcode.
-- Rejections travel through the section error virtual (sub_70637AD0) as the
-- UInt16 codes 0x601..0x609, which is why per-item stock and per-user limits
-- are stored here rather than being left to the client.

-- ---------------------------------------------------------------------------
-- Spend ledger. One daily bucket per user and currency feeds both systems: the
-- Premium Shop reads today's row, the VIP Lounge sums the rows inside the
-- running event period.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS user_currency_spend (
    user_id integer NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    -- Server currency codes, as used by purchase orders: 1 Cash, 2 WolfCoin,
    -- 4 Gold. The client's VIP/shop category enum (0/1/2) is a separate
    -- numbering and is translated in Go, never stored.
    currency smallint NOT NULL CHECK (currency IN (1, 2, 4)),
    spent_on date NOT NULL,
    amount bigint NOT NULL DEFAULT 0 CHECK (amount >= 0),
    PRIMARY KEY (user_id, currency, spent_on)
);

CREATE INDEX IF NOT EXISTS user_currency_spend_day_idx
    ON user_currency_spend (spent_on DESC, currency);

-- ---------------------------------------------------------------------------
-- VIP Lounge event periods, one per currency category.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS vip_lounge_events (
    category smallint PRIMARY KEY CHECK (category BETWEEN 0 AND 2),
    enabled boolean NOT NULL DEFAULT false,
    starts_on date NOT NULL DEFAULT CURRENT_DATE,
    ends_on date NOT NULL DEFAULT CURRENT_DATE,
    -- String 12031: some events pay tickets only to accounts that have never
    -- bought a paid item before.
    first_buyers_only boolean NOT NULL DEFAULT false,
    -- sub_70703C10 copies both labels into 15-byte fields and NUL terminates
    -- them, so 14 characters is the hard ceiling. They are shown verbatim as
    -- the event's start and end dates.
    start_label varchar(14) NOT NULL DEFAULT '',
    end_label varchar(14) NOT NULL DEFAULT '',
    CHECK (ends_on >= starts_on)
);

-- ---------------------------------------------------------------------------
-- The eight ticket grades of each category.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS vip_lounge_grades (
    category smallint NOT NULL REFERENCES vip_lounge_events(category) ON DELETE CASCADE,
    grade smallint NOT NULL CHECK (grade BETWEEN 0 AND 7),
    enabled boolean NOT NULL DEFAULT false,
    -- Cumulative spend inside the event period that issues one ticket. Zero
    -- means the grade never pays out on its own.
    target_amount bigint NOT NULL DEFAULT 0 CHECK (target_amount BETWEEN 0 AND 4294967295),
    PRIMARY KEY (category, grade)
);

-- ---------------------------------------------------------------------------
-- Rows of one grade page. sub_70828290 walks exactly five 108-byte records
-- (offset 0 to 540 in steps of 108), so positions above 4 would never render.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS vip_lounge_rows (
    category smallint NOT NULL,
    grade smallint NOT NULL,
    position smallint NOT NULL CHECK (position BETWEEN 0 AND 4),
    -- 0 renders one item list, 1 renders a set of up to three lists.
    kind smallint NOT NULL DEFAULT 0 CHECK (kind IN (0, 1)),
    -- The UInt32 the row prints through the currency format string: the spend
    -- this row's grade is worth.
    target_amount bigint NOT NULL DEFAULT 0 CHECK (target_amount BETWEEN 0 AND 4294967295),
    -- The UInt16 the row prints as a plain number next to the target.
    row_number integer NOT NULL DEFAULT 0 CHECK (row_number BETWEEN 0 AND 65535),
    enabled boolean NOT NULL DEFAULT true,
    PRIMARY KEY (category, grade, position),
    FOREIGN KEY (category, grade) REFERENCES vip_lounge_grades (category, grade) ON DELETE CASCADE
);

-- ---------------------------------------------------------------------------
-- Items inside a row. list_index is always 0 for a simple row; a set row uses
-- 0..2, the three sub-lists sub_707995A0 accepts before it stops parsing.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS vip_lounge_row_items (
    category smallint NOT NULL,
    grade smallint NOT NULL,
    position smallint NOT NULL,
    list_index smallint NOT NULL DEFAULT 0 CHECK (list_index BETWEEN 0 AND 2),
    item_index smallint NOT NULL CHECK (item_index BETWEEN 0 AND 254),
    item_id integer NOT NULL CHECK (item_id BETWEEN 1 AND 65535),
    -- sub_7081AF10 renders 0 with string 12027 "%d D" and 1 with 12028 "%d T",
    -- so this is the WolfTeam duration family: days or uses.
    duration_type smallint NOT NULL DEFAULT 0 CHECK (duration_type IN (0, 1)),
    duration_value integer NOT NULL CHECK (duration_value BETWEEN 0 AND 65535),
    -- stock_total 0 hides the "Stock Item : %d" label entirely (string 12029);
    -- otherwise the client prints stock_total - sold_count and greys the row
    -- out at zero.
    stock_total integer NOT NULL DEFAULT 0 CHECK (stock_total BETWEEN 0 AND 65535),
    sold_count integer NOT NULL DEFAULT 0 CHECK (sold_count BETWEEN 0 AND 65535),
    PRIMARY KEY (category, grade, position, list_index, item_index),
    FOREIGN KEY (category, grade, position)
        REFERENCES vip_lounge_rows (category, grade, position) ON DELETE CASCADE,
    CHECK (stock_total = 0 OR sold_count <= stock_total)
);

-- ---------------------------------------------------------------------------
-- Ticket balances. issued_on records the event period a balance belongs to so
-- a new period resets it without a scheduled job, matching string 12026
-- ("the VIP lounge period ended and was reset").
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS vip_lounge_tickets (
    user_id integer NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    category smallint NOT NULL CHECK (category BETWEEN 0 AND 2),
    grade smallint NOT NULL CHECK (grade BETWEEN 0 AND 7),
    issued_on date NOT NULL,
    tickets integer NOT NULL DEFAULT 0 CHECK (tickets BETWEEN 0 AND 65535),
    -- Guide string 9482: each grade pays out once per period.
    awarded boolean NOT NULL DEFAULT false,
    PRIMARY KEY (user_id, category, grade)
);

-- ---------------------------------------------------------------------------
-- Premium Shop. One gate row per currency; only the Cash row is used by the
-- stock client, but the column keeps the door open for the other two.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS premium_shop_config (
    currency smallint PRIMARY KEY CHECK (currency IN (1, 2, 4)),
    enabled boolean NOT NULL DEFAULT false,
    target_amount bigint NOT NULL DEFAULT 3000 CHECK (target_amount BETWEEN 0 AND 4294967295)
);

CREATE TABLE IF NOT EXISTS premium_shop_items (
    item_id integer PRIMARY KEY CHECK (item_id BETWEEN 1 AND 65535),
    position smallint NOT NULL DEFAULT 0 CHECK (position BETWEEN 0 AND 255),
    enabled boolean NOT NULL DEFAULT true,
    -- sub_7063A9D0 copies these two bytes straight into the client's item
    -- entry (fields 0 and 7). Zero is the neutral value the character-shop
    -- list also sends.
    entry_flag smallint NOT NULL DEFAULT 0 CHECK (entry_flag BETWEEN 0 AND 255),
    entry_kind smallint NOT NULL DEFAULT 0 CHECK (entry_kind BETWEEN 0 AND 255),
    -- price_mode is the record byte sub_7063A9D0 switches on: 0 writes only
    -- the currency named by price_currency, 255 writes every currency table.
    price_mode smallint NOT NULL DEFAULT 0 CHECK (price_mode BETWEEN 0 AND 255),
    -- Client currency enum: 0 Cash, 1 Gold, 2 WolfCoin - the same numbering
    -- the W-Pack catalogue uses.
    price_currency smallint NOT NULL DEFAULT 0 CHECK (price_currency BETWEEN 0 AND 2),
    -- Two UInt32 and two UInt8 record fields that 0x146D carries but no
    -- decoded client path consumes. Left configurable rather than invented.
    reserved_a bigint NOT NULL DEFAULT 0 CHECK (reserved_a BETWEEN 0 AND 4294967295),
    reserved_b bigint NOT NULL DEFAULT 0 CHECK (reserved_b BETWEEN 0 AND 4294967295),
    reserved_c smallint NOT NULL DEFAULT 0 CHECK (reserved_c BETWEEN 0 AND 255),
    reserved_d smallint NOT NULL DEFAULT 0 CHECK (reserved_d BETWEEN 0 AND 255),
    -- Availability. stock_total 0 is unlimited; per_user_limit 0 is unlimited
    -- and is counted per calendar day, the same window as the spend gate.
    stock_total integer NOT NULL DEFAULT 0 CHECK (stock_total >= 0),
    sold_count integer NOT NULL DEFAULT 0 CHECK (sold_count >= 0),
    per_user_limit smallint NOT NULL DEFAULT 0 CHECK (per_user_limit >= 0),
    updated_at timestamptz NOT NULL DEFAULT now(),
    CHECK (stock_total = 0 OR sold_count <= stock_total)
);

CREATE INDEX IF NOT EXISTS premium_shop_items_position_idx
    ON premium_shop_items (position, item_id) WHERE enabled;

CREATE TABLE IF NOT EXISTS premium_shop_item_prices (
    item_id integer NOT NULL REFERENCES premium_shop_items(item_id) ON DELETE CASCADE,
    option_index smallint NOT NULL CHECK (option_index BETWEEN 0 AND 5),
    -- The duration slot the price belongs to. sub_7063A9D0 folds 7 to 6, so
    -- the client keeps seven slots; shopdata's fixed ladder is
    -- 1, 7, 30, 90, 180 days and permanent.
    duration_slot smallint NOT NULL CHECK (duration_slot BETWEEN 0 AND 6),
    price bigint NOT NULL DEFAULT 0 CHECK (price BETWEEN 0 AND 4294967295),
    -- The second UInt32 of each option; the W-Pack catalogue uses the same
    -- position for the WolfCoin reward paid on purchase.
    wolf_coin_reward bigint NOT NULL DEFAULT 0 CHECK (wolf_coin_reward BETWEEN 0 AND 4294967295),
    -- Days granted when this option is bought. Zero means permanent.
    days integer NOT NULL DEFAULT 0 CHECK (days BETWEEN 0 AND 3650),
    PRIMARY KEY (item_id, option_index)
);

CREATE TABLE IF NOT EXISTS premium_shop_purchases (
    user_id integer NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    item_id integer NOT NULL REFERENCES premium_shop_items(item_id) ON DELETE CASCADE,
    purchased_on date NOT NULL,
    quantity integer NOT NULL DEFAULT 0 CHECK (quantity >= 0),
    PRIMARY KEY (user_id, item_id, purchased_on)
);

-- ---------------------------------------------------------------------------
-- Seed. Everything ships disabled: an operator turns each category on from the
-- administration panel once its rows are filled in, exactly as the W-Pack
-- products are edited.
-- ---------------------------------------------------------------------------
-- String 12035: TAKE delivers to the gift box ("please check your gift box"),
-- and a gift cannot be sent by a user to themselves, so the lounge needs its
-- own system account exactly as the Item Forge and Lucky Box do.
-- Moved 2026-09-12 to 010_core_account_schema.sql, where all six system
-- accounts are created together. Their order there is load-bearing: it is
-- what gives this one id 6.

INSERT INTO vip_lounge_events (category, enabled, first_buyers_only) VALUES
    (0, false, false), (1, false, false), (2, false, false)
ON CONFLICT (category) DO NOTHING;

INSERT INTO vip_lounge_grades (category, grade, enabled, target_amount)
SELECT category, grade, false, 0
FROM generate_series(0, 2) AS category, generate_series(0, 7) AS grade
ON CONFLICT (category, grade) DO NOTHING;

INSERT INTO premium_shop_config (currency, enabled, target_amount) VALUES
    (1, false, 3000), (2, false, 3000), (4, false, 100000)
ON CONFLICT (currency) DO NOTHING;

COMMENT ON TABLE user_currency_spend IS
    'Daily spend buckets feeding the Premium Shop gate and VIP Lounge ticket issue.';
COMMENT ON TABLE vip_lounge_events IS
    'One VIP Lounge event period per currency category (0 Cash, 1 Gold, 2 WolfCoin).';
COMMENT ON TABLE vip_lounge_row_items IS
    'VIP Lounge items. Each granted item costs the player exactly one ticket.';
COMMENT ON TABLE premium_shop_items IS
    'Server-authoritative 0x146D catalogue; purchases reuse the ordinary shop buy path.';

-- --------------------------------------------------------------------------
-- from 057_vip_lounge_and_premium_shop_content.sql

-- Turns both hidden storefronts on and fills them with real content.
--
-- Every item ID below was checked against shopdata.dat: all of them exist and
-- carry at least one purchase option, so the client can render each name, icon
-- and preview. The three categories are split by the currency they measure, and
-- the reward line follows the shop family that currency actually sells:
--
--   0 Nakit   - the Cash "Pro / Ultimate" line
--   1 Altin   - the Gold classic line
--   2 KP      - the WolfCoin rarities (Barut, Ates, Full Moon, Raynor, Bane)
--
-- ---------------------------------------------------------------------------
-- Tickets per grade
-- ---------------------------------------------------------------------------
-- String 12021 charges one ticket per item granted, and guide string 9482
-- issues a grade's tickets exactly once. A grade that awarded a single ticket
-- could therefore never hand out a multi-item set, which would leave the whole
-- set feature unreachable. tickets_awarded makes the award match the content:
-- the lower grades pay one ticket (pick one reward), the upper grades pay two
-- to four, so a player can either take several single rewards or one set.

ALTER TABLE vip_lounge_grades
    ADD COLUMN IF NOT EXISTS tickets_awarded smallint NOT NULL DEFAULT 1
    CHECK (tickets_awarded BETWEEN 1 AND 255);

-- ---------------------------------------------------------------------------
-- Seed guard
-- ---------------------------------------------------------------------------
-- Migrations re-run on every start, so the content below must not overwrite an
-- operator's edits. Everything is applied only while the lounge is still
-- pristine: no row has ever been defined for any category.
DO $m057_1$
DECLARE
    pristine boolean;
BEGIN
    SELECT NOT EXISTS (SELECT 1 FROM vip_lounge_rows) INTO pristine;
    IF NOT pristine THEN
        RAISE NOTICE 'VIP Lounge already configured; content seed skipped';
        RETURN;
    END IF;

    -- Open all three categories for a year. The dates are only the window the
    -- tickets live in; the panel is where they get adjusted afterwards.
    UPDATE vip_lounge_events SET
        enabled = true,
        starts_on = CURRENT_DATE,
        ends_on = CURRENT_DATE + 365,
        first_buyers_only = false,
        start_label = to_char(CURRENT_DATE, 'DD.MM.YYYY'),
        end_label = to_char(CURRENT_DATE + 365, 'DD.MM.YYYY');

    -- Grade ladder. Targets are cumulative spend inside the period, calibrated
    -- against the real price scale in shopdata: a 30-day cash weapon is around
    -- 12k-60k, a gold one around 56k, a WolfCoin one around 80k.
    UPDATE vip_lounge_grades SET enabled = true, tickets_awarded = t.tickets, target_amount = t.target
    FROM (VALUES
        -- Nakit
        (0,0,3000::bigint,1),(0,1,10000,1),(0,2,25000,1),(0,3,60000,2),
        (0,4,150000,2),(0,5,300000,3),(0,6,600000,3),(0,7,1000000,4),
        -- Altin
        (1,0,20000,1),(1,1,60000,1),(1,2,150000,1),(1,3,400000,2),
        (1,4,1000000,2),(1,5,2000000,3),(1,6,4000000,3),(1,7,8000000,4),
        -- KP
        (2,0,10000,1),(2,1,30000,1),(2,2,80000,1),(2,3,200000,2),
        (2,4,500000,2),(2,5,1000000,3),(2,6,2000000,3),(2,7,4000000,4)
    ) AS t(category, grade, target, tickets)
    WHERE vip_lounge_grades.category = t.category AND vip_lounge_grades.grade = t.grade;

    -- -----------------------------------------------------------------------
    -- Rows. position is the slot on the page (five render), kind 0 is a single
    -- list and kind 1 is a set, target_amount and row_number are the two
    -- numbers the row prints beside its items.
    -- -----------------------------------------------------------------------
    INSERT INTO vip_lounge_rows (category, grade, position, kind, target_amount, row_number)
    SELECT g.category, g.grade, p.position,
           CASE WHEN p.position = 4 AND g.grade >= 3 THEN 1 ELSE 0 END,
           g.target_amount, p.position + 1
    FROM vip_lounge_grades g, generate_series(0, 4) AS p(position)
    WHERE g.enabled;

    -- -----------------------------------------------------------------------
    -- Items. Columns are category, grade, position, list, index, item, duration
    -- family (0 days / 1 uses), duration value and stock (0 = unlimited).
    -- -----------------------------------------------------------------------
    INSERT INTO vip_lounge_row_items
        (category, grade, position, list_index, item_index, item_id, duration_type, duration_value, stock_total)
    VALUES
    -- ================= 0 NAKIT VIP =================
    -- FIRST: hosgeldin odulleri
    (0,0,0,0,0, 2076,0,30,0),   -- Dikis Tutmaz Pro
    (0,0,1,0,0, 8602,0,30,0),   -- EM-32 MC
    (0,0,2,0,0,13005,0,30,0),   -- 15C Baslangic Seviyesi Canta
    (0,0,3,0,0,10001,0, 7,0),   -- Hizli Gelisim Puani
    (0,0,4,0,0,16011,0, 7,0),   -- Olumcul Pence
    -- DAILY
    (0,1,0,0,0, 3457,0, 7,0),   -- EM468 BGG Pro
    (0,1,1,0,0, 1031,0, 7,0),   -- TAB-15 Pro
    (0,1,2,0,0, 2043,0,30,0),   -- WSW Sonbahar
    (0,1,3,0,0,10002,0, 7,0),   -- Hizli ALTIN
    (0,1,4,0,0, 9052,0, 7,0),   -- Ani Bomba Pro
    -- WEEKLY
    (0,2,0,0,0, 3093,0,30,0),   -- ELWRCi M6A2 GL
    (0,2,1,0,0, 6065,0,30,0),   -- I-115 T 8Bit
    (0,2,2,0,0, 2046,0,30,0),   -- Modern Balta Pro
    (0,2,3,0,0,10003,0,30,0),   -- Hizli Gelisim Puani + ALTIN
    (0,2,4,0,0,18002,0,30,0),   -- Kurt Bakisi x1.7
    -- MONTHLY (2 bilet; son satir iki secenekli set)
    (0,3,0,0,0, 3192,0,30,0),   -- AS-BAL Vahsi
    (0,3,1,0,0, 6062,0,30,0),   -- Zaitsev Col
    (0,3,2,0,0, 1036,0,30,0),   -- Big Kid Pro
    (0,3,3,0,0, 2064,0,30,0),   -- Ejder Baltasi Pro
    (0,3,4,0,0,13006,0,30,0),   -- SET A: 20C Uzman Cantasi
    (0,3,4,0,1,10016,0,30,0),   --        Sifir Ceza Etkisi
    (0,3,4,1,0,10017,0,30,0),   -- SET B: Intihar Engelleyici
    (0,3,4,1,1,10018,0,30,0),   --        Ek Dokunulmazlik Suresi
    -- QUARTER (2 bilet)
    (0,4,0,0,0, 3206,0,30,0),   -- AKEI-47 Ultimate Pro
    (0,4,1,0,0, 3207,0,30,0),   -- EM4A1 Ultimate Pro
    (0,4,2,0,0, 6071,0,30,0),   -- Zaitsev Ultimate
    (0,4,3,0,0, 7161,0,30,0),   -- UTX-15 Ultimate
    (0,4,4,0,0, 3255,0,30,0),   -- SET A: HKE417 Ultimate
    (0,4,4,0,1, 3211,0,30,0),   --        Plazma Tufegi Pro
    (0,4,4,1,0, 5026,0,30,0),   -- SET B: Ghost EM4 BSG Pro
    (0,4,4,1,1, 8507,0,30,0),   --        EM-134 Minigun
    -- HALF (3 bilet)
    (0,5,0,0,0,30009,0,30,0),   -- Lin meiling
    (0,5,1,0,0,30072,0, 7,0),   -- Sarah Linda Ozel Versiyon
    (0,5,2,0,0,30118,0,30,0),   -- Geremi Song(3G) Muharebe
    (0,5,3,0,0,16014,0,90,0),   -- Harika Pence
    (0,5,4,0,0,30002,0,30,0),   -- SET: Christopher Smith
    (0,5,4,0,1,31045,0,30,0),   --      CS-H12S Sapka
    (0,5,4,0,2,32038,0,30,0),   --      CS-U10S Eldiven
    -- YEAR (3 bilet)
    (0,6,0,0,0, 3206,0,90,0),   -- AKEI-47 Ultimate Pro 90 gun
    (0,6,1,0,0, 6071,0,90,0),   -- Zaitsev Ultimate 90 gun
    (0,6,2,0,0,18003,0,90,0),   -- Kurt Bakisi x2
    (0,6,3,0,0,10025,0,30,0),   -- En Hizli Gelisim Puani + ALTIN
    (0,6,4,0,0,16016,0,90,0),   -- SET: Ofke Pencesi
    (0,6,4,0,1,16018,0,90,0),   --      Mor Pence
    (0,6,4,0,2,10015,0,30,0),   --      Ek %60 Gelisim Puani
    -- VVIP (4 bilet; ilk iki satir sinirli stoklu)
    (0,7,0,0,0, 3207,0,90,100), -- EM4A1 Ultimate Pro 90 gun
    (0,7,1,0,0, 3255,0,90,100), -- HKE417 Ultimate 90 gun
    (0,7,2,0,0, 7161,0,90,0),   -- UTX-15 Ultimate 90 gun
    (0,7,3,0,0, 3211,0,90,0),   -- Plazma Tufegi Pro 90 gun
    (0,7,4,0,0, 3206,0,30,0),   -- SET: AKEI-47 Ultimate Pro
    (0,7,4,0,1, 9055,0,30,0),   --      Atomik Bomba Pro
    (0,7,4,0,2, 2076,0,30,0),   --      Dikis Tutmaz Pro
    (0,7,4,0,3,13008,0,30,0),   --      Savasci Cantasi

    -- ================= 1 ALTIN VIP =================
    -- FIRST
    (1,0,0,0,0, 1002,0,30,0),   -- GLOC-17
    (1,0,1,0,0, 1004,0,30,0),   -- USF-40
    (1,0,2,0,0, 2003,0,30,0),   -- C5-TFK
    (1,0,3,0,0, 2015,0,30,0),   -- WSW
    (1,0,4,0,0, 8701,0,30,0),   -- GD AWFL
    -- DAILY
    (1,1,0,0,0, 3001,0,30,0),   -- EM-16A2
    (1,1,1,0,0, 3003,0,30,0),   -- ESA-80 BT
    (1,1,2,0,0, 7002,0,30,0),   -- EM-3 P
    (1,1,3,0,0, 5002,0,30,0),   -- MEC-11
    (1,1,4,0,0, 6007,0,30,0),   -- EM-40 T
    -- WEEKLY
    (1,2,0,0,0, 3006,0,30,0),   -- AKEI-47 PMC
    (1,2,1,0,0, 3011,0,30,0),   -- SCAL WT
    (1,2,2,0,0, 3019,0,30,0),   -- AKEI-47 ST
    (1,2,3,0,0, 6004,0,30,0),   -- I-115 T
    (1,2,4,0,0, 8002,0,30,0),   -- WT MG-1
    -- MONTHLY
    (1,3,0,0,0, 3070,0,30,0),   -- Z-36C WT AT
    (1,3,1,0,0, 3125,0,30,0),   -- C-95 SL
    (1,3,2,0,0, 3128,0,30,0),   -- HKEI - MP7A1 PX
    (1,3,3,0,0, 3129,0,30,0),   -- SZ-550 SL
    (1,3,4,0,0, 5024,0,30,0),   -- SET A: Ghost EM4
    (1,3,4,0,1, 8003,0,30,0),   --        WT MG-1 MC
    (1,3,4,1,0, 5005,0,30,0),   -- SET B: UMF-45 WT
    (1,3,4,1,1, 7501,0,30,0),   --        EM-60 PT
    -- QUARTER
    (1,4,0,0,0, 3301,0,30,0),   -- EXK-8 MC
    (1,4,1,0,0, 6026,0,30,0),   -- ESL-8
    (1,4,2,0,0, 6042,0,30,0),   -- PSZ-1
    (1,4,3,0,0, 7050,0,30,0),   -- PSZ-1 (OLD)
    (1,4,4,0,0, 5024,0, 7,0),   -- SET A: Ghost EM4
    (1,4,4,0,1, 3070,0, 7,0),   --        Z-36C WT AT
    (1,4,4,1,0, 3125,0, 7,0),   -- SET B: C-95 SL
    (1,4,4,1,1, 3129,0, 7,0),   --        SZ-550 SL
    -- HALF
    (1,5,0,0,0,30001,0,30,0),   -- Angela Mao
    (1,5,1,0,0,30002,0,30,0),   -- Christopher Smith
    (1,5,2,0,0,30003,0,30,0),   -- Adriana Tenorio
    (1,5,3,0,0,30004,0,30,0),   -- Pedro Gomes
    (1,5,4,0,0, 3301,0,30,0),   -- SET: EXK-8 MC
    (1,5,4,0,1, 6042,0,30,0),   --      PSZ-1
    (1,5,4,0,2, 5024,0,30,0),   --      Ghost EM4
    -- YEAR
    (1,6,0,0,0, 3301,0,90,0),   -- EXK-8 MC 90 gun
    (1,6,1,0,0, 6042,0,90,0),   -- PSZ-1 90 gun
    (1,6,2,0,0, 5024,0,90,0),   -- Ghost EM4 90 gun
    (1,6,3,0,0, 7050,0,90,0),   -- PSZ-1 (OLD) 90 gun
    (1,6,4,0,0,30001,0,30,0),   -- SET: Angela Mao
    (1,6,4,0,1,31045,0,30,0),   --      CS-H12S Sapka
    (1,6,4,0,2,32038,0,30,0),   --      CS-U10S Eldiven
    -- VVIP
    (1,7,0,0,0, 3301,0,180,100),-- EXK-8 MC 180 gun
    (1,7,1,0,0, 6042,0,180,100),-- PSZ-1 180 gun
    (1,7,2,0,0, 8003,0,180,0),  -- WT MG-1 MC 180 gun
    (1,7,3,0,0,30002,0,90,0),   -- Christopher Smith 90 gun
    (1,7,4,0,0, 3006,0,90,0),   -- SET: AKEI-47 PMC
    (1,7,4,0,1, 6004,0,90,0),   --      I-115 T
    (1,7,4,0,2, 5005,0,90,0),   --      UMF-45 WT
    (1,7,4,0,3, 7501,0,90,0),   --      EM-60 PT

    -- ================= 2 KP VIP =================
    -- FIRST
    (2,0,0,0,0, 2009,0,30,0),   -- RMK4
    (2,0,1,0,0, 2079,0,30,0),   -- Dikis Tutmaz
    (2,0,2,0,0, 2007,0,30,0),   -- T1 Balta
    (2,0,3,0,0, 3002,0,30,0),   -- AKEI-47 Klasik
    (2,0,4,0,0, 1039,0, 7,0),   -- PI8S
    -- DAILY
    (2,1,0,0,0, 1039,0,30,0),   -- PI8S
    (2,1,1,0,0, 1041,0,30,0),   -- Kanuni16
    (2,1,2,0,0, 2049,0,30,0),   -- Modern Balta
    (2,1,3,0,0, 8504,0,30,0),   -- RPZ-7
    (2,1,4,0,0,30011,0, 7,0),   -- Angela Mao Ozel Versiyon
    -- WEEKLY
    (2,2,0,0,0,30012,0, 7,0),   -- Christopher Smith Ozel Versiyon
    (2,2,1,0,0,30013,0, 7,0),   -- Adriana Tenorio Ozel Versiyon
    (2,2,2,0,0,30014,0, 7,0),   -- Pedro Gomes Ozel Versiyon
    (2,2,3,0,0, 8506,0, 7,0),   -- EM202
    (2,2,4,0,0, 1035,0, 7,0),   -- Magnum G
    -- MONTHLY
    (2,3,0,0,0, 1035,0,30,0),   -- Magnum G
    (2,3,1,0,0, 1037,0, 7,0),   -- Big Kid
    (2,3,2,0,0, 2073,0, 7,0),   -- Mizrak
    (2,3,3,0,0,30023,0, 7,0),   -- Marien Arnault Ozel Versiyon
    (2,3,4,0,0,30011,0, 7,0),   -- SET A: Angela Mao Ozel
    (2,3,4,0,1,30012,0, 7,0),   --        Christopher Smith Ozel
    (2,3,4,1,0,30013,0, 7,0),   -- SET B: Adriana Tenorio Ozel
    (2,3,4,1,1,30014,0, 7,0),   --        Pedro Gomes Ozel
    -- QUARTER
    (2,4,0,0,0, 2067,0,30,0),   -- Ejder Baltasi
    (2,4,1,0,0,30182,0,30,0),   -- Raynor
    (2,4,2,0,0,30183,0,30,0),   -- Bane
    (2,4,3,0,0, 3183,0, 7,0),   -- Full Moon
    (2,4,4,0,0, 3212,0, 7,0),   -- SET: Plazma Tufegi
    (2,4,4,0,1, 3183,0, 7,0),   --      Full Moon
    -- HALF
    (2,5,0,0,0,30164,0, 7,0),   -- Barut
    (2,5,1,0,0,30165,0, 7,0),   -- Ates
    (2,5,2,0,0,16015,0,30,0),   -- Kurt Pencesi
    (2,5,3,0,0,16020,0,30,0),   -- Kizil Pence
    (2,5,4,0,0, 2067,0,30,0),   -- SET: Ejder Baltasi
    (2,5,4,0,1, 1037,0, 7,0),   --      Big Kid
    (2,5,4,0,2, 8506,0, 7,0),   --      EM202
    -- YEAR
    (2,6,0,0,0,30182,0,30,0),   -- Raynor
    (2,6,1,0,0,30183,0,30,0),   -- Bane
    (2,6,2,0,0,16016,0,90,0),   -- Ofke Pencesi
    (2,6,3,0,0,16018,0,90,0),   -- Mor Pence
    (2,6,4,0,0,30164,0, 7,0),   -- SET: Barut
    (2,6,4,0,1,30165,0, 7,0),   --      Ates
    (2,6,4,0,2, 2073,0, 7,0),   --      Mizrak
    -- VVIP
    (2,7,0,0,0,30164,0, 7,100), -- Barut
    (2,7,1,0,0,30165,0, 7,100), -- Ates
    (2,7,2,0,0, 3183,0, 7,0),   -- Full Moon
    (2,7,3,0,0, 3212,0, 7,0),   -- Plazma Tufegi
    (2,7,4,0,0,30182,0,30,0),   -- SET: Raynor
    (2,7,4,0,1,30183,0,30,0),   --      Bane
    (2,7,4,0,2, 2067,0,30,0),   --      Ejder Baltasi
    (2,7,4,0,3, 1037,0, 7,0);   --      Big Kid

    RAISE NOTICE 'VIP Lounge content seeded';
END
$m057_1$;

-- ---------------------------------------------------------------------------
-- Premium Shop
-- ---------------------------------------------------------------------------
-- The gate is the Cash one the stock client reaches, at the 3000/day figure the
-- original shop text quotes. Prices are the premium catalogue's own: a premium
-- item is validated against these rows, not against shopdata, which is exactly
-- what CShell's dedicated 0x603 "price does not match" error implies.
--
-- duration_slot indexes the client's price columns over shopdata's fixed
-- ladder 1, 7, 30, 90, 180, permanent - so 1 is 7 days, 2 is 30, 3 is 90 and
-- 4 is 180. It must agree with the days column or the row renders one duration
-- and grants another.
DO $m057_2$
BEGIN
    IF EXISTS (SELECT 1 FROM premium_shop_items) THEN
        RAISE NOTICE 'Premium Shop already configured; content seed skipped';
        RETURN;
    END IF;

    UPDATE premium_shop_config SET enabled = true, target_amount = 3000 WHERE currency = 1;

    INSERT INTO premium_shop_items
        (item_id, position, enabled, price_currency, stock_total, per_user_limit)
    VALUES
        ( 3183, 0, true, 0,  50, 1),   -- Full Moon
        ( 3212, 1, true, 0,  50, 1),   -- Plazma Tufegi
        (30164, 2, true, 0,  30, 1),   -- Barut
        (30165, 3, true, 0,  30, 1),   -- Ates
        (30182, 4, true, 0,  50, 1),   -- Raynor
        (30183, 5, true, 0,  50, 1),   -- Bane
        ( 2067, 6, true, 0, 100, 1),   -- Ejder Baltasi
        ( 2073, 7, true, 0, 100, 2),   -- Mizrak
        ( 1037, 8, true, 0, 100, 2),   -- Big Kid
        ( 3301, 9, true, 0,   0, 3),   -- EXK-8 MC
        ( 6042,10, true, 0,   0, 3),   -- PSZ-1
        ( 5024,11, true, 0,   0, 3),   -- Ghost EM4
        ( 8003,12, true, 0,   0, 3),   -- WT MG-1 MC
        (16020,13, true, 0,   0, 5),   -- Kizil Pence
        (18003,14, true, 0,   0, 1);   -- Kurt Bakisi x2

    INSERT INTO premium_shop_item_prices
        (item_id, option_index, duration_slot, price, wolf_coin_reward, days)
    VALUES
        ( 3183, 0, 1, 250000, 2500,   7),
        ( 3212, 0, 1, 250000, 2500,   7),
        (30164, 0, 1, 400000, 4000,   7),
        (30165, 0, 1, 400000, 4000,   7),
        (30182, 0, 2, 350000, 3500,  30),
        (30183, 0, 2, 350000, 3500,  30),
        ( 2067, 0, 2, 300000, 3000,  30),
        ( 2073, 0, 1, 150000, 1500,   7),
        ( 1037, 0, 1, 120000, 1200,   7),
        ( 3301, 0, 2, 200000, 2000,  30),
        ( 6042, 0, 2, 180000, 1800,  30),
        ( 5024, 0, 2, 180000, 1800,  30),
        ( 8003, 0, 2, 150000, 1500,  30),
        (16020, 0, 2,  90000,  900,  30),
        (18003, 0, 4, 200000, 2000, 180);

    RAISE NOTICE 'Premium Shop content seeded';
END
$m057_2$;

COMMENT ON COLUMN vip_lounge_grades.tickets_awarded IS
    'Tickets issued once when the grade target is reached; a set costs one ticket per item.';

-- --------------------------------------------------------------------------
-- from 058_vip_levels_and_forge_rewards.sql -- VIP half; forge half deleted as dead

-- Reworks the VIP Lounge ticket engine to the level table the client actually
-- draws, and replaces the placeholder Item Forge rewards.
--
-- ---------------------------------------------------------------------------
-- What the client shows, from a live capture and the VVIP Salonu screen
-- ---------------------------------------------------------------------------
-- The grade page is a five-line table with the columns SEVIYE, SATIN ALINAN
-- MIKTAR, BILETLER and HEDIYE ESYA, plus "Su Anki Miktarim" at the bottom.
-- Mapping that onto 0x1445:
--
--   * the UInt32 header is "Su Anki Miktarim" - the player's own spend, NOT a
--     day countdown. The capture showed the server sending 366 (days left) and
--     the client printing "366 C".
--   * each row's UInt32 is SATIN ALINAN MIKTAR: the spend that opens that
--     level.
--   * each row's UInt16 is BILETLER: the tickets that level pays out. It was
--     modelled as a cosmetic row number before, which is why every level
--     showed the same amount and a made-up 1..5 counter.
--
-- So tickets are earned level by level as the player spends, and a grade's
-- balance is simply the sum of the levels reached minus what has been spent.
-- Nothing needs a per-grade award flag any more: the balance is derived, so
-- retuning a level immediately retunes every player's balance instead of
-- leaving stale awards behind.

-- Migrations re-run on every start, so the rename has to be conditional.
DO $m058_1$
BEGIN
    IF EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_name = 'vip_lounge_rows' AND column_name = 'row_number'
    ) THEN
        ALTER TABLE vip_lounge_rows RENAME COLUMN row_number TO tickets;
    END IF;
END
$m058_1$;
COMMENT ON COLUMN vip_lounge_rows.tickets IS
    'BILETLER: tickets this level pays once the spend reaches target_amount.';
COMMENT ON COLUMN vip_lounge_rows.target_amount IS
    'SATIN ALINAN MIKTAR: the period spend that opens this level.';

-- Only the spent side is stored now; the earned side is computed from the
-- levels the player has reached.
ALTER TABLE vip_lounge_tickets
    ADD COLUMN IF NOT EXISTS tickets_spent integer NOT NULL DEFAULT 0
    CHECK (tickets_spent >= 0);
ALTER TABLE vip_lounge_tickets DROP COLUMN IF EXISTS tickets;
ALTER TABLE vip_lounge_tickets DROP COLUMN IF EXISTS awarded;

-- Superseded by the per-level BILETLER column.
ALTER TABLE vip_lounge_grades DROP COLUMN IF EXISTS tickets_awarded;
COMMENT ON COLUMN vip_lounge_grades.target_amount IS
    'Informational: the spend at which this grade opens its first level.';

-- ---------------------------------------------------------------------------
-- Level ladder
-- ---------------------------------------------------------------------------
-- Every grade gets five ascending levels at 1x, 3x, 5x, 10x and 15x its base,
-- paying 1, 1, 2, 2 and 3 tickets. Reaching the top of a grade therefore hands
-- out nine tickets in total, which is what makes the four-item set on the last
-- level affordable. The bases follow the real price scale in shopdata.
--
-- Only applied while the levels are still exactly as the previous migration
-- left them - it wrote all five rows of a grade with one shared amount, so a
-- grade whose rows still share an amount has not been edited by hand.
DO $m058_2$
BEGIN
    IF EXISTS (
        SELECT 1 FROM vip_lounge_rows
        GROUP BY category, grade HAVING count(DISTINCT target_amount) > 1
    ) THEN
        RAISE NOTICE 'VIP Lounge levels already tuned by hand; ladder skipped';
        RETURN;
    END IF;

    UPDATE vip_lounge_rows r SET
        target_amount = b.base * (ARRAY[1, 3, 5, 10, 15])[r.position + 1],
        tickets       = (ARRAY[1, 1, 2, 2, 3])[r.position + 1]
    FROM (VALUES
        -- Nakit
        (0,0,200::bigint),(0,1,1000),(0,2,3000),(0,3,10000),
        (0,4,25000),(0,5,50000),(0,6,100000),(0,7,200000),
        -- Altin
        (1,0,2000),(1,1,10000),(1,2,30000),(1,3,100000),
        (1,4,250000),(1,5,500000),(1,6,1000000),(1,7,2000000),
        -- KP
        (2,0,1000),(2,1,5000),(2,2,15000),(2,3,50000),
        (2,4,125000),(2,5,250000),(2,6,500000),(2,7,1000000)
    ) AS b(category, grade, base)
    WHERE r.category = b.category AND r.grade = b.grade;

    UPDATE vip_lounge_grades g SET target_amount = b.base
    FROM (VALUES
        (0,0,200::bigint),(0,1,1000),(0,2,3000),(0,3,10000),
        (0,4,25000),(0,5,50000),(0,6,100000),(0,7,200000),
        (1,0,2000),(1,1,10000),(1,2,30000),(1,3,100000),
        (1,4,250000),(1,5,500000),(1,6,1000000),(1,7,2000000),
        (2,0,1000),(2,1,5000),(2,2,15000),(2,3,50000),
        (2,4,125000),(2,5,250000),(2,6,500000),(2,7,1000000)
    ) AS b(category, grade, base)
    WHERE g.category = b.category AND g.grade = b.grade;

    RAISE NOTICE 'VIP Lounge level ladder applied';
END
$m058_2$;

-- --------------------------------------------------------------------------
-- from 059_close_wolfcoin_lounge.sql

-- Closes the WolfCoin (KP) VIP Lounge category.
--
-- The inventory menu builds one button per category whose enabled byte in the
-- 0x1357 blob is exactly 1 (`sub_7063BC30` walks the 47-byte records at
-- blob+260). But the click dispatcher `sub_70638A30` only routes jump-table
-- cases 918 and 919 to `sub_70638150`, the 0x1464 builder; case 920 - the
-- third button - posts UI message 0x4000010 instead and never asks for a
-- lounge. So the KP button could be shown but never opened, which is worse
-- than not showing it at all.
--
-- The rows, levels and rewards stay in place: they cost nothing while the
-- category is closed and become usable immediately if the button is ever
-- fixed. The KP forge and the Premium Shop are unaffected - they are separate
-- blocks with their own enable flags, and they already sell the WolfCoin
-- rarities this category was carrying.

-- Guarded 2026-09-05: replayed on every start, this undid an operator who
-- re-enabled category 2 in the panel. Closing it is now the one-time default.
--
-- Read the note above before re-opening it: the shipped client shows the button
-- but routes its click away from the lounge, so an enabled category 2 is a
-- button that does nothing.
CREATE TABLE IF NOT EXISTS applied_fixes (name text PRIMARY KEY);

DO $m059_1$
BEGIN
    IF EXISTS (SELECT 1 FROM applied_fixes WHERE name = '059_close_wolfcoin_lounge') THEN
        RETURN;
    END IF;

    UPDATE vip_lounge_events SET enabled = false WHERE category = 2;

    INSERT INTO applied_fixes (name) VALUES ('059_close_wolfcoin_lounge');
END $m059_1$;

COMMENT ON TABLE vip_lounge_events IS
    'One VIP Lounge event period per currency category (0 Cash, 1 Gold, 2 WolfCoin). '
    'Category 2 is closed: the client build routes its button away from the lounge.';

-- --------------------------------------------------------------------------
-- from 060_level_tickets_and_forge_icons.sql -- VIP half; forge half deleted as dead

-- Tickets move from the grade to the LEVEL, and the Item Forge falls back to
-- rewards this client is known to have icons for.
--
-- ---------------------------------------------------------------------------
-- Per-level tickets
-- ---------------------------------------------------------------------------
-- The BILETLER column never moved because the server was sending each level's
-- configured payout, a constant. What a player actually wants to see there is
-- what they still hold at that level, so the balance is now tracked per level:
-- level L pays its own BILETLER once the spend reaches its SATIN ALINAN
-- MIKTAR, and taking a reward from row L spends L's tickets. The grade totals
-- in the ticket-count packet - the "SAHIP OLDUGUM BILETLER" page - are the sum
-- of that grade's levels, which is why that page was already correct.
--
-- Only the spent side is stored; the earned side stays derived from the spend.

ALTER TABLE vip_lounge_tickets
    ADD COLUMN IF NOT EXISTS position smallint NOT NULL DEFAULT 0
    CHECK (position BETWEEN 0 AND 4);

DO $m060_1$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conname = 'vip_lounge_tickets_pkey' AND conrelid = 'vip_lounge_tickets'::regclass
          AND array_length(conkey, 1) = 3
    ) THEN
        -- Balances were grade-wide before, so a per-level split of the old
        -- counter would be invented data. Clear it and let the derivation
        -- rebuild every balance from the spend that is still on record.
        DELETE FROM vip_lounge_tickets;
        ALTER TABLE vip_lounge_tickets DROP CONSTRAINT vip_lounge_tickets_pkey;
        ALTER TABLE vip_lounge_tickets ADD PRIMARY KEY (user_id, category, grade, position);
    END IF;
END
$m060_1$;

COMMENT ON TABLE vip_lounge_tickets IS
    'Tickets spent per level. The earned side is derived from user_currency_spend.';

-- ---------------------------------------------------------------------------
-- Level payouts
-- ---------------------------------------------------------------------------
-- With tickets held per level, a level has to pay for its own row. The last
-- level carries the set - up to four items, one ticket each - so the ladder
-- becomes 1, 2, 3, 4, 5 and every reward on the page is reachable from the
-- level it sits on. Applied only while the payouts are still the 1,1,2,2,3
-- the previous migration wrote.
DO $m060_2$
BEGIN
    IF EXISTS (
        SELECT 1 FROM vip_lounge_rows
        WHERE tickets <> (ARRAY[1, 1, 2, 2, 3])[position + 1]
    ) THEN
        RAISE NOTICE 'VIP Lounge payouts already tuned by hand; ladder skipped';
        RETURN;
    END IF;
    UPDATE vip_lounge_rows SET tickets = position + 1;
    RAISE NOTICE 'VIP Lounge level payouts set to 1..5';
END
$m060_2$;

-- --------------------------------------------------------------------------
-- from 061_vip_tickets_earned_per_spend.sql

-- VIP Lounge tickets accrue with spending instead of paying out once.
--
-- WHAT THE ORIGINAL DOES
-- ----------------------
-- Guide string 9482 is explicit: "등급 별 목표 수치 / 각 수치에 도달하면 1회에
-- 한하여 티켓이 발급됨" - the target amount per grade, and when each amount is
-- reached a ticket is issued ONCE ONLY. That is what this server shipped, and
-- it is why the BILETLER column read 1,2,3,4,5 down the page and never moved
-- again once the player's spend had passed every level.
--
-- WHAT THIS SERVER DOES INSTEAD
-- -----------------------------
-- The operator asked for tickets that keep coming as money is spent - "3000
-- nakit icin bir ticket" - so a level now pays every time its amount is spent
-- again: earned = floor(period spend / target amount) * tickets. The column
-- then reads straight off the spend ledger, which is the behaviour that was
-- asked for, and the numbers stop looking like the level index.
--
-- Nothing on the wire changes. sub_70828290 prints the row's UInt16 as a plain
-- number and gates both the row and the TAKE button on it being non-zero, so
-- any value from 0 to 65535 is legal; only the rule that produces it moved.
--
-- The switch is per grade so the original rule stays reachable, and grade 0 is
-- put back on it: that grade is FIRST-TICKET (string 9490), the first-purchase
-- tier, where paying out repeatedly makes no sense.

ALTER TABLE vip_lounge_grades
    ADD COLUMN IF NOT EXISTS repeat_awards boolean NOT NULL DEFAULT true;

COMMENT ON COLUMN vip_lounge_grades.repeat_awards IS
    'true: a level pays its tickets every time its amount is spent again '
    '(earned = floor(spend / target) * tickets). false: the original rule from '
    'string 9482 - one payout the first time the amount is reached.';

-- FIRST-TICKET is a first-purchase grade; it pays once. Guarded 2026-09-05 -
-- repeat_awards is editable from the panel, and replaying this set it back to
-- false on every restart.
CREATE TABLE IF NOT EXISTS applied_fixes (name text PRIMARY KEY);

DO $m061_1$
BEGIN
    IF EXISTS (SELECT 1 FROM applied_fixes WHERE name = '061_first_ticket_pays_once') THEN
        RETURN;
    END IF;

    UPDATE vip_lounge_grades SET repeat_awards = false WHERE grade = 0;

    INSERT INTO applied_fixes (name) VALUES ('061_first_ticket_pays_once');
END $m061_1$;

-- ---------------------------------------------------------------------------
-- The row payout is now "tickets per completed target", so the ladder that
-- made each level pay its own index has to be retuned. Guarded on that exact
-- pattern: an operator who has since tuned the payouts keeps their numbers.
-- ---------------------------------------------------------------------------
-- A payout of one would leave the set rows unaffordable: string 12021 charges
-- one ticket per item granted, so a four-item set costs four. Each level pays
-- what its dearest list costs, which keeps the standing rule that reaching a
-- level once affords one TAKE from it - and with repeat_awards a player who
-- spends twice as much can take it twice.
DO $m061_2$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM vip_lounge_rows WHERE tickets <> position + 1
    ) AND EXISTS (SELECT 1 FROM vip_lounge_rows) THEN
        UPDATE vip_lounge_rows r
        SET tickets = GREATEST(1, COALESCE((
                SELECT max(list.items)
                FROM (SELECT count(*) AS items
                      FROM vip_lounge_row_items i
                      WHERE i.category = r.category AND i.grade = r.grade
                        AND i.position = r.position
                      GROUP BY i.list_index) AS list), 1));
        RAISE NOTICE 'VIP Lounge level payouts set to the cost of one TAKE from the level';
    ELSE
        RAISE NOTICE 'VIP Lounge level payouts left as configured';
    END IF;
END $m061_2$;

COMMENT ON COLUMN vip_lounge_rows.tickets IS
    'Tickets this level grants each time its target_amount is spent. With '
    'vip_lounge_grades.repeat_awards it is paid once per completed multiple of '
    'the target; without it, once in total. The value reaches the client as the '
    'row UInt16, which is the players remaining balance for the level.';

-- --------------------------------------------------------------------------
-- from 065_premium_shop_prices.sql

-- The Premium Shop catalogue, rebuilt against what the client can actually buy.
--
-- WHAT WAS WRONG
-- --------------
-- A purchase was refused with CShell error 0x603 and the server log read:
--
--     premium shop purchase rejected item=1037 days=1 price=120000
--     reason="price does not match the catalogue"
--
-- The price was not the problem. Every one of the fifteen seeded items was
-- wrong in two ways at once:
--
--  1. NINE of them advertised a duration SLOT the item does not have. Item 1037
--     ("Big Kid") is sold in shopdata as `days:[7]` - one option, slot 0 - but
--     the catalogue offered slot 1. The client resolves the slot against the
--     item's own shopdata durations, found nothing at slot 1, and sent days=1;
--     no catalogue row matched (item, days) so the purchase was refused.
--
--  2. ALL FIFTEEN declared currency 0 (Cash) while shopdata sells none of them
--     for cash - they are WolfCoin or Gold items. The premium gate is the cash
--     one, so the shelf could never have lined up.
--
-- The prices compounded it: 400000, 350000, 300000 Cash, far above the
-- 150000 ceiling of the ordinary cash shelf.
--
-- WHAT THIS DOES
-- --------------
-- Every item below is sold for CASH in shopdata, at a duration slot that
-- really exists for that item, and the stored days is exactly
-- shopdata.days[slot] - so what the client resolves locally and what the server
-- validates are the same thing.
--
-- The Premium Shop is a reward shelf for players who have already spent, so
-- each price undercuts the ordinary one: 55% of the shopdata 30-day cash price,
-- rounded down to the nearest 500. That puts the whole shelf between 16500 and
-- 55000 - the "tens of thousands" the operator asked for - and every item is
-- comfortably inside the cash range the client handles. The WolfCoin bonus
-- stays at the 1% of price the original seed used.
--
-- Every item is also present in Forge.dat, which is the only hard evidence
-- available that this client has an icon for it.

DO $m065_1$
BEGIN
    -- Fingerprinted on one of the nine items whose duration slot did not
    -- exist. Once they are gone this migration has already run, and an
    -- operator's own catalogue is never overwritten.
    IF NOT EXISTS (SELECT 1 FROM premium_shop_items WHERE item_id IN (1037, 3183, 30164)) THEN
        RAISE NOTICE 'Premium Shop catalogue already rebuilt; left alone';
        RETURN;
    END IF;

    -- Prices cascade with their item.
    DELETE FROM premium_shop_items;

    INSERT INTO premium_shop_items
        (item_id, position, enabled, price_currency, stock_total, per_user_limit)
    VALUES
        -- SODB Pompali 8bit
        ( 1044,  0, true, 0,  50, 1),
        -- UZAS-12 DWI
        ( 7123,  1, true, 0,  50, 1),
        -- EMP-5 CS PX
        ( 3140,  2, true, 0,  50, 1),
        -- I-115 T PX
        ( 6030,  3, true, 0,  50, 1),
        -- Full Moon Pro
        ( 3182,  4, true, 0,  50, 1),
        -- EX-95
        ( 3220,  5, true, 0,  30, 1),
        -- MPT-77
        ( 3233,  6, true, 0,  30, 1),
        -- LongClaw
        ( 6050,  7, true, 0,  30, 1),
        -- EM202 Pro
        ( 8505,  8, true, 0,  30, 1),
        -- Z-3 C
        ( 3012,  9, true, 0,  30, 1),
        -- FANAS SL
        ( 3053, 10, true, 0,  20, 1),
        -- UMF-45 PT
        ( 5004, 11, true, 0,  20, 1),
        -- ETSR-1
        ( 6016, 12, true, 0,  20, 1),
        -- M6A2 Kurt
        ( 3162, 13, true, 0,  20, 1),
        -- AT-3G Kis
        ( 9050, 14, true, 0,  20, 1);

    INSERT INTO premium_shop_item_prices
        (item_id, option_index, duration_slot, days, price, wolf_coin_reward)
    VALUES
        -- SODB Pompali 8bit: shopdata 100000 N for 30 days
        ( 1044, 0, 2, 30,  55000,  550),
        -- UZAS-12 DWI: shopdata 100000 N for 30 days
        ( 7123, 0, 2, 30,  55000,  550),
        -- EMP-5 CS PX: shopdata 99000 N for 30 days
        ( 3140, 0, 2, 30,  54000,  540),
        -- I-115 T PX: shopdata 99000 N for 30 days
        ( 6030, 0, 2, 30,  54000,  540),
        -- Full Moon Pro: shopdata 60000 N for 30 days
        ( 3182, 0, 2, 30,  33000,  330),
        -- EX-95: shopdata 60000 N for 30 days
        ( 3220, 0, 2, 30,  33000,  330),
        -- MPT-77: shopdata 60000 N for 30 days
        ( 3233, 0, 2, 30,  33000,  330),
        -- LongClaw: shopdata 60000 N for 30 days
        ( 6050, 0, 2, 30,  33000,  330),
        -- EM202 Pro: shopdata 60000 N for 30 days
        ( 8505, 0, 2, 30,  33000,  330),
        -- Z-3 C: shopdata 49000 N for 30 days
        ( 3012, 0, 0, 30,  26500,  260),
        -- FANAS SL: shopdata 49000 N for 30 days
        ( 3053, 0, 0, 30,  26500,  260),
        -- UMF-45 PT: shopdata 49000 N for 30 days
        ( 5004, 0, 0, 30,  26500,  260),
        -- ETSR-1: shopdata 49000 N for 30 days
        ( 6016, 0, 0, 30,  26500,  260),
        -- M6A2 Kurt: shopdata 40000 N for 30 days
        ( 3162, 0, 2, 30,  22000,  220),
        -- AT-3G Kis: shopdata 30000 N for 30 days
        ( 9050, 0, 0, 30,  16500,  160);

    RAISE NOTICE 'Premium Shop catalogue rebuilt: 15 cash items, valid duration slots, 16500-55000 N';
END $m065_1$;

-- --------------------------------------------------------------------------
-- from 066_premium_duration_slot_base.sql

-- The Premium Shop duration slot is ONE-BASED and indexes the game's fixed
-- duration ladder, not the item's own shopdata options.
--
-- Migration 065 fixed the currency and picked items that really are sold for
-- cash, but it still wrote the slot as a zero-based index into each item's own
-- option list. Two live purchases pin the real rule:
--
--     catalogue slot 1  ->  client sent days=1     (item 1037, own slot 0 = 7d)
--     catalogue slot 2  ->  client sent days=7     (item 3220, own slot 2 = 30d)
--
-- Both are `ladder[slot - 1]` of the fixed ladder:
--
--     slot 1 = 1 day     slot 4 = 90 days
--     slot 2 = 7 days    slot 5 = 180 days
--     slot 3 = 30 days   slot 6 = permanent
--
-- Item 1037 settles that the ladder is global rather than per item: its only
-- shopdata option is 7 days, yet slot 1 produced days=1.
--
-- The failure this caused is deceptive. The client asks for a duration no
-- catalogue row carries, the match on (item, days) misses, and the server
-- answers "price does not match the catalogue" (CShell 0x603) - which points at
-- the price while the fault is in the duration.
--
-- Every seeded item is a 30-day offer, so every slot becomes 3. `days` was
-- already correct and is left alone; it is what the purchase is matched on.

CREATE TABLE IF NOT EXISTS applied_fixes (name text PRIMARY KEY);

-- Guarded 2026-09-05. duration_slot is edited from the Premium Shop page in the
-- panel, and this rebase replayed on every start - so an operator who set a
-- slot deliberately found it rewritten from `days` after the next restart.
-- The rebase is a one-time correction of the seeded rows, not a rule.
DO $m066_1$
DECLARE
    corrected integer;
BEGIN
    IF EXISTS (SELECT 1 FROM applied_fixes WHERE name = '066_premium_duration_slot_base') THEN
        RETURN;
    END IF;

    UPDATE premium_shop_item_prices
    SET duration_slot = CASE days
            WHEN   1 THEN 1
            WHEN   7 THEN 2
            WHEN  30 THEN 3
            WHEN  90 THEN 4
            WHEN 180 THEN 5
            WHEN   0 THEN 6
            ELSE duration_slot
        END
    WHERE days IN (0, 1, 7, 30, 90, 180)
      AND duration_slot <> CASE days
            WHEN   1 THEN 1
            WHEN   7 THEN 2
            WHEN  30 THEN 3
            WHEN  90 THEN 4
            WHEN 180 THEN 5
            WHEN   0 THEN 6
        END;
    GET DIAGNOSTICS corrected = ROW_COUNT;
    IF corrected > 0 THEN
        RAISE NOTICE 'Premium Shop duration slots rebased onto the 1-based ladder: % rows', corrected;
    ELSE
        RAISE NOTICE 'Premium Shop duration slots already on the 1-based ladder';
    END IF;

    INSERT INTO applied_fixes (name) VALUES ('066_premium_duration_slot_base');
END $m066_1$;

COMMENT ON COLUMN premium_shop_item_prices.duration_slot IS
    'ONE-BASED index into the fixed duration ladder the client resolves against: '
    '1=1d, 2=7d, 3=30d, 4=90d, 5=180d, 6=permanent. It is NOT an index into the '
    'item''s own shopdata options. A wrong slot makes the client request a '
    'duration no row carries, and the purchase is refused as a price mismatch.';
