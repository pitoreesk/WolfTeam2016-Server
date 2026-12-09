-- Server-side chat filter: the operator's word list.
--
-- The matcher lives in internal/chatfilter; this table is only its input, read
-- by every game process every thirty seconds. The client has a filter of its
-- own (FilterAbuseChatting.txt inside wolf.xfs) but it ships empty in this
-- build, and a file on the player's disk is not a filter anyway.
--
-- Three things about Turkish decide the shape of this table.
--
--   * Turkish is agglutinative, so the useful default is 'prefix': the insult
--     is the stem and the grammar is suffixes hung off it. English wants
--     'anywhere' instead, because there the stem sits mid-compound.
--
--   * i and dotless i are different letters, and the matcher keeps them apart.
--     That is what stops the 'sik' prefix masking "sıkıntı". Write the digit 1
--     in an entry to mean "either i" on purpose.
--
--   * A short stem is usually also the start of ordinary words, so mode matters
--     more than the word does. 'oç' is exact because a prefix would swallow
--     "ocak"; the vulgar 'am' is deliberately NOT seeded at all, because every
--     mode for it is wrong - a prefix takes "ama" and "amca", and exact takes
--     the English "I am". Its real forms (amk, amına, amcık) are seeded instead.
--
-- kind = 'allow' vetoes a block, and exists because some stems cannot be
-- narrowed enough: 'göt' is blocked as a prefix and 'götür' allowed as a
-- prefix, so "götürdüm" survives while "götüne" does not.

CREATE TABLE IF NOT EXISTS chat_filter_words (
    id         serial PRIMARY KEY,
    word       text NOT NULL,
    mode       text NOT NULL DEFAULT 'prefix',
    kind       text NOT NULL DEFAULT 'block',
    enabled    boolean NOT NULL DEFAULT true,
    created_by text NOT NULL DEFAULT '',
    created_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT chat_filter_words_mode CHECK (mode IN ('exact', 'prefix', 'anywhere')),
    CONSTRAINT chat_filter_words_kind CHECK (kind IN ('block', 'allow')),
    -- One word, no whitespace: matching only ever happens inside a single word,
    -- so a phrase would be stored and then silently never fire.
    CONSTRAINT chat_filter_words_word CHECK (
        word = btrim(word) AND word !~ '[[:space:]]'
        AND char_length(word) BETWEEN 2 AND 40),
    -- A two-letter substring rule masks half the language.
    CONSTRAINT chat_filter_words_anywhere CHECK (
        mode <> 'anywhere' OR char_length(word) >= 3),
    CONSTRAINT chat_filter_words_unique UNIQUE (word, mode, kind)
);

-- No index: the whole table is one page and it is read once every thirty
-- seconds.

-- The seed goes in only when the table is empty.
--
-- Migrations replay on every deploy, so ON CONFLICT DO NOTHING would resurrect
-- a word the operator deleted last week. Once the table exists, the operator's
-- list is the live one and this is only where it started.
--
-- internal/chatfilter/chatfilter_test.go mirrors these rows and asserts what
-- they do and do not mask; internal/store/chat_filter_test.go reads this file
-- back so the two cannot drift apart.
INSERT INTO chat_filter_words (word, mode, kind, created_by)
SELECT seed.word, seed.mode, seed.kind, 'migration 092'
FROM (VALUES
    -- Turkish. 'prefix' unless the stem reaches into ordinary words.
    ('amk',      'prefix',   'block'),
    ('amq',      'exact',    'block'),
    ('amcık',    'prefix',   'block'),
    ('amın',     'prefix',   'block'),  -- "amin" is safe: dotted i is another letter
    ('aq',       'exact',    'block'),
    ('oç',       'exact',    'block'),  -- a prefix here would take "ocak"
    ('piç',      'prefix',   'block'),  -- folds to "pic"; see the English allow rows
    ('sik',      'prefix',   'block'),  -- "sık" is a different word and stays apart
    ('siktir',   'prefix',   'block'),
    ('yarra',    'prefix',   'block'),  -- covers yarrak and the softened yarrağı
    ('yarak',    'prefix',   'block'),  -- not shortened: "yara" is a wound
    ('göt',      'prefix',   'block'),  -- folds to "got"; see the English allow rows
    ('taşak',    'prefix',   'block'),
    ('orospu',   'prefix',   'block'),
    ('kahpe',    'prefix',   'block'),
    ('pezevenk', 'prefix',   'block'),
    ('ibne',     'prefix',   'block'),
    ('gavat',    'prefix',   'block'),
    ('şerefsiz', 'prefix',   'block'),
    ('yavşak',   'prefix',   'block'),
    ('puşt',     'prefix',   'block'),
    ('dallama',  'prefix',   'block'),
    ('anan',     'prefix',   'block'),
    ('avrat',    'prefix',   'block'),
    -- English. The stem sits mid-word, so 'anywhere'.
    ('fuck',     'anywhere', 'block'),
    ('shit',     'anywhere', 'block'),
    ('bitch',    'anywhere', 'block'),
    ('cunt',     'anywhere', 'block'),
    ('nigg',     'anywhere', 'block'),
    ('whore',    'anywhere', 'block'),
    ('ass',      'exact',    'block'),  -- "class", "pass"
    ('dick',     'exact',    'block'),
    -- Allow rows. Each one exists because a block row above reaches a word that
    -- is not an insult.
    ('şikay',    'prefix',   'allow'),  -- şikayet folds to "sikayet"
    ('sıkı',     'prefix',   'allow'),  -- SIKINTI in caps is ambiguous
    ('sikke',    'prefix',   'allow'),  -- a coin
    ('götür',    'prefix',   'allow'),  -- götürdüm, götürüyorum
    ('ananas',   'prefix',   'allow'),
    ('got',      'exact',    'allow'),  -- English, collides with göt
    ('gott',     'prefix',   'allow'),  -- gotta, gotten
    ('pic',      'exact',    'allow'),  -- English, collides with piç
    ('pick',     'prefix',   'allow'),
    ('pict',     'prefix',   'allow'),  -- picture
    ('picn',     'prefix',   'allow')   -- picnic
) AS seed(word, mode, kind)
WHERE NOT EXISTS (SELECT 1 FROM chat_filter_words);
