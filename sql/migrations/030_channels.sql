-- Channels: the typed channel column and the two typed rows.
--
-- channel_type has to exist before either INSERT can name it, so the three
-- always had to run in this order; they are now one file. Nothing between the
-- old 026 and 032 touched channels, so the move to 030 changes no ordering.
--
-- Merged from: 026_channel_type.sql, 031_ladder_channel.sql, 032_pride_channel.sql

-- --------------------------------------------------------------------------
-- from 026_channel_type.sql

ALTER TABLE channels
    ADD COLUMN IF NOT EXISTS channel_type smallint NOT NULL DEFAULT 0
        CHECK (channel_type BETWEEN 0 AND 4);

-- --------------------------------------------------------------------------
-- from 031_ladder_channel.sql

-- The client has a dedicated Pride Ladder channel category (channel type 3).
-- The default port is deliberately the same value used by compose.yaml. If
-- LADDER_GAME_PORT is changed, the database row and the compose variable must
-- be changed together; the client receives this endpoint from the broker and
-- does not require a hard-coded port.
INSERT INTO channels (name, port, is_open, enabled, channel_type, f1, f2, f3, f4)
SELECT 'Ladder', 40711, false, false, 3, 0, 10000, 0, 0
WHERE NOT EXISTS (
    SELECT 1
    FROM channels
    WHERE lower(name) = lower('Ladder')
       OR (channel_type = 3 AND enabled)
);

-- Guarded 2026-09-05. This closed the Ladder channel on every single start,
-- so an operator who opened it in the panel found it shut again after the next
-- restart. It is the initial state for a channel that has just been created,
-- not a standing rule.
CREATE TABLE IF NOT EXISTS applied_fixes (name text PRIMARY KEY);

DO $ladder031$
BEGIN
    IF EXISTS (SELECT 1 FROM applied_fixes WHERE name = '031_ladder_channel_closed') THEN
        RETURN;
    END IF;

    UPDATE channels
    SET is_open = false, enabled = false
    WHERE lower(name) = lower('Ladder') OR channel_type = 3;

    INSERT INTO applied_fixes (name) VALUES ('031_ladder_channel_closed');
END $ladder031$;

-- --------------------------------------------------------------------------
-- from 032_pride_channel.sql -- carried a UTF-8 BOM; stripped

-- The client has a dedicated Pride Battle channel category (channel type 2).
-- The default port is deliberately the same value used by compose.yaml. If
-- PRIDE_GAME_PORT is changed, the database row and the compose variable must
-- be changed together; the client receives this endpoint from the broker and
-- does not require a hard-coded port.
INSERT INTO channels (name, port, is_open, enabled, channel_type, f1, f2, f3, f4)
SELECT 'Pride Battle', 40715, true, true, 2, 0, 10000, 0, 0
WHERE NOT EXISTS (
    SELECT 1
    FROM channels
    WHERE lower(name) = lower('Pride Battle')
       OR (channel_type = 2 AND enabled)
);
