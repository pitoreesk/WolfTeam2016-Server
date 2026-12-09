-- What is allowed to connect: device and address bans, and web registration.
--
-- Two subsystems that share a purpose and no tables. 091 carries the HWID
-- and IP ban lists plus launch_tickets; 105 carries the one-time browser
-- registration ceremonies the launcher opens.
--
-- 091 was one of two files numbered 091. The other one repaired stray timed
-- inventory rows and is now in 020_inventory_gifts_and_items.sql.
--
-- Merged from: 091_device_and_address_bans.sql, 105_registration_challenges.sql

-- --------------------------------------------------------------------------
-- from 091_device_and_address_bans.sql -- the first of the two 091 files

-- Banning the machine and the address, not just the account.
--
-- The game has no anti-cheat and chat has no filter, so moderation is after the
-- fact: someone swears or cheats, and they get banned. Account bans already
-- work, but an account costs nothing to make - the same person is back in a
-- minute under a new name. What does not change in that minute is the computer
-- they are sitting at and, usually, the address they come from.
--
-- The honest limits, written down here because they decide how much to trust
-- any of it:
--
--   * A hardware id comes from the launcher, which runs on the player's own
--     machine. Someone who patches it can send whatever they like. This stops
--     the player who makes a new account; it does not stop the one who
--     reverse-engineers the launcher.
--   * An address is shared. Turkish home connections are behind CGNAT often
--     enough that a /32 ban can catch a stranger, which is why the ban is a
--     network and the operator chooses how wide.
--   * Neither is a substitute for banning the account, and both are recorded
--     whether or not anybody is banned - the value is as much in seeing which
--     accounts share a machine as in refusing one.

-- ---------------------------------------------------------------------------
-- What we have seen. These two are a log, not a policy: they fill up for every
-- player and are what an operator reads to decide who the alt accounts are.

CREATE TABLE IF NOT EXISTS account_devices (
    user_id    integer NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    -- A SHA-256 hex digest computed on the client from machine identifiers.
    -- The raw values never leave the machine and are not recoverable from
    -- this, which is the point: it has to be comparable, not readable.
    hwid       text NOT NULL CHECK (hwid ~ '^[0-9a-f]{64}$'),
    first_seen timestamptz NOT NULL DEFAULT now(),
    last_seen  timestamptz NOT NULL DEFAULT now(),
    logins     integer NOT NULL DEFAULT 1,
    PRIMARY KEY (user_id, hwid)
);

-- The reverse lookup is the interesting one: given a machine, which accounts
-- have signed in from it.
CREATE INDEX IF NOT EXISTS account_devices_hwid_idx ON account_devices (hwid);
CREATE INDEX IF NOT EXISTS account_devices_seen_idx ON account_devices (last_seen DESC);

CREATE TABLE IF NOT EXISTS account_addresses (
    user_id    integer NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    address    inet NOT NULL,
    first_seen timestamptz NOT NULL DEFAULT now(),
    last_seen  timestamptz NOT NULL DEFAULT now(),
    logins     integer NOT NULL DEFAULT 1,
    PRIMARY KEY (user_id, address)
);

CREATE INDEX IF NOT EXISTS account_addresses_addr_idx ON account_addresses (address);
CREATE INDEX IF NOT EXISTS account_addresses_seen_idx ON account_addresses (last_seen DESC);

-- ---------------------------------------------------------------------------
-- The policy.

CREATE TABLE IF NOT EXISTS hwid_bans (
    hwid       text PRIMARY KEY CHECK (hwid ~ '^[0-9a-f]{64}$'),
    reason     text NOT NULL DEFAULT '',
    created_by text NOT NULL DEFAULT '',
    created_at timestamptz NOT NULL DEFAULT now(),
    -- NULL means permanent. An expired row is left in place rather than
    -- deleted so the history of what was done survives.
    expires_at timestamptz
);

-- A network rather than an address, because the useful ban is often a /24 and
-- because inet <<= cidr does the containment test in the index.
CREATE TABLE IF NOT EXISTS ip_bans (
    network    cidr PRIMARY KEY,
    reason     text NOT NULL DEFAULT '',
    created_by text NOT NULL DEFAULT '',
    created_at timestamptz NOT NULL DEFAULT now(),
    expires_at timestamptz
);

COMMENT ON TABLE ip_bans IS
    'Banned networks. A /32 is one address; widen it deliberately, because a '
    'Turkish home connection behind CGNAT can put strangers on the same /24.';

-- ---------------------------------------------------------------------------
-- Launch tickets: what makes a hardware ban mean anything.
--
-- The game client can be started straight from the command line with a
-- username and a hex password, and it never sends a hardware id - so a ban
-- that only lives in the launcher is one shortcut away from useless. The
-- launcher writes a ticket here when it signs in; the game server can be told
-- to refuse a login that has no live ticket.
--
-- One row per account: signing in again replaces it, and an expired row is
-- harmless. This is deliberately not a session table - it says "this account
-- passed the launcher a moment ago", nothing else.
CREATE TABLE IF NOT EXISTS launch_tickets (
    user_id    integer PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    hwid       text NOT NULL DEFAULT '',
    address    inet,
    issued_at  timestamptz NOT NULL DEFAULT now(),
    expires_at timestamptz NOT NULL
);

CREATE INDEX IF NOT EXISTS launch_tickets_expiry_idx ON launch_tickets (expires_at);

-- --------------------------------------------------------------------------
-- from 105_registration_challenges.sql

-- One-time, launcher-originated browser registration ceremonies. Credentials
-- are deliberately absent: a password exists only in the HTTPS request and in
-- the serializable users transaction that stores its bcrypt hash.
CREATE TABLE IF NOT EXISTS registration_challenges (
    id              uuid PRIMARY KEY,
    poll_token_hash bytea NOT NULL CHECK (octet_length(poll_token_hash) = 32),
    hwid            text NOT NULL CHECK (hwid ~ '^[0-9a-f]{64}$'),
    address         inet NOT NULL,
    state           text NOT NULL DEFAULT 'pending'
                    CHECK (state IN ('pending', 'created')),
    user_id         integer REFERENCES users(id) ON DELETE SET NULL,
    created_at      timestamptz NOT NULL DEFAULT now(),
    expires_at      timestamptz NOT NULL,
    consumed_at     timestamptz,
    CHECK ((state = 'pending' AND user_id IS NULL AND consumed_at IS NULL) OR
           (state = 'created' AND user_id IS NOT NULL AND consumed_at IS NOT NULL))
);

CREATE INDEX IF NOT EXISTS registration_challenges_pending_ip_idx
    ON registration_challenges (address, expires_at) WHERE state = 'pending';
CREATE INDEX IF NOT EXISTS registration_challenges_pending_hwid_idx
    ON registration_challenges (hwid, expires_at) WHERE state = 'pending';
CREATE INDEX IF NOT EXISTS registration_challenges_expiry_idx
    ON registration_challenges (expires_at);
