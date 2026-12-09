-- How many people were online last night.
--
-- LiveState is an instantaneous snapshot and nothing ever kept it, so the
-- question was unanswerable: the panel's live page shows "now" and forgets.
-- This is the smallest thing that answers it.
--
-- Written by each game process about itself, not by the panel. The panel only
-- fetches a snapshot while somebody has the live page open, and its
-- introspection listener does not exist at all unless a token is configured --
-- a history that existed only for the minutes an operator was watching would
-- be worse than none. This is market_catalog_serving's "one row per instance,
-- written by the process itself" pattern with a time bucket added to the key.
--
-- The bucket is computed in SQL with date_trunc, so the game and the pride
-- process land in the same row even though their tickers are not aligned.
-- SUM(players) GROUP BY at is then a true concurrent count, and the instance
-- column still lets a chart break the two apart -- which matters, because a
-- process that is restarting leaves one row in its bucket, and a naive total
-- would read that as players having left.

CREATE TABLE IF NOT EXISTS server_population (
    at       timestamptz NOT NULL,
    instance text        NOT NULL,
    players  integer     NOT NULL,
    bots     integer     NOT NULL DEFAULT 0,
    rooms    integer     NOT NULL DEFAULT 0,
    in_rooms integer     NOT NULL DEFAULT 0,
    PRIMARY KEY (at, instance),
    CONSTRAINT server_population_counts CHECK (
        players >= 0 AND bots >= 0 AND rooms >= 0 AND in_rooms >= 0),
    CONSTRAINT server_population_instance CHECK (
        instance <> '' AND length(instance) <= 64)
);

CREATE INDEX IF NOT EXISTS server_population_at ON server_population (at DESC);

COMMENT ON TABLE server_population IS
    'One row per minute per running game process. Runtime telemetry a process '
    'writes about itself; carries no revision trigger and is not editable from '
    'the panel.';

-- No seed: an empty table means "nobody has sampled yet", which is the correct
-- state on a fresh database and becomes wrong within sixty seconds of a game
-- process starting.
--
-- Retention is pruned by the writer, in the same statement as the insert, so
-- there is no separate job to forget about and no state to keep. At steady
-- state that DELETE touches the two rows that have just aged out.
--
-- Deliberately NOT attached to market_catalog_changed(): this is runtime
-- telemetry, not catalog configuration, and a revision bump once a minute
-- would have every connected client re-fetching its price cache all day.
