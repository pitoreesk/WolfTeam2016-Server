-- The Camp system ("Kaos"): membership, the fee schedule, and the season.
--
-- The client has shipped this whole feature since 2016 and the server has
-- never had any of it: a lobby button, six UI classes, 45 rank insignia in
-- campdata.dat, the Turkish strings at stringtable 232-244, and three server
-- error codes (S3077 camp full, S3078 you must join a camp, S3079 the ranking
-- season has ended) that nothing has ever produced. Pressing the button sent
-- 0x1384 and got silence.
--
-- Three camps, fixed at three: the client ships CampAMark, CampBMark and
-- CampCMark and campdata.dat describes exactly those three ladders. A fourth
-- camp would be a camp with no insignia, so the CHECK is a real constraint
-- rather than a guess at a range.
--
-- Nothing here pays a reward. The season window exists because the client has
-- an error string for a finished season and will otherwise let a player join
-- one that is over; what a finished season *pays* is deliberately not decided
-- yet, and there must be no payout code until it is.

CREATE TABLE IF NOT EXISTS camp_members (
    user_id    integer     NOT NULL PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    -- 1, 2, 3 = the A, B and C the textures are named for. There is no zero:
    -- "no camp" is the absence of the row, not a value, so a player who has
    -- never joined and a player whose camp was somehow cleared cannot end up
    -- looking different to the join path.
    camp       smallint    NOT NULL CHECK (camp BETWEEN 1 AND 3),
    -- Lifetime contribution to that camp. bigint because it accumulates from
    -- every match for as long as the account lives, and the wire field it
    -- feeds is a UInt32 that the server clamps rather than wraps.
    points     bigint      NOT NULL DEFAULT 0 CHECK (points >= 0),
    joined_at  timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);

-- The standings are a sum over this column, so the index is the leaderboard.
CREATE INDEX IF NOT EXISTS camp_members_camp_idx ON camp_members (camp);

CREATE TABLE IF NOT EXISTS camp_fees (
    -- 0 = join, 1 = change camp, 2 = donation unit price. The client is sent
    -- all three in 0x137B and echoes one back in its request; which slot is
    -- which is fixed here and never read from the client.
    kind     smallint NOT NULL PRIMARY KEY CHECK (kind BETWEEN 0 AND 2),
    price    integer  NOT NULL DEFAULT 0 CHECK (price >= 0),
    -- The house currency codes: 1 = Cash (Nakit), 2 = WC (KP), 4 = Gold
    -- (Altın), the same three CommitPurchase and gifts.currency use.
    --
    -- These are NOT the numbers on the wire. The camp packets carry 0, 1, 2
    -- indexing stringtable 235/236/237 - Nakit, Altın, KP - so 1 there means
    -- Gold and 2 means KP, while 1 here means Cash and 4 means Gold. The
    -- mapping lives in one Go function with a test; storing the house code
    -- keeps this table readable next to every other currency column.
    currency smallint NOT NULL DEFAULT 4 CHECK (currency IN (1, 2, 4))
);

CREATE TABLE IF NOT EXISTS camp_config (
    -- One row. The pattern daily_shop and match_reward_formula use.
    singleton         boolean     NOT NULL PRIMARY KEY DEFAULT true CHECK (singleton),
    enabled           boolean     NOT NULL DEFAULT false,
    season_starts_on  date        NOT NULL DEFAULT CURRENT_DATE,
    season_ends_on    date        NOT NULL DEFAULT (CURRENT_DATE + 90),
    -- How much of a match's GP also goes to the player's camp, in percent. 0
    -- disables match contribution without disabling the screen.
    match_gp_percent  smallint    NOT NULL DEFAULT 10 CHECK (match_gp_percent BETWEEN 0 AND 100),
    -- Members per camp, for S3077. 0 means no ceiling.
    camp_capacity     integer     NOT NULL DEFAULT 0 CHECK (camp_capacity >= 0),
    updated_at        timestamptz NOT NULL DEFAULT now(),
    CHECK (season_ends_on >= season_starts_on)
);

-- Seeds. INSERT ... SELECT ... WHERE NOT EXISTS rather than ON CONFLICT DO
-- NOTHING: this file is replayed on every boot, and DO NOTHING would resurrect
-- a row an operator deleted last week. 111_match_reward_economy.sql spells the
-- same reasoning out.
--
-- enabled defaults to false, so deploying this changes nothing until an
-- operator turns it on. A feature that switches itself on during a restart is
-- how a test server surprises its players.
INSERT INTO camp_config (singleton) SELECT true
 WHERE NOT EXISTS (SELECT 1 FROM camp_config);

INSERT INTO camp_fees (kind, price, currency)
SELECT * FROM (VALUES
    -- Joining is cheap, changing camp is not, and a donated point costs one
    -- Gold. Starting numbers an operator is expected to tune, not balance.
    (0::smallint, 10000, 4::smallint),
    (1::smallint, 50000, 4::smallint),
    (2::smallint,     1, 4::smallint)
) AS seed(kind, price, currency)
 WHERE NOT EXISTS (SELECT 1 FROM camp_fees);

COMMENT ON TABLE camp_members IS
    'Which camp an account belongs to and what it has contributed. The absence '
    'of a row is "no camp"; the camp screen and the join path both read it '
    'live, so an operator edit takes effect on the next packet.';

COMMENT ON TABLE camp_fees IS
    'What joining, changing camp and one donated point cost. Sent to the '
    'client in 0x137B and echoed back in its requests - the echo is ignored '
    'and the price is always re-read from here.';

COMMENT ON TABLE camp_config IS
    'One row: whether the Camp screen is on, the ranking season window, how '
    'much of a match GP award also feeds the camp, and the per-camp member '
    'ceiling. Read per request; no publish step and no poll.';
