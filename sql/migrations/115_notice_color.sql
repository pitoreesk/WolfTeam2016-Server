-- Server notices carry a colour.
--
-- Both surfaces already had the field on the wire and both were sending zero.
-- The channel line 0x130F has a UInt32 colour that Power User chat has always
-- used (misc_protocol.go writes powerUserColor into it); the private-ladder
-- notice writes a {UInt32 colour, UInt8, UInt8} style block after every one of
-- its five fields. Nothing chose a colour, so every server notice drew in the
-- client's default white, which is what the operator asked to change.
--
-- The value is ARGB, the same encoding the client uses for itself: WHUDPlayersID
-- paints an enemy's name 0xFFFF0000. 4294901760 is that number in decimal, and
-- it is the default here because red is what was asked for. A row may hold any
-- other value; the panel offers a short list and accepts a raw number.
--
-- Replay-safe: ADD COLUMN IF NOT EXISTS sets existing rows to the default once
-- and does nothing afterwards. There is deliberately no UPDATE - re-running one
-- would overwrite a colour an operator had deliberately changed, on every boot.

ALTER TABLE server_announcements
    ADD COLUMN IF NOT EXISTS color bigint NOT NULL DEFAULT 4294901760;

ALTER TABLE server_announcements
    DROP CONSTRAINT IF EXISTS server_announcements_color_u32;
ALTER TABLE server_announcements
    ADD CONSTRAINT server_announcements_color_u32
    CHECK (color BETWEEN 0 AND 4294967295);

ALTER TABLE private_ladder_notices
    ADD COLUMN IF NOT EXISTS color bigint NOT NULL DEFAULT 4294901760;

ALTER TABLE private_ladder_notices
    DROP CONSTRAINT IF EXISTS private_ladder_notices_color_u32;
ALTER TABLE private_ladder_notices
    ADD CONSTRAINT private_ladder_notices_color_u32
    CHECK (color BETWEEN 0 AND 4294967295);

COMMENT ON COLUMN server_announcements.color IS
    'ARGB the client draws this announcement in; 4294901760 is red.';
COMMENT ON COLUMN private_ladder_notices.color IS
    'ARGB for the ladder notice style blocks; 4294901760 is red.';
