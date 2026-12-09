-- NyxLauncher authentication hash column used by wtserver HTTP/Launcher auth and wtsite registration
ALTER TABLE users
    ADD COLUMN IF NOT EXISTS nyx_pass_hash TEXT NOT NULL DEFAULT '';
