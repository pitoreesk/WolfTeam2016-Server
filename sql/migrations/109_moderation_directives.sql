-- Two operator actions that have to reach a session already connected.
--
-- There is no control port from the panel into a game process. The
-- introspection listener is deliberately read-only, and opening a second way
-- in for the sake of ten seconds was rejected once already -- see the long
-- header on internal/game/moderation_sweep.go. So these travel the way a ban
-- travels: written here, read by runModerationSweep on its ten-second tick, in
-- both the game and the pride process.
--
-- A NOTIFY channel was the obvious alternative and does not work for the
-- silence half. Silence is state, not an event: a process that starts after
-- the announcement never hears it, and a deploy would quietly unsilence the
-- lobby. Once silence needs a row every process reads, the kick rides along in
-- the same query for free -- no second listener, no reconnect loop, no
-- coalescing. The cost is that a panel kick lands in up to ten seconds instead
-- of instantly, which is the latency this codebase already accepted for a ban,
-- and a ban is the more urgent of the two. The in-game /kick command is
-- unchanged and stays immediate.

CREATE TABLE IF NOT EXISTS applied_fixes (name text PRIMARY KEY);

-- The server-wide chat silence.
--
-- Until now this was Server.channelSilenced, a bool in one process's memory:
-- "/silence on" typed on the game server left the pride server talking, and a
-- restart turned it off. One row, read by everybody.
CREATE TABLE IF NOT EXISTS server_moderation_state (
    singleton  boolean     PRIMARY KEY DEFAULT true CHECK (singleton),
    silenced   boolean     NOT NULL DEFAULT false,
    changed_by text        NOT NULL DEFAULT '',
    changed_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT server_moderation_state_actor CHECK (length(changed_by) <= 127)
);

INSERT INTO server_moderation_state (singleton) VALUES (true) ON CONFLICT DO NOTHING;

COMMENT ON TABLE server_moderation_state IS
    'Singleton server-wide chat silence, polled by every game process. Also '
    'written by the in-game /silence command, so the two cannot disagree.';

-- Pending kicks.
--
-- A kick is not a ban and records none: nothing here touches users.banned or
-- writes an hwid_bans row. One row per account rather than a log, so pressing
-- the button twice is one kick.
CREATE SEQUENCE IF NOT EXISTS moderation_kicks_seq;

CREATE TABLE IF NOT EXISTS moderation_kicks (
    user_id    integer     PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    -- Monotonic, and the reason user_id cannot serve as the acknowledgement
    -- key. A process that drops a session acknowledges the order it acted on;
    -- without the sequence that acknowledgement would also delete a newer
    -- order issued while the disconnect was in flight.
    seq        bigint      NOT NULL DEFAULT nextval('moderation_kicks_seq'),
    reason     text        NOT NULL DEFAULT '',
    actor      text        NOT NULL DEFAULT '',
    issued_at  timestamptz NOT NULL DEFAULT now(),
    -- The whole answer to "a kick issued while they were offline must not kick
    -- their next session hours later". Sixty seconds covers six sweep ticks
    -- and a slow reconnect, and is short enough that the row is gone before
    -- the player could plausibly return for some other reason.
    expires_at timestamptz NOT NULL DEFAULT now() + interval '60 seconds',
    -- GMCommandAckPayload length-prefixes both fields with a single byte and
    -- refuses more than 127 UTF-16 units. This is the outer fence; the real
    -- check is in Go, where the operator is still on the page and can be told
    -- which field was too long. Declared inline because this file is replayed
    -- on every boot and ADD CONSTRAINT has no IF NOT EXISTS form.
    CONSTRAINT moderation_kicks_text CHECK (
        length(reason) <= 127 AND length(actor) <= 127
        AND reason !~ '[\r\n]' AND actor !~ '[\r\n]'),
    CONSTRAINT moderation_kicks_window CHECK (expires_at > issued_at)
);

COMMENT ON TABLE moderation_kicks IS
    'Pending panel kicks, consumed by the process holding the session and '
    'expired by expires_at otherwise. Never a ban: nothing here touches users.';

-- No index on moderation_kicks: user_id is the primary key and the sweep asks
-- for user_id = ANY($1).
--
-- Neither table gets market_catalog_changed(). They are runtime moderation
-- state, not catalog configuration, and a revision bump here would wake every
-- connected client to re-fetch its price cache.
