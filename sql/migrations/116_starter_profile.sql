-- What a new account starts with, as settings rather than as constants.
--
-- The starter profile was compiled in: five constants in postgres_accounts.go
-- and a twenty-two entry item list written out in Go, so changing the opening
-- balance or handing new players a different weapon meant an edit, a build and
-- a deploy. It is a live setting now, and the panel edits it.
--
-- The seed is today's shipped values, exactly. Applying this migration changes
-- nothing about the account created after it: that is the point, and it is what
-- makes the change safe to deploy without first deciding what the new starter
-- loadout should be.
--
-- Two things stay in code and the panel page says so. The power and weapon slot
-- entitlements (power_slots 1-10, weapon_slot_extensions 0-3) are unlocks
-- rather than items, and the 10050-10064 rows below are their inventory halves
-- - a fully provisioned account carries both. And the death allowance that
-- comes with the Power User pack is server state armed at registration.

CREATE TABLE IF NOT EXISTS starter_profile (
    singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
    level smallint NOT NULL CHECK (level BETWEEN 0 AND 255),
    gold integer NOT NULL CHECK (gold >= 0),
    wc integer NOT NULL CHECK (wc >= 0),
    cash integer NOT NULL CHECK (cash >= 0),
    character_slot_capacity smallint NOT NULL CHECK (character_slot_capacity BETWEEN 1 AND 30),
    red_char_id integer NOT NULL CHECK (red_char_id BETWEEN 1 AND 65535),
    blue_char_id integer NOT NULL CHECK (blue_char_id BETWEEN 1 AND 65535),
    updated_at timestamptz NOT NULL DEFAULT now(),
    updated_by varchar(64) NOT NULL DEFAULT ''
);

-- Class serials are reversed: 61 is Recruit. Thirty is the character-slot
-- ceiling CShell itself clamps to, so expansion vouchers become no-ops rather
-- than errors. 30006 is the red character and 30005 the blue one.
INSERT INTO starter_profile
    (singleton, level, gold, wc, cash, character_slot_capacity, red_char_id, blue_char_id)
VALUES (true, 61, 100000, 100000, 10000, 30, 30006, 30005)
ON CONFLICT (singleton) DO NOTHING;

CREATE TABLE IF NOT EXISTS starter_items (
    item_id integer NOT NULL CHECK (item_id BETWEEN 1 AND 65535),
    type smallint NOT NULL DEFAULT 0 CHECK (type IN (0, 1)),
    position integer NOT NULL DEFAULT 0,
    PRIMARY KEY (item_id, type)
);

-- The shipped list, in the order it was written in Go. Type 1 is a character;
-- everything else is type 0. All of it is granted permanent.
INSERT INTO starter_items (item_id, type, position) VALUES
    (1001, 0, 0), (2001, 0, 1), (3001, 0, 2), (9001, 0, 3),
    (30005, 1, 4), (30006, 1, 5),
    (10050, 0, 6), (10051, 0, 7), (10052, 0, 8), (10053, 0, 9), (10054, 0, 10),
    (10055, 0, 11), (10056, 0, 12), (10057, 0, 13), (10058, 0, 14), (10059, 0, 15),
    (10061, 0, 16), (10062, 0, 17), (10063, 0, 18), (10064, 0, 19),
    (10092, 0, 20), (10027, 0, 21)
ON CONFLICT (item_id, type) DO NOTHING;

COMMENT ON TABLE starter_profile IS
    'One row: the level, balances, slot ceiling and default characters a new account is created with.';
COMMENT ON TABLE starter_items IS
    'The inventory a new account is created with, all permanent. Type 1 is a character.';
