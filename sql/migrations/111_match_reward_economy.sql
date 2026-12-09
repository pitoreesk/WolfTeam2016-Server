-- The match reward economy, moved out of Go and into rows an operator can edit.
--
-- MatchAward and RoundAward were formulas in internal/game/combat_protocol.go
-- and the per-item bonus percentages were a map literal in reward.go. For a
-- private server, how fast players earn is the single most-adjusted number
-- there is, and adjusting it meant editing Go and rebuilding two images.
--
-- The seeds below are today's constants, exactly. Deploying this must not
-- change a single payout; internal/game/reward_config_test.go parses this file
-- and fails if the two ever drift.
--
-- Reload is a thirty-second poll, the way chat_filter_words is read, not a
-- revision trigger. The market NOTIFY machinery exists because a catalog
-- refresh is expensive, because a bulk apply must be debounced, and because
-- connected clients have to be told the revision moved. None of that is true
-- of a hundred tiny rows no client ever sees, and hanging these off
-- market_catalog_changed() would make every economy tweak cost every player a
-- price-cache refetch.

CREATE TABLE IF NOT EXISTS match_reward_formula (
    scope          text        PRIMARY KEY,
    base_gold      integer     NOT NULL,
    kill_gold      integer     NOT NULL,
    objective_gold integer     NOT NULL,
    win_gold       integer     NOT NULL,
    base_gp        integer     NOT NULL,
    kill_gp        integer     NOT NULL,
    objective_gp   integer     NOT NULL,
    win_gp         integer     NOT NULL,
    kill_cap       integer     NOT NULL DEFAULT 100,
    objective_cap  integer     NOT NULL DEFAULT 20,
    updated_at     timestamptz NOT NULL DEFAULT now(),
    -- 'match' is the figure the end-game screen reports for the whole match.
    -- 'round' is an advance paid at each round close and subtracted from it --
    -- not extra income. See RoundAward's comment in combat_protocol.go. Round
    -- rates above match rates turn that advance into real extra income, which
    -- the panel refuses before saving; it cannot be a CHECK because the two
    -- live in different rows.
    CONSTRAINT match_reward_formula_scope CHECK (scope IN ('match', 'round')),
    CONSTRAINT match_reward_formula_amounts CHECK (
        base_gold BETWEEN 0 AND 1000000 AND kill_gold BETWEEN 0 AND 1000000 AND
        objective_gold BETWEEN 0 AND 1000000 AND win_gold BETWEEN 0 AND 1000000 AND
        base_gp BETWEEN 0 AND 1000000 AND kill_gp BETWEEN 0 AND 1000000 AND
        objective_gp BETWEEN 0 AND 1000000 AND win_gp BETWEEN 0 AND 1000000),
    CONSTRAINT match_reward_formula_caps CHECK (
        kill_cap BETWEEN 1 AND 10000 AND objective_cap BETWEEN 1 AND 10000)
);

CREATE TABLE IF NOT EXISTS reward_item_bonuses (
    item_id      integer     PRIMARY KEY CHECK (item_id BETWEEN 1 AND 65535),
    gold_percent integer     NOT NULL DEFAULT 0,
    gp_percent   integer     NOT NULL DEFAULT 0,
    bonus_group  text        NOT NULL,
    enabled      boolean     NOT NULL DEFAULT true,
    note         text        NOT NULL DEFAULT '',
    updated_at   timestamptz NOT NULL DEFAULT now(),
    -- 'burning' is deliberately absent. That bonus is not an item: it comes
    -- from the channel's f3/f4 columns through channelBurningBonus and is
    -- already operator-tunable through the channels table. A row here could
    -- never produce it.
    --
    -- The groups are not interchangeable. Boosters from DIFFERENT items stack;
    -- every other group contributes only the single highest percentage it can
    -- find. That logic stays in calculateMatchReward -- this column only says
    -- which group a row belongs to, so moving an item between groups changes
    -- stacking behaviour without looking like it does.
    CONSTRAINT reward_item_bonuses_group CHECK (
        bonus_group IN ('booster', 'power_user', 'backpack', 'character')),
    CONSTRAINT reward_item_bonuses_percent CHECK (
        gold_percent BETWEEN 0 AND 1000 AND gp_percent BETWEEN 0 AND 1000)
);

-- Per-row WHERE NOT EXISTS rather than ON CONFLICT DO NOTHING: this file is
-- replayed on every boot, and DO NOTHING would resurrect a scope an operator
-- deleted last week.
INSERT INTO match_reward_formula
    (scope, base_gold, kill_gold, objective_gold, win_gold,
            base_gp,   kill_gp,   objective_gp,   win_gp)
SELECT 'match', 50, 10, 25, 50, 100, 20, 50, 100
 WHERE NOT EXISTS (SELECT 1 FROM match_reward_formula WHERE scope = 'match');

INSERT INTO match_reward_formula
    (scope, base_gold, kill_gold, objective_gold, win_gold,
            base_gp,   kill_gp,   objective_gp,   win_gp)
SELECT 'round', 10, 10, 25, 10, 20, 20, 50, 20
 WHERE NOT EXISTS (SELECT 1 FROM match_reward_formula WHERE scope = 'round');

-- Table-empty guard, the reasoning 092_chat_filter.sql spells out: a row the
-- operator deleted must stay deleted across the next replay.
INSERT INTO reward_item_bonuses (item_id, gold_percent, gp_percent, bonus_group)
SELECT * FROM (VALUES
    (10001, 0, 30, 'booster'),
    (10002, 30, 0, 'booster'),
    (10003, 30, 30, 'booster'),
    (10015, 0, 60, 'booster'),
    (10025, 100, 100, 'booster'),
    (10027, 50, 50, 'power_user'),
    (10029, 50, 50, 'power_user'),
    (13001, 0, 10, 'backpack'),
    (13002, 0, 10, 'backpack'),
    (13003, 0, 15, 'backpack'),
    (13004, 0, 15, 'backpack'),
    (13005, 0, 15, 'backpack'),
    (13006, 0, 20, 'backpack'),
    (13007, 0, 3, 'backpack'),
    (13008, 0, 5, 'backpack'),
    (13009, 0, 20, 'backpack'),
    (14005, 30, 30, 'booster'),
    (30001, 30, 0, 'character'),
    (30002, 0, 30, 'character'),
    (30003, 30, 0, 'character'),
    (30004, 0, 30, 'character'),
    (30007, 30, 0, 'character'),
    (30008, 0, 30, 'character'),
    (30009, 30, 0, 'character'),
    (30010, 0, 30, 'character'),
    (30011, 30, 30, 'character'),
    (30012, 30, 30, 'character'),
    (30013, 30, 30, 'character'),
    (30014, 30, 30, 'character'),
    (30015, 30, 0, 'character'),
    (30016, 0, 30, 'character'),
    (30017, 30, 0, 'character'),
    (30018, 0, 30, 'character'),
    (30019, 40, 0, 'character'),
    (30020, 40, 0, 'character'),
    (30021, 40, 0, 'character'),
    (30022, 40, 0, 'character'),
    (30023, 30, 30, 'character'),
    (30024, 30, 30, 'character'),
    (30025, 30, 30, 'character'),
    (30026, 30, 30, 'character'),
    (30027, 0, 30, 'character'),
    (30028, 30, 0, 'character'),
    (30029, 0, 30, 'character'),
    (30030, 30, 0, 'character'),
    (30031, 40, 0, 'character'),
    (30032, 0, 40, 'character'),
    (30033, 40, 0, 'character'),
    (30034, 0, 40, 'character'),
    (30035, 40, 0, 'character'),
    (30036, 0, 40, 'character'),
    (30037, 40, 0, 'character'),
    (30038, 0, 40, 'character'),
    (30039, 40, 0, 'character'),
    (30040, 0, 40, 'character'),
    (30041, 40, 0, 'character'),
    (30042, 0, 40, 'character'),
    (30043, 0, 40, 'character'),
    (30044, 0, 40, 'character'),
    (30045, 0, 40, 'character'),
    (30046, 0, 40, 'character'),
    (30047, 0, 40, 'character'),
    (30048, 30, 30, 'character'),
    (30049, 30, 30, 'character'),
    (30050, 30, 30, 'character'),
    (30051, 30, 30, 'character'),
    (30052, 30, 30, 'character'),
    (30053, 0, 40, 'character'),
    (30054, 40, 0, 'character'),
    (30055, 0, 40, 'character'),
    (30056, 40, 0, 'character'),
    (30057, 0, 40, 'character'),
    (30058, 40, 0, 'character'),
    (30059, 0, 40, 'character'),
    (30060, 40, 0, 'character'),
    (30061, 0, 40, 'character'),
    (30062, 40, 0, 'character'),
    (30063, 0, 40, 'character'),
    (30064, 40, 0, 'character'),
    (30065, 0, 40, 'character'),
    (30066, 40, 0, 'character'),
    (30067, 0, 40, 'character'),
    (30068, 40, 0, 'character'),
    (30069, 30, 30, 'character'),
    (30070, 30, 30, 'character'),
    (30071, 30, 30, 'character'),
    (30072, 30, 30, 'character'),
    (30073, 40, 0, 'character'),
    (30074, 0, 40, 'character'),
    (30075, 40, 0, 'character'),
    (30076, 0, 40, 'character'),
    (30077, 40, 0, 'character'),
    (30078, 40, 0, 'character'),
    (30079, 40, 0, 'character'),
    (30080, 40, 0, 'character')
) AS seed(item_id, gold_percent, gp_percent, bonus_group)
WHERE NOT EXISTS (SELECT 1 FROM reward_item_bonuses);

COMMENT ON TABLE match_reward_formula IS
    'Per-scope match payout formula. Read by every game process on a '
    'thirty-second poll; the built-in Go defaults stand if it is empty.';
COMMENT ON TABLE reward_item_bonuses IS
    'Percentage bonuses an equipped or owned item adds to a match payout.';
