-- Core account schema: every column, constraint and index on users, and the
--
-- six system accounts every gift-sending subsystem needs.
--
-- ADD COLUMN order is load-bearing: pg_dump emits columns in attnum order, so
-- the sequence below (stats, authority, moderation, timed moderation, rank_id,
-- power user, gm_badge) reproduces the layout the old chain produced.
--
-- Two statements were deliberately left behind:
--   * 043's rank_id backfill moved to 050_player_progression.sql, where the
--     rest of the grade ladder settles it.
--   * 068's death-shield backfill moved to 020_inventory_gifts_and_items.sql:
--     it can only match an account that already owns item 10027, and 034/035
--     grant that there.
--
-- The six system accounts must stay in this order. forge_system and
-- lucky_box_system already exist from postgres.sql, so their upserts conflict
-- -- and nextval is evaluated before the conflict is detected, so each burns
-- one id. That is why vip_lounge_system is id 6 and not id 4. Reordering or
-- dropping either upsert shifts every later user id, and with it every
-- inventory.user_id, power_slots.user_id and weapon_slot_extensions.user_id
-- row.
--
-- Merged from: 002_user_match_results.sql, 008_private_ladder.sql (users half), 009_channel_accounts.sql (users half), 011_grade_serials.sql, 023_reserved_rank.sql, 025_user_extended_stats.sql, 027_user_authority.sql, 028_user_moderation.sql, 029_timed_moderation.sql, 043_user_rank.sql (column), 052_power_slot_wire_width.sql, 055_player_chosen_callsign.sql, 067_power_user_settings.sql, 068_power_user_death_shield.sql (column), 079_gm_badge_without_authority.sql, 086_gm_badge_suspended.sql, 093_username_case_insensitive.sql, 106_staff_authority_is_usable_again.sql, and the system-account upserts from 014, 015, 056, 063, 064, 083

-- Created here so a marker-bearing file can never be the first to touch a
-- database. Every such file still carries its own copy of this line.
CREATE TABLE IF NOT EXISTS applied_fixes (name text PRIMARY KEY);

-- --------------------------------------------------------------------------
-- from 002_user_match_results.sql

ALTER TABLE users
    ADD COLUMN IF NOT EXISTS wins integer NOT NULL DEFAULT 0 CHECK (wins >= 0),
    ADD COLUMN IF NOT EXISTS losses integer NOT NULL DEFAULT 0 CHECK (losses >= 0);

-- --------------------------------------------------------------------------
-- from 008_private_ladder.sql -- users half; private_ladder_notices moved to 015

ALTER TABLE users
    ADD COLUMN IF NOT EXISTS ladder_points integer NOT NULL DEFAULT 0
        CHECK (ladder_points >= 0);

CREATE INDEX IF NOT EXISTS users_ladder_rank_idx
    ON users (ladder_points DESC, wins DESC, id);

-- --------------------------------------------------------------------------
-- from 009_channel_accounts.sql -- users half; recommendations moved to 015

ALTER TABLE users
    ADD COLUMN IF NOT EXISTS school_id bigint NOT NULL DEFAULT 0
        CHECK (school_id BETWEEN 0 AND 4294967294),
    ADD COLUMN IF NOT EXISTS school_value bigint NOT NULL DEFAULT 0
        CHECK (school_value BETWEEN 0 AND 4294967295),
    ADD COLUMN IF NOT EXISTS wolf_points bigint NOT NULL DEFAULT 0
        CHECK (wolf_points BETWEEN 0 AND 4294967295);

CREATE UNIQUE INDEX IF NOT EXISTS users_callsign_ci_idx ON users (lower(callsign));

-- --------------------------------------------------------------------------
-- from 011_grade_serials.sql

ALTER TABLE users ALTER COLUMN level SET DEFAULT 61;

-- Grades and current-grade GP are independent authoritative fields. Do not
-- derive the grade here: migrations are replayed by the Compose migration
-- service, and doing so would undo per-grade GP resets and reserved grade 62.

-- --------------------------------------------------------------------------
-- from 023_reserved_rank.sql

ALTER TABLE users DROP CONSTRAINT IF EXISTS users_level_check;
ALTER TABLE users ADD CONSTRAINT users_level_check CHECK (level BETWEEN 1 AND 62);

ALTER TABLE match_rewards DROP CONSTRAINT IF EXISTS match_rewards_level_after_check;
ALTER TABLE match_rewards ADD CONSTRAINT match_rewards_level_after_check CHECK (level_after BETWEEN 1 AND 62);

-- --------------------------------------------------------------------------
-- from 025_user_extended_stats.sql

ALTER TABLE users
    ADD COLUMN IF NOT EXISTS draws integer NOT NULL DEFAULT 0 CHECK (draws >= 0),
    ADD COLUMN IF NOT EXISTS headshot_kills integer NOT NULL DEFAULT 0 CHECK (headshot_kills >= 0),
    ADD COLUMN IF NOT EXISTS special_weapon_kills integer NOT NULL DEFAULT 0 CHECK (special_weapon_kills >= 0),
    ADD COLUMN IF NOT EXISTS wolf_kills integer NOT NULL DEFAULT 0 CHECK (wolf_kills >= 0),
    ADD COLUMN IF NOT EXISTS play_time_seconds bigint NOT NULL DEFAULT 0
        CHECK (play_time_seconds BETWEEN 0 AND 4294967295);

-- --------------------------------------------------------------------------
-- from 027_user_authority.sql

ALTER TABLE users
    ADD COLUMN IF NOT EXISTS authority smallint NOT NULL DEFAULT 0
        CHECK (authority BETWEEN 0 AND 255);

-- --------------------------------------------------------------------------
-- from 028_user_moderation.sql

ALTER TABLE users
    ADD COLUMN IF NOT EXISTS muted boolean NOT NULL DEFAULT false,
    ADD COLUMN IF NOT EXISTS mute_reason varchar(255) NOT NULL DEFAULT '',
    ADD COLUMN IF NOT EXISTS banned boolean NOT NULL DEFAULT false,
    ADD COLUMN IF NOT EXISTS ban_reason varchar(255) NOT NULL DEFAULT '';

-- --------------------------------------------------------------------------
-- from 029_timed_moderation.sql

ALTER TABLE users
    ADD COLUMN IF NOT EXISTS mute_started_at timestamptz,
    ADD COLUMN IF NOT EXISTS mute_expires_at timestamptz,
    ADD COLUMN IF NOT EXISTS ban_started_at timestamptz,
    ADD COLUMN IF NOT EXISTS ban_expires_at timestamptz;

UPDATE users
SET mute_started_at = COALESCE(mute_started_at, now())
WHERE muted AND mute_started_at IS NULL;

UPDATE users
SET ban_started_at = COALESCE(ban_started_at, now())
WHERE banned AND ban_started_at IS NULL;

CREATE INDEX IF NOT EXISTS users_active_mute_idx
    ON users (mute_expires_at)
    WHERE muted;

CREATE INDEX IF NOT EXISTS users_active_ban_idx
    ON users (ban_expires_at)
    WHERE banned;

-- --------------------------------------------------------------------------
-- from 043_user_rank.sql -- column only

-- 043_user_rank.sql
--
-- CShell indexes every rank ("rutbe"/grade) display from AuthGradeMark.txt
-- (WT_Interface\Attributes\Class\AuthGradeMark.txt, GradeNumber 0..66) using a
-- server-supplied byte:
--   * 0x1335 user-info writes it at profile obj+0x20 (also copied to +A84),
--   * roster 0x1503 carries it in the ChannelUser level slot,
--   * pride member rows 0x171F carry it per member.
-- The clan-create validator (CShell sub_70819D40) rejects creators whose byte
-- is below 9 ("Acemi Onbasi") or whose gold is below 30000.
--
-- rank_id stores that server-side grade directly so operators can grant ranks;
-- the backfill preserves the previously shipped behavior instead of inventing
-- an unverified GP ladder:
--   * staff accounts get 28, the grade observed for admin in legacy captures,
--   * regular accounts reuse the shipped level-derived policy.

ALTER TABLE users ADD COLUMN IF NOT EXISTS rank_id smallint NOT NULL DEFAULT 0;

-- Removed 2026-09-11. This tied a grade to a power: it pulled any account
-- with authority to grade 28, and migration 050 pulled it straight back to
-- the ordinary ladder - both replaying on every deploy, fighting each other.
-- Authority is a power and a grade is progress; a GM now climbs like anyone.
--   UPDATE users SET rank_id = 28 WHERE authority > 0 AND rank_id = 0;

-- --------------------------------------------------------------------------
-- from 052_power_slot_wire_width.sql

-- 052_power_slot_wire_width.sql
--
-- The equipment table was capped at slots 0..33: twenty-four weapon slots
-- (four sets of six) plus ten power slots at 24..33. That count came from the
-- ten purchasable power-slot vouchers (10050..10059), but it is not the width
-- of the wire.
--
-- CShell serializes fifteen power UInt32s in every 0x1414 record and reads the
-- same fifteen back out of 0x1433. Its record parser sub_70704B20 fills a
-- fifteen-element vector: entries 0..2 are copied verbatim, entries 3..14 are
-- the compacted list of products sub_705148C0 recognizes as power items, and
-- the block is skipped as a fixed sixty bytes for sets 1..3. The builder
-- sub_706D65D0 writes min(vectorSize, 15) entries back. The unlocked-slot
-- count travels separately in record byte 87.
--
-- Because the server stored only ten of the fifteen, a player with more than
-- ten entries had the tail silently zeroed on every reload: capture
-- live_20260828_021914 shows the client sending twelve entries at t=15.70 and
-- the server echoing entries 10 and 11 (items 18004 and 19601) as zero in the
-- 0x1433 at t=22.10, after which the client dropped them from its own vector.
--
-- Widening the range to 0..38 gives slots 24..38 to the fifteen wire entries.
-- No data moves: slots 24..33 keep their meaning as wire entries 0..9.

ALTER TABLE equipment DROP CONSTRAINT IF EXISTS equipment_slot_check;
ALTER TABLE equipment ADD CONSTRAINT equipment_slot_check CHECK (slot BETWEEN 0 AND 38);

-- --------------------------------------------------------------------------
-- from 055_player_chosen_callsign.sql

-- Players choose their own callsign inside the game instead of inheriting the
-- account name.
--
-- CShell already ships the whole flow: WolfTeam::WNickNameMessageBox
-- (sub_707ABDB0) validates the typed name with sub_707BCC10(text, 12), sends it
-- as UTF-16 in 0x1310 (builder sub_706924B0) and stores the reply at
-- player+0x1DC (parser sub_70692570). Registration used to copy the username
-- into the callsign column, so the box was never reached and every account
-- carried a name it never picked.
--
-- Two schema facts have to hold for that to work:
--
--   1. Several accounts can be waiting to be named at the same time, so the
--      case-insensitive uniqueness rule has to ignore the empty callsign. A
--      plain unique index would let exactly one unnamed account exist.
--   2. Nothing may store a name the client cannot produce. Twelve is the
--      client's own limit. char_length counts code points while the packet
--      counts UTF-16 units; they differ only outside the BMP, and the server's
--      validCallsign counts the units, so this constraint is the backstop for
--      administrative tooling rather than the primary gate.

ALTER TABLE users ALTER COLUMN callsign SET DEFAULT '';


-- Guarded 2026-09-12. This pair ran unconditionally, so every deploy dropped
-- and rebuilt the index postgres.sql:29 had already created in exactly this
-- partial shape. It now fires only on a database still carrying the
-- full-table index the old 009_channel_accounts.sql created.
DO $callsign055$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_indexes
         WHERE schemaname = 'public'
           AND indexname = 'users_callsign_ci_idx'
           AND indexdef LIKE '%WHERE%'
    ) THEN
        DROP INDEX IF EXISTS users_callsign_ci_idx;
        CREATE UNIQUE INDEX users_callsign_ci_idx ON users (lower(callsign)) WHERE callsign <> '';
    END IF;
END $callsign055$;

ALTER TABLE users DROP CONSTRAINT IF EXISTS users_callsign_length_check;
-- NOT VALID still enforces the rule on every insert and update; it only skips
-- the initial full-table scan so a database that already holds a longer legacy
-- name migrates instead of failing and taking the game service down with it.
ALTER TABLE users ADD CONSTRAINT users_callsign_length_check
    CHECK (char_length(callsign) <= 12) NOT VALID;

-- Where no legacy row violates it, mark the constraint fully validated so the
-- schema does not carry a permanent NOT VALID marker.
DO $callsignlen055$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM users WHERE char_length(callsign) > 12) THEN
        ALTER TABLE users VALIDATE CONSTRAINT users_callsign_length_check;
    ELSE
        RAISE NOTICE 'users.callsign: % row(s) exceed 12 characters and were left as they are',
            (SELECT count(*) FROM users WHERE char_length(callsign) > 12);
    END IF;
END
$callsignlen055$;

-- --------------------------------------------------------------------------
-- from 067_power_user_settings.sql

-- Power User chat colour and call-sign prefix, made to survive a logout.
--
-- 0x1328 carries the two settings the GUCLU KULLANICI options tab edits: a
-- 32-bit chat colour and a byte-counted UTF-16 label that the client prints in
-- front of the call-sign. The server was storing both on the SESSION only, so
-- they worked for as long as the player stayed connected and were gone the next
-- time they logged in - which is exactly what the operator saw.
--
-- The label ceiling is the client's own: PowerUserInfoPayload writes its length
-- as one byte of UTF-16 pairs, so 127 units is the most that can travel.

ALTER TABLE users ADD COLUMN IF NOT EXISTS power_user_color bigint NOT NULL DEFAULT 0;
ALTER TABLE users ADD COLUMN IF NOT EXISTS power_user_label varchar(127) NOT NULL DEFAULT '';

DO $poweruser067$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'users_power_user_color_check') THEN
        ALTER TABLE users ADD CONSTRAINT users_power_user_color_check
            CHECK (power_user_color BETWEEN 0 AND 4294967295);
    END IF;
END $poweruser067$;

COMMENT ON COLUMN users.power_user_color IS
    'Power User chat colour, the UInt32 0x1328 carries. Applied only while the '
    'account holds an active Power User item (10027).';

COMMENT ON COLUMN users.power_user_label IS
    'Power User call-sign prefix. The client sends its length as one byte of '
    'UTF-16 pairs, so 127 units is the hard ceiling.';

-- --------------------------------------------------------------------------
-- from 068_power_user_death_shield.sql -- column only

-- Power User death-count shield: the "100 kere olmemelisiniz" pack perk.
--
-- The EX-item Power User pack (shopdata 14227) grants inventory 10027 for 30
-- days plus tattoo 12198 for 7 days, and the client's own pack description
-- (stringtable 3242/3243) lists a 100-death allowance among its effects.
--
-- CShell proves the wire contract. Its 0x1327 parser sub_70693860 stores the
-- SECOND UInt32 of the reply into the account object at +0x9FC, and the
-- in-match effect HUD sub_704CCDB0 reads that same field back, formats it
-- through string-table entry 181 ("%d defa Olum Sayimi Kalmadi") and only
-- shows the row when feature-mask bit 0x08 (sub_705C4330) is set AND the
-- stored count is non-zero. Entry 182 ("Oldurulme sayiniz kaydedilmeyecek.")
-- is the companion caption. Nothing in CShell ever writes +0x9FC apart from
-- that parser, so the remaining allowance is server state: the server has to
-- own the counter, decrement it per death, and report what is left.
--
-- The server was sending a hardcoded 1 in that field, so the pack never
-- showed its 100 deaths and every death still incremented users.deaths.

ALTER TABLE users
    ADD COLUMN IF NOT EXISTS power_user_deaths_remaining integer NOT NULL DEFAULT 0;

DO $deaths068$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint
                   WHERE conname = 'users_power_user_deaths_remaining_check') THEN
        ALTER TABLE users ADD CONSTRAINT users_power_user_deaths_remaining_check
            CHECK (power_user_deaths_remaining BETWEEN 0 AND 65535);
    END IF;
END $deaths068$;

COMMENT ON COLUMN users.power_user_deaths_remaining IS
    'Remaining Power User death-count allowance. Sent as the second UInt32 of '
    '0x1327 (account +0x9FC) and consumed instead of users.deaths while it is '
    'above zero. Set to 100 whenever Power User item 10027/10029 is granted.';

-- --------------------------------------------------------------------------
-- from 079_gm_badge_without_authority.sql

-- The GM (Turkish: OG) mark, separated from the GM powers.
--
-- THE PROBLEM
-- -----------
-- CShell decides "is this account staff" with one predicate, sub_7052CDD0:
--
--     bool isStaff(char authority) { return authority == 12 || authority == 13
--                                        || authority == 10; }
--
-- It has twenty-two call sites, and the emblem is one of them. AuthGradeMark.txt
-- gives every grade record two textures - AUTH_Normal_Grade (class\NN.dtx) and
-- AUTH_Master_Grade (class\GM.dtx) - and sub_706475B0 picks between them:
--
--     if (isStaff(authority)) getMasterTexture(); else getNormalTexture();
--
-- So the mark and the powers ride the same byte. Setting users.authority to 10,
-- 12 or 13 lights the emblem AND turns on every staff branch, and an account set
-- that way spawns on the field with 0 HP. Authority 10 is explained - it is the
-- observer value sub_70574070 tests - but 12 was proven to do it too and the
-- cause was never located.
--
-- THE SPLIT THAT MAKES IT SAFE
-- ----------------------------
-- The authority byte reaches the client in four places, and only one of them
-- becomes the in-match player object:
--
--   0x1335 own-account info        -> account object      display
--   user-profile reply             -> profile window      display
--   channel user list              -> channel list rows   display
--   room roster / enter-room       -> player object +36   IN MATCH
--
-- sub_70652F80 parses the roster record and writes its third field into player
-- object +36; that is the value sub_70574070 reads. So the mark can be lit in
-- the three display packets while the roster keeps the account's real authority.
-- A match then sees a byte-identical ordinary player and the 0-HP spawn cannot
-- occur, whatever its cause is.
--
-- gm_badge is appearance only. It is never consulted by hasStaffAuthority, so it
-- grants no moderation command, no kick immunity, no room class-limit bypass and
-- no room-password bypass. users.authority stays the power byte and stays 0.

ALTER TABLE users
    ADD COLUMN IF NOT EXISTS gm_badge boolean NOT NULL DEFAULT false;

COMMENT ON COLUMN users.gm_badge IS
    'Appearance only: draws AUTH_Master_Grade (class\GM.dtx) in the account, '
    'profile and channel-user packets. Never written into the room roster, so it '
    'cannot reach the in-match player object, and never grants a staff power - '
    'that is users.authority.';

-- --------------------------------------------------------------------------
-- from 086_gm_badge_suspended.sql

-- The GM (OG) mark is suspended, not removed.
--
-- WHY
-- ---
-- The mark and the in-match player state cannot be separated in this client.
-- The room roster's authority becomes player object +36, and sub_70574160
-- returns that field raw while EVERY caller tests it as a boolean rather than
-- against a value:
--
--     0x7057743C   test al, al   jnz
--     0x708154A9   test al, al   jz
--     0x708162F1   test al, al   jnz
--     0x708429CC   test al, al   jnz, then object type 0x10/0x11 and the
--                                sub_70574070 observer test
--
-- So any non-zero in-match authority drops the account out of the ordinary
-- living-player path and it stands on the field with 0 HP. 10 and 12 behave
-- identically because the value is never compared - which is why the older
-- "authority 12 also spawns with 0 HP, cause unfound" note was right and the
-- cause was simply "not zero". Measured again on 2026-09-01.
--
-- The mark can therefore only ever appear in the account, profile and
-- channel-user packets, never in the room, the scoreboard or a match, and the
-- friend list has no authority field on its wire at all. The operator's call is
-- that a mark that stops at the lobby is not worth having, so nobody carries it
-- for now.
--
-- WHAT THIS DOES
-- --------------
-- Clears every badge. The users.gm_badge column, the wireAuthority split, the
-- panel control and the tests all stay in place so the feature can be resumed
-- by flipping gmBadgeSuspended in internal/game/authority.go and re-enabling the
-- panel control. Nothing about users.authority changes: it was, and remains, 0
-- for every account.

-- The clear that used to be here ran on EVERY deploy, because the migrate
-- service replays every file. Migration 106 resumed the badge, so leaving it
-- would have wiped an operator's grant at the next restart - the same trap
-- migration 050 set for users.authority. Removed 2026-09-11; the history
-- above is kept.

COMMENT ON COLUMN users.gm_badge IS
    'SUSPENDED 2026-09-01 - kept for a future attempt, currently false for every '
    'account and ignored by the server (gmBadgeSuspended). Appearance only: it '
    'never granted a staff power, and it can never reach the room roster because '
    'the client boolean-tests the in-match authority and any non-zero value '
    'leaves the player with 0 HP.';

-- --------------------------------------------------------------------------
-- from 093_username_case_insensitive.sql

-- Logging in stops caring about capitals.
--
-- Players type their name the way they remember it, not the way they typed it
-- the day they registered, and the server compared the two exactly. The client
-- has no way to say "that name does not exist" separately from "that password
-- is wrong" - both come back as one refusal - so someone who capitalised their
-- own name spent the evening certain their password had been changed.
--
-- Passwords stay case-sensitive. Only the name is matched loosely.
--
-- This index is not an optimisation, it is what makes the loose match safe. The
-- moment two accounts can differ by capitals alone, "lower(username) = lower($1)"
-- matches two rows and the login lands on whichever one the planner returned
-- first. usernames are ASCII by construction (see usernamePattern in
-- internal/store/postgres_accounts.go), so lower() is unambiguous here - unlike
-- callsigns, which is why users_callsign_ci_idx already exists beside it.

-- Refuse to build the index over existing collisions with a message that names
-- them. Without this the deploy would stop on a bare "could not create unique
-- index" and the operator would have to go find the rows themselves.
DO $username093$
DECLARE
    collisions text;
BEGIN
    SELECT string_agg(spellings, '; ')
      INTO collisions
      FROM (SELECT string_agg(username, ' / ') AS spellings
              FROM users
             GROUP BY lower(username)
            HAVING count(*) > 1) AS duplicated;
    IF collisions IS NOT NULL THEN
        RAISE EXCEPTION
            'kullanici adlari yalnizca buyuk/kucuk harfle ayrisiyor, once bunlari birlestirin: %',
            collisions;
    END IF;
END $username093$;

CREATE UNIQUE INDEX IF NOT EXISTS users_username_ci_idx ON users (lower(username));

-- --------------------------------------------------------------------------
-- from 106_staff_authority_is_usable_again.sql

-- Staff authority is usable again, because the thing that broke it was the
-- room roster and the server no longer writes a staff byte into it.
--
-- WHAT WAS WRONG
-- --------------
-- users.authority reached the client in five packets, and one of them was the
-- room roster (0x1605 / 0x1607). CShell's sub_70652F80 zero-extends that byte
-- into the in-match player object at +0x24, and authority 10 is the value the
-- client ORs with its own observer flag:
--
--     if (IsObserverMode() || player.authority == 10) { observer path }
--
-- measured at 0x70714F17 and 0x707863DB. The living-player predicate
-- sub_70800F50 excludes exactly that value, so a 10 in the roster is a player
-- the client never treats as alive - and an account that was granted staff
-- stood on the field with 0 HP.
--
-- Migration 050 answered this by wiping every staff value on every start. That
-- kept the field safe and the feature dead: an operator could grant authority
-- and lose it at the next deploy.
--
-- WHAT CHANGED
-- ------------
-- rosterMember now writes a constant 0. The roster is the only packet that
-- reaches a match, so no staff value can get there whatever the column says,
-- and the account column is free to carry the powers again. The server-side
-- gates never read the wire: hasStaffAuthority reads users.authority directly,
-- so GM commands, silence immunity and the room class-limit bypass all work
-- with a zero on the roster.
--
-- The clear is therefore removed from 050. Nothing here re-grants anything -
-- every account is authority 0 today and stays that way until an operator sets
-- one from the panel, which now has a selector for it.
--
-- WHAT IS STILL NOT KNOWN
-- -----------------------
-- 050 measured authority 12 spawning with 0 HP across three controlled logins.
-- A full disassembly of the client in 2026-09-11 found no mechanism for it:
-- sub_70574160 is bool(authority == 12 || 13) and its eight callers are all
-- name-label and radar cosmetics - none touches health, spawn, team or slot.
-- Only 10 reaches the observer path. So either the 12 measurement carried
-- something else with it, or the mechanism is somewhere the scan did not look.
-- Until that is settled, 12 is treated as unsafe in the roster alongside 10,
-- which costs nothing: the roster is zero for everyone.

COMMENT ON COLUMN users.authority IS
    'CShell authority byte, and a real power: hasStaffAuthority (10/12/13) '
    'grants the GM chat commands, immunity from the channel silence and the '
    'room class-limit bypass, and 10 alone bypasses a room password. It is '
    'never written into the room roster - the server pins that field to 0 - so '
    'granting it no longer costs the account its hit points. 16 belongs to AI '
    'room members and must never be given to a person. 0 is an ordinary player.';

-- --------------------------------------------------------------------------
-- from 014, 015, 056, 063, 064, 083 -- the six system accounts, in id order

INSERT INTO users (username, password_hash, callsign, level, gp, gold, wc, cash)
VALUES ('forge_system', '!', 'Item Forge', 61, 0, 0, 0, 0)
ON CONFLICT (username) DO UPDATE SET callsign = EXCLUDED.callsign;

INSERT INTO users (username, password_hash, callsign, level, gp, gold, wc, cash)
VALUES ('lucky_box_system', '!', 'Lucky Box', 61, 0, 0, 0, 0)
ON CONFLICT (username) DO UPDATE SET callsign = EXCLUDED.callsign;

INSERT INTO users (username, password_hash, callsign, level, gp, gold, wc, cash)
VALUES ('vip_lounge_system', '!', 'VIP Lounge', 61, 0, 0, 0, 0)
ON CONFLICT (username) DO UPDATE SET callsign = EXCLUDED.callsign;

INSERT INTO users (username, password_hash, callsign, level, gp, gold, wc, cash)
VALUES ('coupon_system', '!', 'Coupon', 61, 0, 0, 0, 0)
ON CONFLICT (username) DO UPDATE SET callsign = EXCLUDED.callsign;

INSERT INTO users (username, password_hash, callsign, level, gp, gold, wc, cash)
VALUES ('event_system', '!', 'Event', 61, 0, 0, 0, 0)
ON CONFLICT (username) DO UPDATE SET callsign = EXCLUDED.callsign;

INSERT INTO users (username, password_hash, callsign, level, gp, gold, wc, cash)
VALUES ('admin_system', '!', 'Yonetim', 61, 0, 0, 0, 0)
ON CONFLICT (username) DO UPDATE SET callsign = EXCLUDED.callsign;
