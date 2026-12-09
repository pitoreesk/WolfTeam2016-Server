-- Play-time rewards (oyna kazan): the tables and the one rule that is live.
--
-- 085 and 101 were a two-file handshake that ran on every boot: 085 seeded
-- the 60-minute daily rule, 101 promoted it to the 120-minute repeating one
-- and then deleted the copy 085 had just put back. Merged, there is nothing
-- to hand over -- the table is created, the period constraint is widened to
-- accept 'every', and the single live rule is seeded once.
--
-- internal/store/play_time_rewards_test.go:284 pins exactly this end state:
-- no 60/daily row, one enabled 120/every rule paying 10.000 Nakit.
--
-- Merged from: 085_play_time_rewards.sql, 101_play_time_repeating_period.sql

-- --------------------------------------------------------------------------
-- from 085_play_time_rewards.sql -- tables only; its seed is superseded below

-- Play-time rewards: "oyna kazan". A player who has played N minutes inside a
-- period gets a currency credit, once per period.
--
-- The client ships its own ladder in wolf.xfs (wt_attributes/ptbonusgold.dat:
-- 48 steps of 30 minutes, 3000 of kind 2 for the first four and 1000 of kind 1
-- after, up to 24 hours) and asks for its state with 0x132a. That file lives
-- inside the client archive and the 0x132b reply format is not verified, so the
-- grant lives here instead: it is configurable without repacking the client,
-- and the credit has to be server-side in any case.
--
-- Migrations are replayed on every start, so everything here is idempotent.

CREATE TABLE IF NOT EXISTS play_time_rewards (
    id       serial PRIMARY KEY,
    enabled  boolean  NOT NULL DEFAULT true,
    minutes  integer  NOT NULL,
    period   text     NOT NULL DEFAULT 'daily',
    currency smallint NOT NULL DEFAULT 1,
    amount   bigint   NOT NULL DEFAULT 0,
    note     text     NOT NULL DEFAULT '',
    -- A week of minutes is far past anything sane and still leaves the
    -- threshold inside the daily bucket's meaningful range.
    CONSTRAINT play_time_rewards_minutes CHECK (minutes BETWEEN 1 AND 10080),
    -- daily resets at UTC midnight; once pays one time per account, ever.
    CONSTRAINT play_time_rewards_period CHECK (period IN ('daily', 'once')),
    -- 1 Nakit, 2 KP, 4 Altin - the same codes shopdata uses.
    CONSTRAINT play_time_rewards_currency CHECK (currency IN (1, 2, 4)),
    CONSTRAINT play_time_rewards_amount CHECK (amount BETWEEN 1 AND 100000000),
    CONSTRAINT play_time_rewards_step UNIQUE (minutes, period)
);

-- The daily bucket. users.play_time_seconds stays the lifetime total; a daily
-- reward cannot be measured against it.
CREATE TABLE IF NOT EXISTS play_time_daily (
    user_id integer NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    on_day  date    NOT NULL,
    seconds bigint  NOT NULL DEFAULT 0,
    PRIMARY KEY (user_id, on_day)
);
CREATE INDEX IF NOT EXISTS play_time_daily_day ON play_time_daily (on_day DESC);

-- The claim row is what makes a threshold pay once: it is inserted inside the
-- same transaction as the credit, so two matches ending together cannot both
-- pay it.
CREATE TABLE IF NOT EXISTS play_time_reward_claims (
    user_id    integer     NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    reward_id  integer     NOT NULL REFERENCES play_time_rewards(id) ON DELETE CASCADE,
    period_key text        NOT NULL,
    granted_at timestamptz NOT NULL DEFAULT now(),
    currency   smallint    NOT NULL,
    amount     bigint      NOT NULL,
    PRIMARY KEY (user_id, reward_id, period_key)
);
CREATE INDEX IF NOT EXISTS play_time_reward_claims_at ON play_time_reward_claims (granted_at DESC);

-- --------------------------------------------------------------------------
-- from 101_play_time_repeating_period.sql -- the constraint widening and the live rule

-- Oyna kazan: a threshold that repeats for as long as the player keeps playing.
--
-- Until now a rule was either 'daily' (the calendar day's connected time, paid
-- once a day) or 'once' (lifetime match time, paid once ever). Neither can
-- express "every two hours, forever", which is what the operator asked for: the
-- task should renew each time it is finished, per player.
--
-- 'every' measures the minutes against CUMULATIVE connected time and keys the
-- claim row by the ordinal of the block just completed - "3" for the third two
-- hour block. play_time_reward_claims already has PRIMARY KEY (user_id,
-- reward_id, period_key) and period_key is text, so the existing "pays once"
-- guarantee carries over unchanged and no table has to be altered.
--
-- Nothing is ever reset, which is deliberate. Migration 096 records what happens
-- when idempotence rests on a counter something can reset: the Discord payout
-- broke silently the moment one was. A block ordinal derived from a monotonic
-- sum cannot be reset.

ALTER TABLE play_time_rewards DROP CONSTRAINT IF EXISTS play_time_rewards_period;
ALTER TABLE play_time_rewards
    ADD CONSTRAINT play_time_rewards_period CHECK (period IN ('daily', 'once', 'every'));

-- Promote the seeded hour-a-day rule in place rather than replacing it: the row
-- keeps its id, so play_time_reward_claims keeps its payment history instead of
-- being cascaded away.
--
-- The NOT EXISTS guard is what makes this safe to replay. Migrations run on
-- every boot, and 085 re-inserts (60, 'daily') whenever it is missing, so on the
-- second boot there IS a 60-minute row again - but by then the 120-minute rule
-- also exists, the UPDATE is blocked, and the DELETE below is what retires the
-- re-seeded duplicate. Order matters: promote first, then delete, or the first
-- run destroys the very row it is meant to promote.
UPDATE play_time_rewards
   SET minutes = 120,
       period  = 'every',
       enabled = true,
       note    = 'Her 2 saat oyun - 10.000 Nakit (suresiz)'
 WHERE id = (SELECT id FROM play_time_rewards
              WHERE minutes = 60 AND period = 'daily'
              ORDER BY id LIMIT 1)
   AND NOT EXISTS (SELECT 1 FROM play_time_rewards
                    WHERE minutes = 120 AND period = 'every');

-- Retire anything still sitting at the old threshold. On a database that
-- stopped after 085 this is the row the UPDATE above has just promoted, so
-- it matches nothing; it only fires where a promotion was blocked.
DELETE FROM play_time_rewards WHERE minutes = 60 AND period = 'daily';

-- The seed, moved here from 085 and rewritten in 2026-09-12's merge.
--
-- It used to live in 085 as (60, 'daily') with ON CONFLICT DO NOTHING, and
-- the two files handed the row back and forth on every single boot: 085
-- re-inserted it, the UPDATE above was blocked by its own NOT EXISTS guard,
-- and the DELETE threw the new row away again. play_time_rewards.id is a
-- serial, and ON CONFLICT evaluates the default before it detects the
-- conflict, so each of those boots burned a sequence value -- the one piece
-- of state the old migration set never converged on.
--
-- INSERT ... SELECT ... WHERE NOT EXISTS produces no row at all when the
-- rule is already there, so nothing is evaluated and the sequence stands
-- still. The end state is the same single row it always was.
INSERT INTO play_time_rewards (minutes, period, currency, amount, note)
SELECT 120, 'every', 1, 10000, 'Her 2 saat oyun - 10.000 Nakit (suresiz)'
 WHERE NOT EXISTS (SELECT 1 FROM play_time_rewards
                    WHERE minutes = 120 AND period = 'every');

-- Old claims are left exactly where they are. Their period_key is a date
-- ('2026-09-07'), and a block ordinal is a small integer, so they can never
-- collide with a new claim - they simply remain as the payment record they are.
