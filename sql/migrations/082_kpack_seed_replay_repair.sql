-- Older migration 054 replayed ON CONFLICT DO NOTHING inserts on every Compose
-- start. After migration 071 shortened six K-Packages, that replay filled the
-- now-intentional gaps with 27 obsolete legacy components. Repair only the
-- exact known hybrid fingerprint; any other catalogue belongs to the operator
-- and is left untouched.
BEGIN;

CREATE TABLE IF NOT EXISTS applied_fixes (name text PRIMARY KEY);

DO $$
DECLARE
    component_count integer;
    component_fingerprint text;
    removed integer;
BEGIN
    IF EXISTS (SELECT 1 FROM applied_fixes WHERE name = '082_kpack_seed_replay_repair') THEN
        RETURN;
    END IF;

    SELECT count(*),
           md5(COALESCE(string_agg(
               format('%s:%s:%s:%s:%s', product_item_id, position, item_id, days, quantity),
               ',' ORDER BY product_item_id, position), ''))
      INTO component_count, component_fingerprint
      FROM wpack_product_components
     WHERE product_item_id IN (14901, 14902, 14903, 14904, 14906, 14907);

    IF component_count = 67
       AND component_fingerprint = '3094a445338a028ad2412f4f4657f3c4' THEN
        DELETE FROM wpack_product_components
         WHERE (product_item_id = 14901 AND position >= 5)
            OR (product_item_id = 14903 AND position >= 6)
            OR (product_item_id = 14904 AND position >= 5)
            OR (product_item_id = 14906 AND position >= 7)
            OR (product_item_id = 14907 AND position >= 10);
        GET DIAGNOSTICS removed = ROW_COUNT;
        IF removed <> 27 THEN
            RAISE EXCEPTION 'K-Package replay repair removed % rows, expected 27', removed;
        END IF;

        SELECT count(*),
               md5(COALESCE(string_agg(
                   format('%s:%s:%s:%s:%s', product_item_id, position, item_id, days, quantity),
                   ',' ORDER BY product_item_id, position), ''))
          INTO component_count, component_fingerprint
          FROM wpack_product_components
         WHERE product_item_id IN (14901, 14902, 14903, 14904, 14906, 14907);
        IF component_count <> 40
           OR component_fingerprint <> '373cc9d60899c93c7d065950ba586985' THEN
            RAISE EXCEPTION 'K-Package replay repair postcondition failed';
        END IF;
        RAISE NOTICE 'Removed 27 obsolete migration-054 K-Package components';
    ELSE
        RAISE NOTICE 'K-Package replay hybrid fingerprint absent; existing catalogue preserved';
    END IF;

    INSERT INTO applied_fixes (name) VALUES ('082_kpack_seed_replay_repair');
END $$;

COMMIT;
