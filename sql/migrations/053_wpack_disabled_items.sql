-- 053_wpack_disabled_items.sql
--
-- CShell's bodyless 0x1482 request asks for a 0x1483 W-Pack catalog delta.
-- After the common result byte, sub_7070E310 reads a UInt8 removal count and
-- removes each following UInt16 item ID from the client's built-in catalog.
-- The table therefore stores global removals, not player inventory ownership.

CREATE TABLE IF NOT EXISTS wpack_disabled_items (
    item_id integer PRIMARY KEY CHECK (item_id BETWEEN 1 AND 65535),
    note text,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE OR REPLACE FUNCTION enforce_wpack_disabled_item_limit()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    -- Serialize direct-SQL inserts so two concurrent sessions cannot overflow
    -- the UInt8 count together. Existing IDs remain usable with ON CONFLICT.
    PERFORM pg_advisory_xact_lock(hashtext('wpack_disabled_items_limit'));
    IF EXISTS (SELECT 1 FROM wpack_disabled_items WHERE item_id = NEW.item_id) THEN
        RETURN NEW;
    END IF;
    IF (SELECT count(*) FROM wpack_disabled_items) >= 255 THEN
        RAISE EXCEPTION 'W-Pack disabled item limit (255) exceeded'
            USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS wpack_disabled_items_limit ON wpack_disabled_items;
CREATE TRIGGER wpack_disabled_items_limit
BEFORE INSERT ON wpack_disabled_items
FOR EACH ROW EXECUTE FUNCTION enforce_wpack_disabled_item_limit();
