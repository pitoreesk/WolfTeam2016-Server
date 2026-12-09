-- Shared operational gate. Channel settings remain untouched while active.
CREATE TABLE IF NOT EXISTS maintenance_state (
    singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
    enabled boolean NOT NULL DEFAULT false,
    changed_by text NOT NULL DEFAULT '',
    changed_at timestamptz NOT NULL DEFAULT now()
);
INSERT INTO maintenance_state (singleton, enabled)
VALUES (true, false) ON CONFLICT (singleton) DO NOTHING;
