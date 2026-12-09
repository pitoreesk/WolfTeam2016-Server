-- Player progression: the grade ladder, the slot entitlements and the starter grants.
--
-- This is the one place in the schema where statement order IS the meaning.
-- The grade chain runs 043 -> 050 -> 051 -> 073 -> 077 -> 084 and each step
-- assumes the previous one has already moved the rows it matches:
--
--   043  seeds rank_id from LEAST(GREATEST(level / 2, 3), 26)
--   050  pulls the old staff grade 28 back onto the ordinary ladder
--   051  reverses 043's direction to 62 - level for exactly those rows
--   073  settles level down the cumulative GP ladder, promote-only
--   077  re-settles rank_id = 62 - level for grades 1..61
--   084  promotes 62..66 from the GP brackets above Orgeneral
--
-- 094_one_off_grade_and_cash_grant.sql is the last writer and stays in 088,
-- where it belongs with the economy reset: it pins level 52 precisely so
-- that 077 steps over those rows.
--
-- 037 and 042 are here because they are entitlements, not schema: 037
-- rotates persisted weapon slots onto the wire semantics and 042 computes
-- a capacity from what the account already owns.
--
-- Merged from: 037_weapon_slot_semantics.sql, 042_character_slot_capacity.sql, 043_user_rank.sql, 050_starter_balances.sql, 051_grade_serial_direction.sql, 069_starter_inventory_10050_range.sql, 070_starter_power_and_weapon_slots.sql, 073_settle_stranded_grades.sql, 077_grade_emblem_follows_serial.sql, 084_grade_ladder_past_orgeneral.sql

-- --------------------------------------------------------------------------
-- from 037_weapon_slot_semantics.sql

-- Realign persisted equipment slots with the wire semantics proven from
-- CShell (sub_707060F0): per equipment set, wire offset 1 is the primary
-- weapon (client set+12, default item 3001), offset 11 the pistol
-- (set+20, default 1001), and the record tail the knife (set+24, default
-- 2001). Rows written by the previous mapping stored those three roles
-- rotated by one position, which placed rifles such as 3001 into the
-- pistol slot.
--
-- The correction is a three-cycle per set over the weapon positions:
-- primary(+0) <- old knife position(+4), pistol(+2) <- old primary(+0),
-- knife(+4) <- old secondary(+2). Slot layout per set: +0 primary, +1
-- second main, +2 pistol, +3 grenade 2, +4 knife, +5 grenade 1. Because
-- the compose migrate job replays every file on startup, the change is
-- guarded by a marker row.

CREATE TABLE IF NOT EXISTS applied_fixes (name text PRIMARY KEY);

DO $m037_1$
BEGIN
    IF EXISTS (SELECT 1 FROM applied_fixes WHERE name = '037_weapon_slot_semantics') THEN
        RETURN;
    END IF;

    WITH sets AS (
        SELECT 0 AS base UNION SELECT 6 UNION SELECT 12 UNION SELECT 18
    ), rotated AS (
        SELECT e.user_id, s.base AS slot, e.item_id
          FROM equipment e JOIN sets s ON e.slot = s.base + 4
        UNION ALL
        SELECT e.user_id, s.base + 2 AS slot, e.item_id
          FROM equipment e JOIN sets s ON e.slot = s.base + 0
        UNION ALL
        SELECT e.user_id, s.base + 4 AS slot, e.item_id
          FROM equipment e JOIN sets s ON e.slot = s.base + 2
    )
    INSERT INTO equipment (user_id, slot, item_id)
    SELECT user_id, slot, item_id FROM rotated
    ON CONFLICT (user_id, slot) DO UPDATE SET item_id = excluded.item_id;

    -- Clear leftover weapons whose class no longer fits the slot. Stored
    -- values are unique IDs on the 2000000000 base; class ranges are
    -- pistols 1001-1999, knives 2001-2999, primaries 3001 and above.
    UPDATE equipment SET item_id = 0
      WHERE slot % 6 = 2 AND slot < 24
        AND item_id <> 0
        AND item_id NOT BETWEEN 2000001001 AND 2000001999;
    UPDATE equipment SET item_id = 0
      WHERE slot % 6 = 4 AND slot < 24
        AND item_id <> 0
        AND item_id NOT BETWEEN 2000002001 AND 2000002999;
    UPDATE equipment SET item_id = 0
      WHERE slot % 6 = 0 AND slot < 24
        AND item_id <> 0
        AND item_id < 2000003001;

    INSERT INTO applied_fixes (name) VALUES ('037_weapon_slot_semantics');
END $m037_1$;

-- --------------------------------------------------------------------------
-- from 042_character_slot_capacity.sql

-- CShell stores character-slot capacity as mutable account state. A
-- successful voucher grant increments the current value by +1/+5/+10 and
-- clamps it at 30 (sub_70639A10); installed characters do not increment it.
-- Persist that state independently so installing a character cannot ratchet
-- capacity and a relog cannot discard a purchased slot.

ALTER TABLE users
    ADD COLUMN IF NOT EXISTS character_slot_capacity smallint;

WITH account_slots AS (
    SELECT user_id, COALESCE(MAX(slot), 0)::integer AS installed_floor
    FROM char_slots
    GROUP BY user_id
), voucher_bonus AS (
    SELECT
        user_id,
        COALESCE(SUM(
            CASE item_id
                WHEN 10071 THEN quantity
                WHEN 10072 THEN quantity * 5
                WHEN 10073 THEN quantity * 10
                ELSE 0
            END
        ), 0)::integer AS bonus
    FROM inventory
    WHERE item_id BETWEEN 10071 AND 10073
    GROUP BY user_id
)
UPDATE users
SET character_slot_capacity = LEAST(
    30,
    GREATEST(
        2,
        COALESCE(users.character_slot_capacity, 2),
        COALESCE(account_slots.installed_floor, 0),
        2 + COALESCE(voucher_bonus.bonus, 0),
        CASE
            -- The seeded admin starts with four installed characters. Its
            -- captured voucher purchases extend that effective floor.
            WHEN users.id = 3 AND users.username = 'admin'
                THEN 4 + COALESCE(voucher_bonus.bonus, 0)
            ELSE 2
        END
    )
)
FROM account_slots
FULL JOIN voucher_bonus USING (user_id)
WHERE users.id = COALESCE(account_slots.user_id, voucher_bonus.user_id);

UPDATE users
SET character_slot_capacity = CASE
    WHEN id = 3 AND username = 'admin' THEN 4
    ELSE 2
END
WHERE character_slot_capacity IS NULL;

ALTER TABLE users
    ALTER COLUMN character_slot_capacity SET DEFAULT 2,
    ALTER COLUMN character_slot_capacity SET NOT NULL;

ALTER TABLE users
    DROP CONSTRAINT IF EXISTS users_character_slot_capacity_check;
ALTER TABLE users
    ADD CONSTRAINT users_character_slot_capacity_check
    CHECK (character_slot_capacity BETWEEN 2 AND 30);

-- The client-side selector and capacity byte support all thirty slots. The
-- original ten-slot database constraint was an emulator-only truncation.
ALTER TABLE char_slots
    DROP CONSTRAINT IF EXISTS char_slots_slot_check;
ALTER TABLE char_slots
    ADD CONSTRAINT char_slots_slot_check CHECK (slot BETWEEN 1 AND 30);

-- --------------------------------------------------------------------------
-- from 043_user_rank.sql -- backfill only; the column is in 010

-- The level-derived backfill. The column itself is declared in
-- 010_core_account_schema.sql; this is the half that has to run here,
-- because 051 immediately reverses its direction for exactly the rows it
-- touches and 077 settles whatever is left.
UPDATE users
SET rank_id = LEAST(GREATEST(level / 2, 3), 26)
WHERE authority = 0 AND rank_id = 0;

-- --------------------------------------------------------------------------
-- from 050_starter_balances.sql -- the four dead DEFAULTs removed, see below

-- 050_starter_balances.sql
--
-- Replaces 050_playable_og_and_starter_balances.sql. The starter defaults are
-- kept; the playable-OG grant it used to carry is removed and actively held
-- down, because authority 10/12/13 makes the account unplayable.
--
-- What the OG grant did:
--
-- With authority 12 the local player spawned with zero human hit points.
-- CShell's WHUDPlayer draws HealthPoint, PlusSprite and CryHealthPoint as three
-- separate elements (sub_708144B0 registers them, sub_708142F0 writes the human
-- one). The HUD read "0 + 198": the wolf pool built from the eight equipped
-- character parts resolved, the human base did not. sub_704FB970 clamps
-- SetHealth to MaxHealth, so a zero base pins the number at zero whatever the
-- match host publishes afterwards.
--
-- Isolated with three controlled logins on one unchanged build, same room
-- (mode 0x2, map 88, solo, slot 0, team 1, red character 30009 + 8 parts):
--
--   authority 12, rank_id 28 ->   0 YP
--   authority  0, rank_id 14 -> 300 YP
--   authority  0, rank_id 28 -> 300 YP
--
-- So the authority byte is the cause and the grade byte is not. Supporting
-- evidence: the only captures holding live in-match packets (0x1638 plant,
-- 0x1474 pickup, 0x1634 death) are live_20260826_000657, _010521 and _095547,
-- all with authority 0; every capture recorded after the OG grant was written
-- carries authority 12 and holds no in-match packet at all. Rolling the Go
-- server back to the pre-grant build did not restore hit points, and replaying
-- the 01:05 request script against the current build reproduced every room and
-- match reply byte for byte, which rules out the protocol and the server.
--
-- The client-side function that consumes the byte on the spawn path was not
-- located, so this is a reproducible rule rather than an understood mechanism.
-- Treat the value as unusable until that is closed.
--
-- The clear that used to run here on every start was removed by migration 106,
-- which is where the rest of this story is written. The short version: the
-- roster is what carried the byte into the match, the server now writes a hard
-- zero there, and the account column is free again.

-- Removed 2026-09-12. These four DEFAULTs were dead where they stood:
-- level was already 61 from postgres.sql:11 and again from 011, and the
-- three currency DEFAULTs of 100.000.000 were overwritten later the same
-- boot by 088_economy_reset_and_grants.sql, which sets 100.000 / 100.000 /
-- 10.000. Nothing chose between them but the sort order of two filenames.
-- The starter balance now has exactly one writer, and it is 088.
--
--   ALTER TABLE users
--       ALTER COLUMN level SET DEFAULT 61,
--       ALTER COLUMN gold SET DEFAULT 100000000,
--       ALTER COLUMN wc SET DEFAULT 100000000,
--       ALTER COLUMN cash SET DEFAULT 100000000;


-- Grade 28 "Gorevli Bascavus" was the OG presentation that came with the
-- grant. Return those rows to the ordinary ladder migration 051 established
-- (grade = 62 - class serial). Idempotent: 62 - level never yields 28 for a
-- row this predicate matches, because that would need level 34, and a level-34
-- row carrying a stored 28 is an explicit operator grant that keeps it.
UPDATE users
SET rank_id = 62 - level
WHERE rank_id = 28
  AND level BETWEEN 1 AND 62
  AND level <> 34;

-- --------------------------------------------------------------------------
-- from 051_grade_serial_direction.sql -- reverses 043's direction

-- 051_grade_serial_direction.sql
--
-- Migration 043 backfilled users.rank_id with the shipped level-derived policy
-- min(max(level/2, 3), 26). That derivation ran the wrong way round: class
-- serials are reversed (62 reserved, 61 a new account, 1 the highest), so
-- level/2 handed the LOWEST serial the HIGHEST grade. A new account rendered
-- as grade 26 "Bascavus" and its emblem fell as the account advanced, while
-- only 24 of AuthGradeMark.txt's 67 grades were reachable.
--
-- AuthGradeMark's normal ladder is grades 0..61 (emblems 01.dtx..21.dtx) and
-- maps one-to-one onto the 62 serials: level 62 -> grade 0 "Acemi Er",
-- level 61 -> grade 1 "Ast Er", level 1 -> grade 61 "Orgeneral". Grades 62..66
-- carry the separate *_top_R emblems and stay grant-only.
--
-- resolveGradeID derives the same value at runtime, but a stored rank_id wins
-- over the derivation, so rows 043 already stamped must be rewritten here or
-- they keep rendering the old grade forever.
--
-- The predicate rewrites only rows still carrying 043's exact derivation, so
-- deliberately granted ranks - including the staff grade 28 that migration 050
-- pins on admin - are left alone. 62 - level never equals
-- LEAST(GREATEST(level/2, 3), 26) for any level, so this has no fixed point and
-- re-running it is a no-op.
UPDATE users
SET rank_id = 62 - level
WHERE level BETWEEN 1 AND 62
  AND rank_id = LEAST(GREATEST(level / 2, 3), 26);

COMMENT ON COLUMN users.rank_id IS
    'AuthGradeMark.txt grade byte. 0 lets resolveGradeID derive 62 - level '
    '(normal ladder 0..61); a non-zero value is an explicit grant and wins, '
    'which is how staff hold 28 and how grades 62..66 are awarded.';

-- --------------------------------------------------------------------------
-- from 069_starter_inventory_10050_range.sql

-- Starter inventory: the 10050-10059 and 10061-10064 items.
--
-- These are handed to every account the registration path creates. This
-- migration brings the accounts that already exist up to the same set, so a
-- player who registered before the change is not left short of what a player
-- registering after it receives.
--
-- Type 0 is not a guess: every row already present in the inventory table for
-- these item IDs carries type 0, and the whole 10000-19999 range does. Expiry
-- 'permanent' and upgrade 0 match the rest of the starter grant in
-- internal/store/postgres_accounts.go.
--
-- The insert is guarded by NOT EXISTS rather than ON CONFLICT because the
-- inventory table has no unique key on (user_id, item_id) - it cannot, since a
-- player may legitimately hold several copies of one item with different
-- expiry or upgrade values. Without the guard, re-running this migration would
-- hand out a second copy of everything, and the migrate service re-runs every
-- migration on every deploy.

INSERT INTO inventory (user_id, item_id, type, upgrade, expiry)
SELECT users.id, granted.item_id, 0, 0, 'permanent'
FROM users
CROSS JOIN (
    VALUES
        (10050), (10051), (10052), (10053), (10054),
        (10055), (10056), (10057), (10058), (10059),
        (10061), (10062), (10063), (10064)
) AS granted(item_id)
WHERE NOT EXISTS (
    SELECT 1
    FROM inventory
    WHERE inventory.user_id = users.id
      AND inventory.item_id = granted.item_id
);

-- --------------------------------------------------------------------------
-- from 070_starter_power_and_weapon_slots.sql

-- Starter power and weapon slots.
--
-- Migration 069 handed every account the 10050-10059 and 10061-10064 inventory
-- rows, which was necessary but not sufficient: a power or weapon slot is an
-- entitlement, not an item. PurchaseItem
-- (internal/store/postgres_inventory.go) maps those IDs
--
--     10050-10059 -> power_slots.slot          = item_id - 10049   (1..10)
--     10061-10064 -> weapon_slot_extensions.set_index = item_id - 10061 (0..3)
--
-- and writes the unlock into those tables without creating an inventory row at
-- all. The client reads its unlocked slots from them, so the inventory rows on
-- their own left every slot locked - which is what "guc slotlari yok" was.
--
-- A fully provisioned account carries both halves, so this adds the missing one
-- to every existing account and leaves the inventory rows alone.
--
-- ON CONFLICT is safe here, unlike in 069: both tables have a real primary key
-- on (user_id, slot) / (user_id, set_index). The migrate service re-runs every
-- migration on every deploy, so this must stay idempotent.

INSERT INTO power_slots (user_id, slot)
SELECT users.id, slot
FROM users
CROSS JOIN generate_series(1, 10) AS slot
ON CONFLICT (user_id, slot) DO NOTHING;

INSERT INTO weapon_slot_extensions (user_id, set_index)
SELECT users.id, set_index
FROM users
CROSS JOIN generate_series(0, 3) AS set_index
ON CONFLICT (user_id, set_index) DO NOTHING;

-- --------------------------------------------------------------------------
-- from 073_settle_stranded_grades.sql

-- Settle every grade against its account's career points total.
--
-- levelThresholds is a cumulative ladder: entry N is the lifetime total that
-- grade requires, not its price. Read as prices the ladder would cost
-- 207,839,500 points to finish; read as totals it costs 24,922,500 and the
-- per-grade steps form a clean 500, 1000, 1500, 2000 ... series. The accounts
-- already stored agree - one holding 999,999 points sits at grade 28, exactly
-- the bracket 865,000 <= 999,999 < 1,010,000 places it in.
--
-- So points are never spent, and the grade is simply the bracket the total
-- falls into. An earlier revision of this file subtracted each grade's entry
-- from the total as though it were a price, which took away points the account
-- had been awarded and left profiles reading less than before.
--
-- Grade 62 is reserved and is left alone. The settle only ever promotes: it
-- takes the better of the stored grade and the bracket, so a grade granted by
-- other means is never taken away.

BEGIN;

-- Put back what the subtracting revision removed.
--
-- One account was reached by it. Its history is known exactly: it was awarded
-- two 900,000 point coupons and nothing else - no match has been played on it,
-- so no other source contributed. The subtraction left 264,000 of the 1,800,000
-- it should hold. The guard pins the exact state that revision produced, so
-- this is inert on a database it never touched and inert on a second run.
UPDATE users
SET gp = 1800000
WHERE username = 'testuser' AND level = 36 AND gp = 264000;

WITH grade_total(required) AS (
  VALUES
    (2000), (2500), (3500), (5000),
    (7000), (9500), (12500), (16000),
    (20000), (24500), (29500), (35000),
    (41000), (47500), (54500), (62000),
    (70000), (79000), (89000), (101000),
    (116000), (135000), (159000), (189000),
    (226000), (271000), (325000), (389000),
    (464000), (551000), (641000), (745000),
    (865000), (1010000), (1180000), (1375000),
    (1595000), (1845000), (2125000), (2435000),
    (2775000), (3150000), (3560000), (4005000),
    (4485000), (5010000), (5580000), (6195000),
    (6855000), (7570000), (8340000), (9165000),
    (10045000), (10990000), (12000000), (13075000),
    (14767500), (17306250), (20691250), (24922500)
)
UPDATE users u
SET level = LEAST(
        u.level,
        GREATEST(1, 61 - (SELECT count(*) FROM grade_total g WHERE g.required <= u.gp))
    )
WHERE u.level < 62
  AND u.level > LEAST(
        u.level,
        GREATEST(1, 61 - (SELECT count(*) FROM grade_total g WHERE g.required <= u.gp))
    );

COMMIT;

-- --------------------------------------------------------------------------
-- from 077_grade_emblem_follows_serial.sql -- standing repair, re-runs by design

-- Keep the rendered grade with the serial the account has actually reached.
--
-- rank_id is what CShell renders: resolveGradeID returns a stored rank in
-- preference to deriving one, and the derivation only runs when rank_id is 0.
-- Migration 043 stamped every ordinary account with a derived value and 051
-- corrected the direction of that value, but both wrote it once. Nothing has
-- ever written it since, so from the moment an account is stamped its emblem is
-- pinned to the serial it held at the time while its serial goes on climbing.
--
-- An account registered at serial 61 carries grade 1. It can reach serial 21 -
-- grade 41 - on 2,700,000 points and still render the badge it signed up with,
-- which is what "the points go up and nothing happens" looks like from inside
-- the game.
--
-- Serial 62 is reserved and maps to grade 0. Grades 62..66 carry the separate
-- *_top_R emblems, are awarded by hand and are never earned, so a stored rank
-- at or above 62 is left exactly as it is.
--
-- This runs after 043 and 051 and re-runs on every start, which is what keeps
-- it effective: those two re-stamp on each boot, and this settles what they
-- leave behind. Rows already agreeing with their serial are not touched, so a
-- second run reports zero.

BEGIN;

UPDATE users
SET rank_id = 62 - level
WHERE level BETWEEN 1 AND 62
  AND rank_id BETWEEN 1 AND 61
  AND rank_id <> 62 - level;

COMMENT ON COLUMN users.rank_id IS
    'AuthGradeMark.txt grade byte. The normal ladder 0..61 tracks the serial '
    '(62 - level) and is kept there by progression and by migration 077; a '
    'value of 62 or above is a hand-awarded *_top_R emblem and is never '
    'derived, overwritten, or earned.';

COMMIT;

-- --------------------------------------------------------------------------
-- from 084_grade_ladder_past_orgeneral.sql -- promote-only, above what 077 settles

-- Carry the grade ladder past Orgeneral into the five *_top_R grades.
--
-- AuthGradeMark.txt defines 67 grades, 0..66, and CShell resolves every one of
-- them: sub_70647920 is a std::map find keyed by GradeNumber checked against
-- end(), so a grade the file carries renders and one it does not carry leaves
-- the badge hidden rather than failing. All 26 normal emblems and all five
-- 22_top_R.dtx .. 26_top_R.dtx ship in wolf.xfs, and an unrestricted room
-- admits classes 0..0x42 - which is 66. Nothing on the client side ever capped
-- the ladder at Orgeneral.
--
-- The server did. Its table stopped at 24,922,500 points, grade 61, and the
-- five above it were treated as hand grants that no amount of points could
-- earn. An account holding 38,306,545 points therefore sat on the badge it had
-- reached at 24,922,500 with a bar reading zero, and every point earned after
-- that bought nothing. That is "the rank has a limit, and GP stops meaning
-- anything".
--
-- The missing entries are the ladder's own tail continued. Its last four steps
-- are 2, 3, 4 and 5 times 846,250; taking 6, 7, 8, 9 and 10 puts the grade
-- above Orgeneral at exactly 30,000,000, a round number falling out of the
-- continuation rather than being chosen - the sign that the table was cut short
-- at Orgeneral rather than that it ended there.
--
--   62  Bas Komutan  30,000,000
--   63  Tumenbasi    35,923,750
--   64  Kahraman     42,693,750
--   65  Pasa         50,310,000
--   66  Maresal      58,772,500
--
-- Progression settles these from now on. This settles the accounts that were
-- already past the old end of the ladder when it was extended.
--
-- The serial is not touched. It has 62 rungs and bottoms out at 1 for
-- Orgeneral, so the five grades above it all share that serial and are told
-- apart by rank_id, which is the field CShell is actually sent. Migration 077
-- keeps rank_id in step with the serial only while rank_id is between 1 and 61,
-- so it steps over every row this promotes and the two do not fight.
--
-- Promote-only, so it is inert on a second run and can never take a grade away.

BEGIN;

WITH top_grade(grade, required) AS (
  VALUES
    (62, 30000000),
    (63, 35923750),
    (64, 42693750),
    (65, 50310000),
    (66, 58772500)
)
UPDATE users u
SET rank_id = (SELECT max(t.grade) FROM top_grade t WHERE t.required <= u.gp)
WHERE u.rank_id < COALESCE((SELECT max(t.grade) FROM top_grade t WHERE t.required <= u.gp), 0);

COMMENT ON COLUMN users.rank_id IS
    'AuthGradeMark.txt grade byte, 0..66, and the authoritative grade: CShell '
    'renders this and never the progression serial. Grades 0..61 track the '
    'serial (62 - level); 62..66 are the *_top_R emblems and are earned from '
    'the points bracket, since the serial has no rung above Orgeneral. The '
    'settle only ever promotes, so a hand-granted grade is never taken away.';

COMMIT;
