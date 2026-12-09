-- Rank rewards: what reaching a grade pays, and what has already been paid.
--
-- The ladder is users.rank_id, the 67 grades AuthGradeMark.txt defines and
-- internal/gameart/assets/grades.json names, "Acemi Er" through "Mareşal".
-- Reaching one has always paid nothing: the emblem changed and that was the
-- whole reward.
--
-- NOT retroactive, deliberately. A reward is granted at the moment
-- creditGradePoints settles a grade above the one the account effectively
-- held; an account already sitting above a grade when its reward is
-- configured gets nothing. There is no backfill here and there must not be
-- one - the alternative is that configuring grade 12 pays every veteran at
-- once, on whichever match happens to land first.
--
-- Delivery is the gift box, like every other configured reward on this server
-- (coupons.go, events.go, lucky_box_bonus.go, vip_lounge.go), never a direct
-- inventory write: the gift box is what survives a full inventory, an
-- already-owned permanent, and a player who is not signed in.
--
-- Nothing is seeded. A server that deploys this pays nothing until an operator
-- fills the table in, which is the only safe default: a seeded row would pay
-- out on the first match after the container restarts.

CREATE TABLE IF NOT EXISTS grade_rewards (
    -- The grade REACHED, not the one left behind.
    --
    -- The floor is 2, not 0. Grade 0 belongs to the reserved serial 62, which
    -- SettleRankProgress returns untouched and which therefore never promotes
    -- at all; grade 1 is where registration puts every account, so nothing can
    -- be promoted *into* it either. Refused here rather than silently ignored
    -- at grant time, so an operator finds out while saving instead of
    -- wondering why the row never pays.
    grade      smallint    NOT NULL CHECK (grade BETWEEN 2 AND 66),
    -- 30000 and up is the character range. tutorial_rewards picked the same
    -- ceiling for the same reason: a progression reward hands out an ordinary
    -- inventory item, not a character.
    item_id    integer     NOT NULL CHECK (item_id BETWEEN 1 AND 29999),
    days       smallint    NOT NULL DEFAULT 0 CHECK (days BETWEEN 0 AND 3650),
    quantity   integer     NOT NULL DEFAULT 1 CHECK (quantity BETWEEN 1 AND 65535),
    updated_at timestamptz NOT NULL DEFAULT now(),
    -- (grade, item_id), not (grade): a grade may pay more than one thing, and
    -- changing the item at a grade ADDS a second reward rather than replacing
    -- the first. tutorial_rewards means the same by its key and says so on its
    -- page; this one has to say it too or the first operator configures two
    -- rewards by accident.
    PRIMARY KEY (grade, item_id),
    -- The days-versus-pieces rule the rest of the schema carries. A grant
    -- holds a duration or a stack and never both; zero days with quantity 1 is
    -- a permanent single item and is legal for either kind. Which kind an item
    -- wants comes from shopdata (IsPieceDescribedItem) and is decided in the
    -- panel, because this file cannot read a .dat.
    CONSTRAINT grade_rewards_units CHECK (days = 0 OR quantity = 1)
);

-- The ledger: one row per (account, grade, item) that has ever been owed.
--
-- On the promotion path alone this would be redundant, because
-- SettleRankProgress only ever promotes. It is not redundant, because rank_id
-- and gp have three other writers:
--
--   * the account form at cmd/wtpanel/main.go writes callsign, level, rank_id
--     and gp in ONE statement - an operator fixing a callsign re-posts the
--     whole form, and resetting an account's points is three adjacent boxes;
--   * /veritabani has users in its writable set (dbbrowser.go tablePolicy),
--     so rank_id can be edited cell by cell;
--   * 050_player_progression.sql re-stamps rank_id on every boot.
--
-- Without this table, an operator who zeroes an account's points has armed the
-- whole ladder to pay a second time. Lowering rank_id alone is absorbed by
-- taking the old-side baseline from SettleRankProgress, which recovers the
-- real grade from gp - but lowering gp cannot be absorbed, because gp IS the
-- ladder.
--
-- item_id, days and quantity are a SNAPSHOT, not a pointer into grade_rewards.
-- An operator editing the table tomorrow must not change what an already-owed
-- reward pays, and a deleted row must still explain a gift that was sent.
--
-- delivered_at is the other half of its job: a gift box that is full at the
-- moment of promotion must cost the player neither the reward nor the
-- promotion, so the row is written owed and the delivery is retried later.
CREATE TABLE IF NOT EXISTS grade_reward_grants (
    user_id      integer     NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    grade        smallint    NOT NULL CHECK (grade BETWEEN 2 AND 66),
    item_id      integer     NOT NULL CHECK (item_id BETWEEN 1 AND 29999),
    days         smallint    NOT NULL DEFAULT 0 CHECK (days BETWEEN 0 AND 3650),
    quantity     integer     NOT NULL DEFAULT 1 CHECK (quantity BETWEEN 1 AND 65535),
    promoted_at  timestamptz NOT NULL DEFAULT now(),
    delivered_at timestamptz,
    -- ON DELETE SET NULL is load-bearing, not tidiness. purgeExpiredGiftsTx is
    -- a global DELETE FROM gifts and runs inside seven other subsystems'
    -- transactions; the default NO ACTION would make that delete fail the
    -- first time a grade reward passed its ninety days, taking every coupon
    -- redemption and lucky-box open down with it.
    gift_id      bigint      REFERENCES gifts(id) ON DELETE SET NULL,
    PRIMARY KEY (user_id, grade, item_id)
);

-- The retry sweep reads exactly this predicate. Partial, because the answer is
-- almost always "none" and a full index on a table that only grows would be
-- paid for on every promotion.
CREATE INDEX IF NOT EXISTS grade_reward_grants_pending_idx
    ON grade_reward_grants (user_id) WHERE delivered_at IS NULL;

-- --------------------------------------------------------------------------
-- The seventh system sender.
--
-- Appended here rather than added to 010_core_account_schema.sql's block,
-- because that block's order is load-bearing and says so: reordering or
-- dropping one of those upserts shifts every later user id, and with it every
-- inventory.user_id row on a fresh database.
--
-- INSERT ... SELECT ... WHERE NOT EXISTS, not the ON CONFLICT DO UPDATE its six
-- neighbours use. Migrations replay on every boot, users.id is GENERATED BY
-- DEFAULT AS IDENTITY, and ON CONFLICT evaluates the default before it detects
-- the conflict - so each of those six upserts burns an identity value every
-- time the stack comes up. 085_play_time_rewards.sql documents the same trap.
-- This form produces no row at all once the account exists, so nothing is
-- evaluated and the sequence stands still.
--
-- The explicit zeros matter: users.gold, wc and cash each default to
-- 100,000,000. password_hash '!' is the lock-out marker.
INSERT INTO users (username, password_hash, callsign, level, gp, gold, wc, cash)
SELECT 'grade_system', '!', 'Rutbe', 61, 0, 0, 0, 0
 WHERE NOT EXISTS (SELECT 1 FROM users WHERE username = 'grade_system');

COMMENT ON TABLE grade_rewards IS
    'What reaching a rank_id grade pays. Read once per promotion, inside the '
    'transaction that settles the grade, so an operator edit is live for the '
    'next promotion with no publish step. An empty table pays nothing and is '
    'the shipped state.';

COMMENT ON TABLE grade_reward_grants IS
    'One row per grade an account has been promoted into since rank rewards '
    'were switched on, written in the same transaction as the promotion. The '
    'primary key is what makes a re-climbed grade pay nothing; a null '
    'delivered_at is a reward the gift box was too full to take, which the '
    'next mailbox read retries.';
