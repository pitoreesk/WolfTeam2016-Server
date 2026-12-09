-- Catalog configuration only. Never copy or rewind balances, inventory,
-- purchase counters, gifts, tickets or lucky-box progress during editor undo.
CREATE TABLE IF NOT EXISTS market_catalog_state (
    singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
    revision bigint NOT NULL DEFAULT 2 CHECK (revision > 1),
    file_fingerprint text NOT NULL DEFAULT '',
    updated_at timestamptz NOT NULL DEFAULT now()
);
INSERT INTO market_catalog_state (singleton) VALUES (true) ON CONFLICT DO NOTHING;

-- A DAT listing flag is not authoritative for cash products: CShell enables
-- them when applying 0x143F. Only explicit operator decisions are stored here;
-- an absent row retains the original behavior and does not hide the catalog.
CREATE TABLE IF NOT EXISTS market_catalog_visibility (
    item_id integer PRIMARY KEY CHECK (item_id BETWEEN 1 AND 65535),
    enabled boolean NOT NULL,
    updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE OR REPLACE FUNCTION market_catalog_changed() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, public AS $$
BEGIN
    IF TG_OP = 'UPDATE' AND
       (to_jsonb(OLD) - ARRAY['updated_at', 'sold_count']) IS NOT DISTINCT FROM
       (to_jsonb(NEW) - ARRAY['updated_at', 'sold_count']) THEN
        RETURN NEW;
    END IF;
    UPDATE market_catalog_state SET revision = revision + 1, updated_at = now()
    WHERE singleton;
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
END $$;

DO $$
DECLARE t text;
BEGIN
    FOREACH t IN ARRAY ARRAY[
        'market_catalog_visibility', 'wpack_products', 'wpack_product_components',
        'wpack_disabled_items', 'premium_shop_config', 'premium_shop_items',
        'premium_shop_item_prices', 'vip_lounge_events', 'vip_lounge_grades',
        'vip_lounge_rows', 'vip_lounge_row_items', 'vip_shop_items',
        'lucky_box_purchase_bonuses', 'lucky_box_open_bonuses', 'daily_shop'
    ] LOOP
        EXECUTE format('DROP TRIGGER IF EXISTS market_catalog_revision ON %I', t);
        EXECUTE format('CREATE TRIGGER market_catalog_revision AFTER INSERT OR UPDATE OR DELETE ON %I FOR EACH ROW EXECUTE FUNCTION market_catalog_changed()', t);
    END LOOP;
END $$;

-- Reuse the existing audit trail for application idempotency/recovery.
CREATE UNIQUE INDEX IF NOT EXISTS admin_audit_market_application_idx
ON admin_audit_log (action, target_id)
WHERE action IN ('wtmarket.apply', 'wtmarket.rollback');
