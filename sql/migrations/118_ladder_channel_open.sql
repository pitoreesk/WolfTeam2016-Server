-- Open the Ladder channel once (2026-09-25).
--
-- 030 creates the Ladder row closed and disabled, and store.Channels only
-- lists enabled rows, so the broker never offered it. compose.yaml now runs a
-- ladder game process on LADDER_GAME_PORT (40711) with the 2013 room-search
-- model (FINDUSER_START 0x1B07 -> room list 0x1B08, option list 0x1B16).
--
-- It runs once, like the 030 fix it undoes: an operator who closes the
-- channel in the panel afterwards keeps it closed across restarts.
CREATE TABLE IF NOT EXISTS applied_fixes (name text PRIMARY KEY);

DO $ladder118$
BEGIN
    IF EXISTS (SELECT 1 FROM applied_fixes WHERE name = '118_ladder_channel_open') THEN
        RETURN;
    END IF;

    UPDATE channels
    SET is_open = true, enabled = true
    WHERE channel_type = 3 AND port = 40711;

    INSERT INTO applied_fixes (name) VALUES ('118_ladder_channel_open');
END $ladder118$;
