-- The two one-off economic events, in the order they have to happen.
--
-- 088 has to run before 094. It deletes the seeded 'admin' game account
-- that postgres.sql:394 creates, and 094 pays every non-system account --
-- so reversing them would hand 40.000 Nakit to a row that is about to be
-- deleted, and leave the ladder holding an account whose password is
-- public.
--
-- Both bodies are sealed by a marker and neither can fire twice:
-- 088_clean_start and 094_grade_10_and_40k_cash.
--
-- 088's closing DELETE is deliberately outside its marker guard. It is
-- idempotent by nature and it is the only thing that removes the shipped
-- admin login from a database that has moved past needing it.
--
-- 094 pins level 52 so that 077 in 050_player_progression.sql steps over
-- those rows rather than re-settling their grade.
--
-- Merged from: 088_clean_start_balances.sql, 094_one_off_grade_and_cash_grant.sql

-- --------------------------------------------------------------------------
-- from 088_clean_start_balances.sql

-- A clean economic start.
--
-- Every account, old and new, begins with 10.000 Nakit, 100.000 KP and 100.000
-- Altın, and without the power items that used to be handed out for free.
--
-- The old defaults were 100.000.000 of each currency and a full set of tattoos,
-- claws, packs and wolf abilities. That was fine for a test server where the
-- point was to exercise the shop; it makes the shop pointless on a live one,
-- because nothing is ever worth buying.
--
-- Power *slots* are not touched. A slot is an entitlement -- the client reads
-- its unlocked slots from power_slots and weapon_slot_extensions, not from the
-- inventory -- and taking those away would leave players unable to equip
-- anything they later buy. What goes is the items that fill them.

-- ---------------------------------------------------------------------------
-- Defaults for accounts created from here on. internal/store's Register writes
-- these values explicitly, so these DEFAULTs only matter to a hand-written
-- INSERT; they are kept in step with the Go constants all the same.
ALTER TABLE users
    ALTER COLUMN gold SET DEFAULT 100000,
    ALTER COLUMN wc SET DEFAULT 100000,
    ALTER COLUMN cash SET DEFAULT 10000;

COMMENT ON COLUMN users.wc IS
    'WolfCoin. The panel and the client both call this KP; the column keeps its '
    'protocol name.';

-- ---------------------------------------------------------------------------
-- The one-time reset. Guarded by a marker rather than by the WHERE clause,
-- because every migration replays on every deploy and a plain UPDATE would
-- confiscate whatever players had earned since -- every single restart.
CREATE TABLE IF NOT EXISTS applied_fixes (name text PRIMARY KEY);

DO $m088_1$
BEGIN
    IF EXISTS (SELECT 1 FROM applied_fixes WHERE name = '088_clean_start') THEN
        RETURN;
    END IF;

    -- System accounts (password_hash = '!') are senders and owners for gifts
    -- and the forge; they are not players and their balances mean nothing.
    UPDATE users
       SET gold = 100000, wc = 100000, cash = 10000
     WHERE password_hash <> '!';

    -- The free power items. Everything here is equipment that belongs in a
    -- power slot, plus the draw box that came with them:
    --   12078 Ejder Dövmesi Bordo (Sırt)      20004 Ejder Dövmesi Lacivert (Sol)
    --   21002 Ejder Dövmesi (Sağ)             14133 Anka Kuşu Dövmesi Altın Seti
    --   16011 Ölümcül Pençe                   18004 Kurt Bakışı x 2
    --   19601 Özel Kurt Yeteneği              13006 20C Uzman Çantası
    --   19001 İlkyardım Seti (Altın)          19501 Enerji Paketi (Altın)
    --   17008 Ek Malzeme Çekiliş Kutusu
    --
    -- Only the free grants go. A player who has since bought one of these paid
    -- for it, and paid_currency records that, so those rows stay.
    DELETE FROM equipment
     WHERE item_id IN (12078, 13006, 16011, 18004, 19001, 19501, 19601, 20004, 21002, 14133, 17008)
       AND user_id IN (
           SELECT user_id FROM inventory
            WHERE item_id IN (12078, 13006, 16011, 18004, 19001, 19501, 19601, 20004, 21002, 14133, 17008)
              AND coalesce(paid_price, 0) = 0);

    DELETE FROM inventory
     WHERE item_id IN (12078, 13006, 16011, 18004, 19001, 19501, 19601, 20004, 21002, 14133, 17008)
       AND coalesce(paid_price, 0) = 0;

    INSERT INTO applied_fixes (name) VALUES ('088_clean_start');
END $m088_1$;

-- ---------------------------------------------------------------------------
-- The seeded admin player.
--
-- postgres.sql creates a game account called admin with the password admin and
-- 999.999 of every currency. It was the panel's way in until migration 087 gave
-- the panel its own accounts; now it is only a playable account with a password
-- everybody knows, sitting at the top of the ladder.
--
-- It is safe to delete outright. The panel's gift sender is a different row --
-- `admin_system`, created by migration 083 with password_hash '!' -- so nothing
-- administrative depends on this one, and every table that references a user
-- cascades.
--
-- The seed in postgres.sql stays: it only runs on an empty database, where it
-- is a way in before anything else exists. This removes it from a database that
-- has moved past that.
DELETE FROM users WHERE username = 'admin' AND password_hash <> '!';

COMMENT ON TABLE users IS
    'Game accounts. password_hash = ''!'' marks a system account: it matches no '
    'bcrypt output, so the row can own gifts and forge rewards while being '
    'impossible to log into, and every ranking filters it out.';

-- --------------------------------------------------------------------------
-- from 094_one_off_grade_and_cash_grant.sql -- must follow 088's admin delete

-- A one-off gift to the players who came across from the old server.
--
-- Everyone holding an account at this moment is put on grade 10 (Onbasi) and
-- given 40,000 cash on top of the 10,000 they start with, for 50,000. It is a
-- welcome for the people who lost their inventories in the migration, not a new
-- rule: anyone registering after this runs still starts at the bottom with
-- 10,000, because a migration only ever sees the rows that exist when it runs.
--
-- Two things make this harder than an UPDATE, and both have bitten before.
--
-- The compose migrate job replays every file on startup, so an unguarded
-- "cash + 40000" would hand out another 40,000 on every single deploy. The
-- marker row in applied_fixes is what makes this run exactly once.
--
-- And the grade cannot be written on its own. rank_id is the serial's mirror:
-- migration 077 re-stamps rank_id = 62 - level on every boot, so a row left at
-- level 61 would be demoted straight back to grade 1 on the next deploy. Level
-- 52 is the serial for grade 10 (LevelForGrade in internal/store/users.go), and
-- with the two in agreement 077 skips the row entirely.
--
-- Nothing here can demote anyone. SettleRankProgress takes the highest of the
-- grade from the serial, the grade earned by points, and the stored grade, so
-- an account already above grade 10 keeps what it has and points awarded later
-- still promote normally from grade 10 upward.
--
-- System accounts are excluded: password_hash = '!' marks a row that owns
-- gifts and forge rewards rather than a person who plays.

CREATE TABLE IF NOT EXISTS applied_fixes (name text PRIMARY KEY);

DO $m094_1$
DECLARE
    promoted integer;
    paid integer;
BEGIN
    IF EXISTS (SELECT 1 FROM applied_fixes WHERE name = '094_grade_10_and_40k_cash') THEN
        RETURN;
    END IF;

    -- Grade first. Only accounts below grade 10 are touched, so a hand-awarded
    -- emblem or anyone who has already climbed past it is left alone.
    UPDATE users
       SET rank_id = 10, level = 52
     WHERE password_hash <> '!'
       AND rank_id < 10;
    GET DIAGNOSTICS promoted = ROW_COUNT;

    UPDATE users
       SET cash = cash + 40000
     WHERE password_hash <> '!';
    GET DIAGNOSTICS paid = ROW_COUNT;

    RAISE NOTICE 'one-off grant: % accounts promoted to Onbasi, % accounts paid 40000 cash',
        promoted, paid;

    INSERT INTO applied_fixes (name) VALUES ('094_grade_10_and_40k_cash');
END $m094_1$;
