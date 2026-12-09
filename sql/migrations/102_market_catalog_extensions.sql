-- Everything that extends the market catalog after 080 installs its trigger.
--
-- All three of these have to run after 080_market_catalog_revision.sql, and
-- in this order:
--
--   102  puts the revision trigger on forge_recipes, the sixteenth catalog
--        table; it calls market_catalog_changed(), defined in 080
--   103  adds loaded_revision / loaded_file_fingerprint / loaded_at to
--        market_catalog_state and backfills them from revision
--   104  hides ten uncatalogued characters, and repairs 12-digit expiries
--
-- 104 has to follow 103: 103 copies revision into loaded_revision, and each
-- of 104's ten inserts fires the revision trigger. On a fresh database the
-- pair settles at revision 12, loaded_revision 2. A different pair of
-- numbers means a catalog write has moved across the 080 boundary.
--
-- 104's second block, the expiry repair, is deliberately unguarded: its
-- predicate matches nothing once a row is repaired, so replaying it is how
-- a row that arrives later still gets fixed.
--
-- Merged from: 102_market_forge_config.sql, 103_market_runtime_catalog_state.sql, 104_uncatalogued_characters_and_short_expiry.sql

-- --------------------------------------------------------------------------
-- from 102_market_forge_config.sql -- needs market_catalog_changed() from 080

-- Item Forge recipes are market catalog configuration. The panel now stages
-- them through the same revisioned draft/apply transaction as the other shop
-- sources, so direct SQL changes must invalidate an outstanding draft too.
DROP TRIGGER IF EXISTS market_catalog_revision ON forge_recipes;
CREATE TRIGGER market_catalog_revision
AFTER INSERT OR UPDATE OR DELETE ON forge_recipes
FOR EACH ROW EXECUTE FUNCTION market_catalog_changed();

-- --------------------------------------------------------------------------
-- from 103_market_runtime_catalog_state.sql

-- Distinguish the catalog committed by the panel from the one a live game
-- process actually parsed. The apply transaction advances revision and the
-- desired fingerprint; only game startup advances these loaded markers.
ALTER TABLE market_catalog_state
    ADD COLUMN IF NOT EXISTS loaded_revision bigint NOT NULL DEFAULT 2,
    ADD COLUMN IF NOT EXISTS loaded_file_fingerprint text NOT NULL DEFAULT '',
    ADD COLUMN IF NOT EXISTS loaded_at timestamptz;

UPDATE market_catalog_state
SET loaded_revision = revision,
    loaded_file_fingerprint = file_fingerprint,
    loaded_at = COALESCE(loaded_at, updated_at)
WHERE singleton AND loaded_at IS NULL;

ALTER TABLE market_catalog_state
    DROP CONSTRAINT IF EXISTS market_catalog_state_loaded_revision_check;
ALTER TABLE market_catalog_state
    ADD CONSTRAINT market_catalog_state_loaded_revision_check CHECK (loaded_revision > 1);

-- --------------------------------------------------------------------------
-- from 104_uncatalogued_characters_and_short_expiry.sql -- must follow 103

-- Two repairs the inventory work of 2026-09-09 turned up.

-- 1. Ten characters are on sale that the game cannot render.
--
-- shopdata.dat sells 237 characters, 30001..30237. The client's own
-- Root/wt_attributes/characterdata.dat defines 227 of them, and
-- internal/game/character_factions.go is an exact copy of that file - same 227
-- ids, same factions, no mismatches. Missing from BOTH: the ids below.
--
-- characterHasFaction answers false for an unknown id whichever faction is
-- asked, so such a character can never satisfy validCharacterPair and
-- resolveCharacter always falls back to 30005/30006. A player who bought one
-- would own it, see it in the inventory, occupy a selector slot with it, and
-- still walk into every match as the default character.
--
-- Nobody owns one today (measured 2026-09-09), so taking them off sale costs
-- nothing and closes the trap. This is not a server-side omission that can be
-- fixed by extending the Go table: the faction has to come from the client's
-- data file, and adding it there is a client update.
--
-- market_catalog_visibility is the panel's own "remove from sale" switch, and
-- its market_catalog_revision trigger republishes the catalog without a restart.
CREATE TABLE IF NOT EXISTS applied_fixes (name text PRIMARY KEY);

DO $m104_1$
DECLARE
    hidden_count integer;
BEGIN
    -- Guarded because migrations replay on every boot. Without this an operator
    -- who deliberately re-enables one of these in the panel would find it
    -- disabled again at the next restart, with nothing to explain why.
    IF EXISTS (SELECT 1 FROM applied_fixes WHERE name = '104_uncatalogued_characters') THEN
        RETURN;
    END IF;
    INSERT INTO applied_fixes (name) VALUES ('104_uncatalogued_characters');

    INSERT INTO market_catalog_visibility (item_id, enabled)
    SELECT id, false
    FROM unnest(ARRAY[30190, 30191, 30220, 30221, 30230, 30231, 30232, 30233, 30234, 30235]) AS id
    ON CONFLICT (item_id) DO UPDATE SET enabled = false, updated_at = now();
    GET DIAGNOSTICS hidden_count = ROW_COUNT;

    RAISE NOTICE 'envanter: % karakter satistan kaldirildi', hidden_count;
END
$m104_1$;

-- 2. Inventory rows carrying a twelve-character expiry.
--
-- The admin panel formatted grants as YYYYMMDDHHMM where every game-side reader
-- wants YYYYMMDDHHMMSS. expiryStampFrom maps anything that is not exactly
-- fourteen digits to the unlimited marker, so these rows were being served to
-- players as permanent items. parseTimedInventoryExpiry fails on them too, which
-- kept them out of both the timed-extend scan and the permanent stack - so every
-- later grant of the same item added yet another row.
--
-- The seconds are the only thing missing, so they are recoverable: append '00'.
-- The panel now writes the full layout and routes through the store's grant path
-- (cmd/wtpanel/main.go), so no new ones should appear.
--
-- Deliberately NOT behind the applied_fixes guard above. The predicate matches
-- nothing once the rows are repaired, so replaying it is free, and leaving it
-- unguarded means a row that somehow arrives later is still repaired rather than
-- silently served as permanent.
DO $m104_2$
DECLARE
    repaired_count integer;
BEGIN
    UPDATE inventory
    SET expiry = expiry || '00'
    WHERE expiry ~ '^[0-9]{12}$';
    GET DIAGNOSTICS repaired_count = ROW_COUNT;
    IF repaired_count > 0 THEN
        RAISE NOTICE 'envanter: % kisa tarihli satir onarildi', repaired_count;
    END IF;
END
$m104_2$;
