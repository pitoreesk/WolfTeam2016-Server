-- Coupons and the in-game event system.
--
-- Two self-contained subsystems that share nothing but a gift sender. 039
-- creates the coupon tables and 063 grows them into the system the client
-- actually redeems against; 064 is the ETKINLIK quest system and touches
-- neither.
--
-- 063 has two UPDATEs that re-run on every deploy by design: one disables
-- malformed codes and one recomputes redeemed_count where it is still zero.
-- Both are convergent repairs, not seeds.
--
-- Merged from: 039_coupon_codes.sql, 063_coupon_system.sql, 064_event_system.sql

-- --------------------------------------------------------------------------
-- from 039_coupon_codes.sql

-- Coupon codes entered on the shop package page (request 0x1486, builder
-- sub_70743B60: {u32 kind, u8 len, ASCII code}; reply 0x1487 parser
-- sub_70744940: {u8 status, and on status 0 a length-prefixed result
-- string}). Codes are admin-defined one-per-account entitlements; claims
-- persist so a code cannot be redeemed twice by the same account.

CREATE TABLE IF NOT EXISTS coupons (
    code     TEXT PRIMARY KEY,
    item_id  INTEGER NOT NULL,
    days     INTEGER NOT NULL DEFAULT 0,
    quantity INTEGER NOT NULL DEFAULT 1,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS coupon_claims (
    user_id   INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    code      TEXT NOT NULL REFERENCES coupons(code) ON DELETE CASCADE,
    claimed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, code)
);

-- --------------------------------------------------------------------------
-- from 063_coupon_system.sql -- coupon_system account moved to 010

-- The coupon system, finally attached to the opcode the client actually uses.
--
-- WHAT WAS WRONG
-- --------------
-- Migration 039 created `coupons` / `coupon_claims` and the store grew a
-- RedeemCoupon that granted straight into the inventory - but it was bound to
-- request 0x1486, and 0x1486 was later PROVEN to be the Pride emblem buy
-- (WPrideMarkBuyDlg::OnCommand posts the only 0x8000088 that sends it). So the
-- code was never wired to a handler and the KUPON button did nothing.
--
-- THE REAL WIRE
-- -------------
-- `WCouponSystem` (wolfcouponsystem.txt) holds the code in FOUR EditBox
-- controls named pInputBox, Identity 0..3 - four characters each, sixteen in
-- total. Its OnCommand (vtable slot 36, sub_707B7830) validates every
-- character with sub_70620C40, which accepts 0-9, A-Z and a-z and nothing
-- else, then sends through sub_7070CA70:
--
--     0x138A   u8 length, length x ASCII        (17 bytes for a 16-char code)
--
-- A live capture confirms it byte for byte: `10 41 41 ... 41` for sixteen
-- typed A's.
--
-- No handler for 0x138B exists anywhere in CShell and the coupon dialog's own
-- packet slot is the generic no-op, so the client learns the outcome the way
-- every other reward system tells it - the gift arrives in the gift box. The
-- server still answers, because an unanswered request is retried: the capture
-- caught the same code sent twice.
--
-- WHAT CHANGES HERE
-- -----------------
-- The existing tables are kept and extended rather than replaced, so codes an
-- operator already created keep working. Delivery moves to the gift box with
-- "Coupon" as the sender, which is what makes a set reward openable and gives
-- the player the same arrival they get from the Forge and the VIP Lounge.

ALTER TABLE coupons ADD COLUMN IF NOT EXISTS enabled boolean NOT NULL DEFAULT true;
-- 0 means no global limit. Every code is always once per account regardless.
ALTER TABLE coupons ADD COLUMN IF NOT EXISTS max_redemptions integer NOT NULL DEFAULT 0;
ALTER TABLE coupons ADD COLUMN IF NOT EXISTS redeemed_count integer NOT NULL DEFAULT 0;
ALTER TABLE coupons ADD COLUMN IF NOT EXISTS expires_on date;
ALTER TABLE coupons ADD COLUMN IF NOT EXISTS note varchar(80) NOT NULL DEFAULT '';

DO $m063_1$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'coupons_max_redemptions_check') THEN
        ALTER TABLE coupons ADD CONSTRAINT coupons_max_redemptions_check CHECK (max_redemptions >= 0);
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'coupons_redeemed_count_check') THEN
        ALTER TABLE coupons ADD CONSTRAINT coupons_redeemed_count_check CHECK (redeemed_count >= 0);
    END IF;
    -- The client cannot produce anything outside this set, so a code that
    -- contains anything else could never be typed in and is refused at the
    -- source rather than sitting in the table looking usable.
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'coupons_code_charset_check') THEN
        ALTER TABLE coupons ADD CONSTRAINT coupons_code_charset_check
            CHECK (code ~ '^[0-9A-Za-z]{1,16}$');
    END IF;
END $m063_1$;

-- The four input boxes hold four characters each and nothing else fits, so a
-- code longer than sixteen characters can never be redeemed.
UPDATE coupons SET enabled = false WHERE length(code) > 16 OR code !~ '^[0-9A-Za-z]+$';

-- Codes are compared case-insensitively: the client accepts both cases and a
-- player who types theirs in lower case is typing the same coupon.
CREATE UNIQUE INDEX IF NOT EXISTS coupons_code_lower_idx ON coupons (lower(code));

-- Bring the counter in line with the claims already recorded, so a code that
-- was redeemed before this migration does not read as untouched.
UPDATE coupons c
SET redeemed_count = (SELECT count(*) FROM coupon_claims cc WHERE cc.code = c.code)
WHERE redeemed_count = 0;

COMMENT ON TABLE coupons IS
    'Coupon codes redeemed through 0x138A. The client accepts 0-9 A-Z a-z only '
    '(sub_70620C40) and its four input boxes hold four characters each, so a '
    'full-length code is exactly 16 alphanumeric characters. Rewards are '
    'delivered to the gift box by the coupon_system account.';

-- A gift cannot be sent by a user to themselves, so the coupon system needs its
-- own sender exactly as the Item Forge, Lucky Box and VIP Lounge do. The
-- callsign is what the player sees as the sender.
-- Moved 2026-09-12 to 010_core_account_schema.sql, where all six system
-- accounts are created together in the order that fixes their ids.

-- --------------------------------------------------------------------------
-- from 064_event_system.sql -- event_system account moved to 010

-- The in-game event / quest system (ETKINLIK).
--
-- THE WIRE
-- --------
-- `WEventSystemDialog` (wolfeventdialog.txt) is built as the window named
-- "InGameEvneyStstem" and stored at channel+0x5F984. The channel dispatcher
-- routes four opcodes to its packet slot (sub_7071BC50); IDA labels the entry
-- `jumptable 705F0075 cases 4965,4967,4971,4973`.
--
-- 0x1364 (bodyless) -> 0x1365, forwarded to the WEventListBox parser
-- sub_70754030. Disassembled from the shipped CShell.dll at 0x707540C0:
--
--     cursor += 2                      two pad bytes after the ACK status
--     u8  headerA
--     u8  headerB
--     u8  entryCount
--     entryCount x:
--         u16       event id           record +0
--         u32       extra value        record +4
--         u8        kind               record +8
--         u8        state              record +9    -> EventStateText
--         u8 + n*2  UTF-16LE name      record +10   -> EventNameText   (<=120 units)
--         u8 + n    ASCII  start       record +250  -> EventPeriodText (<=14 chars)
--         u8 + n    ASCII  end         record +265  -> EventPeriodText
--         u32       charge             record +280  -> EventChargeText
--         u8        extra flag         record +284
--
-- Every entry is copied into a 288-byte record (`rep movsd` of 0x48 dwords) and
-- pushed into the list. The row layout wolfeventlistbutton.txt names what the
-- player sees: EventStateText, EventNameText, EventPeriodText, EventChargeText
-- and EventControlButton.
--
-- 0x136B carries the progress pair the dialog prints through its NowEventCount
-- and TotalEventCount Number controls:
--     cursor += 2, u8 now, u8 total, u16, u32, u8
--
-- 0x1367 is bodyless (refresh/close).
--
-- WHICH NUMBER IS WHICH
-- ---------------------
-- The two sort buttons name them. sub_70754B40 re-sorts the list on a button
-- press and picks its key from the record:
--
--     StateButton  (Identity 10018) -> byte  at node+25  = record +9
--     ChargeButton (Identity 10003) -> dword at node+296 = record +280
--
-- The record body starts at node+16, so those are the SECOND u8 and the SECOND
-- u32 on the wire. That is what pins state and charge; the remaining three
-- numbers (the leading u16 id, the first u32 and the first u8) are carried
-- verbatim so the client sorts and keys rows the way it expects.

CREATE TABLE IF NOT EXISTS events (
    -- Travels as the entry's leading UInt16.
    id integer PRIMARY KEY CHECK (id BETWEEN 1 AND 65535),
    enabled boolean NOT NULL DEFAULT true,
    -- EventNameText. The client copies at most 120 UTF-16 units and NUL
    -- terminates one past the copy, so 119 is the safe ceiling.
    name varchar(119) NOT NULL,
    -- EventPeriodText is built from these two. The client memcpy's each into a
    -- 15-byte stack buffer and NUL terminates at the copied length, so 14
    -- characters is the hard limit.
    starts_label varchar(14) NOT NULL DEFAULT '',
    ends_label varchar(14) NOT NULL DEFAULT '',
    -- The window the event actually counts progress in.
    starts_on date NOT NULL DEFAULT CURRENT_DATE,
    ends_on date NOT NULL DEFAULT CURRENT_DATE,
    -- The remaining wire fields, in packet order.
    state smallint NOT NULL DEFAULT 0 CHECK (state BETWEEN 0 AND 255),
    charge_value bigint NOT NULL DEFAULT 0 CHECK (charge_value BETWEEN 0 AND 4294967295),
    kind smallint NOT NULL DEFAULT 0 CHECK (kind BETWEEN 0 AND 255),
    extra_value bigint NOT NULL DEFAULT 0 CHECK (extra_value BETWEEN 0 AND 4294967295),
    extra_flag smallint NOT NULL DEFAULT 0 CHECK (extra_flag BETWEEN 0 AND 255),
    position smallint NOT NULL DEFAULT 0,
    created_at timestamptz NOT NULL DEFAULT now(),
    CHECK (ends_on >= starts_on)
);

CREATE INDEX IF NOT EXISTS events_position_idx ON events (position, id);

-- ---------------------------------------------------------------------------
-- Quests. One event holds several; a player completes each one once and the
-- reward is posted to the gift box.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS event_quests (
    id serial PRIMARY KEY,
    event_id integer NOT NULL REFERENCES events(id) ON DELETE CASCADE,
    enabled boolean NOT NULL DEFAULT true,
    -- What the player has to do. Every metric is counted from data the server
    -- already records, so no new client reporting is needed:
    --   kills        kill_log rows credited to the player
    --   headshots    users.headshot_kills
    --   wolf_kills   users.wolf_kills
    --   wins         match wins
    --   matches      matches played
    --   spend_cash   cash spent through user_currency_spend
    goal_metric varchar(16) NOT NULL CHECK (goal_metric IN
        ('kills', 'headshots', 'wolf_kills', 'wins', 'matches', 'spend_cash')),
    goal_target bigint NOT NULL CHECK (goal_target > 0),
    description varchar(120) NOT NULL DEFAULT '',
    reward_item_id integer NOT NULL CHECK (reward_item_id BETWEEN 1 AND 65535),
    reward_days integer NOT NULL DEFAULT 0 CHECK (reward_days BETWEEN 0 AND 65535),
    reward_quantity integer NOT NULL DEFAULT 1 CHECK (reward_quantity BETWEEN 1 AND 65535),
    position smallint NOT NULL DEFAULT 0
);

CREATE INDEX IF NOT EXISTS event_quests_event_idx ON event_quests (event_id, position, id);

-- One row per player per quest, written when the reward is handed out. Its
-- primary key is what stops a quest from paying twice.
CREATE TABLE IF NOT EXISTS event_quest_claims (
    quest_id integer NOT NULL REFERENCES event_quests(id) ON DELETE CASCADE,
    user_id integer NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    claimed_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (quest_id, user_id)
);

CREATE INDEX IF NOT EXISTS event_quest_claims_user_idx ON event_quest_claims (user_id, claimed_at DESC);

-- The baseline a player's progress is measured from. Without it a quest added
-- today would be instantly complete for every veteran account: the counters it
-- reads are lifetime totals.
CREATE TABLE IF NOT EXISTS event_quest_baselines (
    quest_id integer NOT NULL REFERENCES event_quests(id) ON DELETE CASCADE,
    user_id integer NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    baseline bigint NOT NULL DEFAULT 0,
    recorded_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (quest_id, user_id)
);

COMMENT ON TABLE events IS
    'ETKINLIK entries sent as the 0x1365 list. Field sizes come from the client: '
    'the name is copied into a 120-unit UTF-16 buffer and each period label into '
    'a 15-byte ASCII buffer, both NUL terminated at the copied length.';

COMMENT ON TABLE event_quest_baselines IS
    'Progress is measured against lifetime counters, so each quest records where '
    'the player stood when it first became visible to them.';

-- A gift cannot be sent by a user to themselves, so the event system needs its
-- own sender, exactly as the Forge, Lucky Box, VIP Lounge and Coupon do. The
-- callsign is what the player sees as the sender of a quest reward.
-- Moved 2026-09-12 to 010_core_account_schema.sql, where all six system
-- accounts are created together in the order that fixes their ids.
