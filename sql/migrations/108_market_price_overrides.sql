-- Per-item market overrides, so a price edit is a SQL row instead of a rebuild.
--
-- shopdata.dat stays the base and the identity: item id, detailed category,
-- store family and pricing mode are read from it and nothing here can move
-- them. This table carries only the fields the panel already proved safe to
-- patch -- the eight price/value arrays, the listed flag and the promotion
-- code -- and every column is nullable, because a NULL column means "keep
-- whatever the DAT record says". A row that exists for an item overrides only
-- the columns it fills; deleting the row returns the item to the DAT entirely.
--
-- family and pricing_mode are deliberately NOT here. pricing_mode is not price
-- data, it is product semantics: through isPieceMode it decides whether a
-- purchase grants days or a stack, and whether an inventory record is labelled
-- as a duration or a count. A live UPDATE would reclassify rows players already
-- own. Moving a product between stores is a rare, deliberate act and can keep
-- paying the rebuild.
--
-- This has to run after 080_market_catalog_revision.sql, which defines
-- market_catalog_changed(). The trigger is installed here, beside the table,
-- rather than by adding a name to 080's FOREACH array: 080 runs before this
-- file on every boot, so on a fresh database that array would name a table
-- that does not exist yet. It would fail the first time and then succeed on
-- the second boot, because the runner has no ledger and replays everything --
-- a fresh-install-only failure that heals on retry is the worst shape an error
-- can take. 102 established this pattern for forge_recipes; follow it.
--
-- Nothing is seeded. An empty table means "the DAT is the truth", which is a
-- zero-behaviour-change deploy, and CREATE TABLE fires no trigger -- so the
-- revision arithmetic 102's header pins (a fresh database settling at
-- revision 12, loaded_revision 2) is unaffected.

-- --------------------------------------------------------------------------
-- Slot shape

-- market_override_slots validates one price/value array: one-based, exactly
-- the number of slots that DAT field holds, no NULL elements, and every entry
-- inside UInt32 because that is what the 0x143F price record carries.
--
-- It is a function rather than an inline CHECK because the same four
-- conditions apply to all eight columns, and a divergence between them would
-- be invisible.
CREATE OR REPLACE FUNCTION market_override_slots(value bigint[], slots integer)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path = pg_catalog, public AS $$
    SELECT value IS NULL OR (
        array_ndims(value) = 1
        AND array_lower(value, 1) = 1
        AND array_length(value, 1) = slots
        AND array_position(value, NULL) IS NULL
        AND (SELECT bool_and(slot BETWEEN 0 AND 4294967295) FROM unnest(value) AS slot)
    )
$$;

-- --------------------------------------------------------------------------
-- The table

CREATE TABLE IF NOT EXISTS market_price_overrides (
    item_id           integer PRIMARY KEY CHECK (item_id BETWEEN 1 AND 65535),
    listed            smallint CHECK (listed IN (0, 1)),
    promotion_code    integer CHECK (promotion_code BETWEEN 0 AND 14),
    gold_prices       bigint[] CHECK (market_override_slots(gold_prices, 6)),
    cash_prices       bigint[] CHECK (market_override_slots(cash_prices, 6)),
    wc_prices         bigint[] CHECK (market_override_slots(wc_prices, 6)),
    rewards           bigint[] CHECK (market_override_slots(rewards, 6)),
    piece_values      bigint[] CHECK (market_override_slots(piece_values, 4)),
    value_cash_prices bigint[] CHECK (market_override_slots(value_cash_prices, 4)),
    wc_values         bigint[] CHECK (market_override_slots(wc_values, 4)),
    value_wc_prices   bigint[] CHECK (market_override_slots(value_wc_prices, 4)),
    updated_at        timestamptz NOT NULL DEFAULT now(),
    updated_by        text,
    -- A row with nothing in it overrides nothing and would only confuse the
    -- operator reading the table back.
    CONSTRAINT market_price_overrides_not_empty CHECK (num_nonnulls(
        listed, promotion_code, gold_prices, cash_prices, wc_prices, rewards,
        piece_values, value_cash_prices, wc_values, value_wc_prices) > 0)
);

COMMENT ON TABLE market_price_overrides IS
    'Per-item overlay on shopdata.dat. A NULL column keeps the DAT value; '
    'deleting the row returns the item to the DAT. The game server applies '
    'this at startup and again on every wt_market_catalog notification, so a '
    'change here is live without a rebuild or a restart.';

-- The DAT field each array patches, by record offset and slot count. These
-- names match internal/marketdata/catalog.go's edit allowlist, except that its
-- "values" is spelled piece_values here: "values" is a reserved word, and an
-- operator writing SQL by hand should not have to quote a column.
COMMENT ON COLUMN market_price_overrides.gold_prices       IS 'shopdata +65, 6 slots, gold ladder prices';
COMMENT ON COLUMN market_price_overrides.cash_prices       IS 'shopdata +90, 6 slots, AP/cash ladder prices';
COMMENT ON COLUMN market_price_overrides.wc_prices         IS 'shopdata +234, 6 slots, WolfCoin ladder prices';
COMMENT ON COLUMN market_price_overrides.rewards           IS 'shopdata +290, 6 slots, WolfCoin reward per ladder slot';
COMMENT ON COLUMN market_price_overrides.piece_values      IS 'shopdata +162, 4 slots, explicit piece counts (marketdata calls this "values")';
COMMENT ON COLUMN market_price_overrides.value_cash_prices IS 'shopdata +178, 4 slots, AP price per piece count';
COMMENT ON COLUMN market_price_overrides.wc_values         IS 'shopdata +258, 4 slots, WolfCoin piece counts';
COMMENT ON COLUMN market_price_overrides.value_wc_prices   IS 'shopdata +274, 4 slots, WolfCoin price per piece count';
COMMENT ON COLUMN market_price_overrides.listed            IS 'shopdata +9, the DAT listing flag';
COMMENT ON COLUMN market_price_overrides.promotion_code    IS 'shopdata +29, 0..14, selects the Firsat sub-tab';

DROP TRIGGER IF EXISTS market_catalog_revision ON market_price_overrides;
CREATE TRIGGER market_catalog_revision
AFTER INSERT OR UPDATE OR DELETE ON market_price_overrides
FOR EACH ROW EXECUTE FUNCTION market_catalog_changed();

-- --------------------------------------------------------------------------
-- Notification

-- market_catalog_changed() gains a notification so a running server learns
-- about a catalog write instead of waiting for its next start. One function,
-- so all seventeen catalog tables are covered at once -- which is also how
-- market_catalog_visibility stops needing a restart to take effect.
--
-- The payload is the new revision, so a listener can skip a notification that
-- is not newer than the one it already serves. Postgres delivers these at
-- commit, and a bulk apply can commit a thousand rows at once, so a listener
-- must coalesce rather than rebuild its catalog a thousand times.
--
-- Everything above the notify is byte-identical to 080's definition. Keep it
-- that way: 080 reinstalls the original on every boot and this replaces it
-- again, so the two must differ only by the notification.
CREATE OR REPLACE FUNCTION market_catalog_changed() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, public AS $$
DECLARE
    next_revision bigint;
BEGIN
    IF TG_OP = 'UPDATE' AND
       (to_jsonb(OLD) - ARRAY['updated_at', 'sold_count']) IS NOT DISTINCT FROM
       (to_jsonb(NEW) - ARRAY['updated_at', 'sold_count']) THEN
        RETURN NEW;
    END IF;
    UPDATE market_catalog_state SET revision = revision + 1, updated_at = now()
    WHERE singleton
    RETURNING revision INTO next_revision;
    PERFORM pg_notify('wt_market_catalog', next_revision::text);
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
END $$;

-- --------------------------------------------------------------------------
-- What each process is actually serving

-- market_catalog_state.loaded_revision answers "which catalog did a process
-- parse at startup", which stops being the interesting question once a catalog
-- can be refreshed without a restart. This answers the one that replaces it:
-- which revision is each running process serving right now.
--
-- Two processes serve -- game and pride are two instances of the same binary --
-- so a single column would lose one of them. The panel reads this to tell an
-- operator "game: 47, pride: 47" instead of guessing from a restart banner.
--
-- This table deliberately carries NO market_catalog_revision trigger and is
-- deliberately absent from the panel's editable table list. It is runtime
-- telemetry a server writes about itself, in the same category as loaded_at.
-- Giving it the trigger would be a loop: a write bumps the revision, the bump
-- notifies, the notification refreshes, the refresh writes here again.
CREATE TABLE IF NOT EXISTS market_catalog_serving (
    instance text PRIMARY KEY,
    revision bigint NOT NULL,
    seen_at  timestamptz NOT NULL DEFAULT now()
);

COMMENT ON TABLE market_catalog_serving IS
    'One row per running server process: the catalog revision it is serving '
    'right now. Written by the process itself after a successful swap. No '
    'revision trigger - see 108_market_price_overrides.sql.';
