-- What a rank costs, as a setting.
--
-- The GP ladder was a compiled-in array in internal/store/users.go: entry g is
-- the lifetime points total that leaves grade g, and every promotion on the
-- server reads it. Moving one number meant an edit, a build and a deploy, which
-- is a heavy way to tune an economy.
--
-- Seeded with the shipped array, exactly, so applying this promotes nobody and
-- demotes nobody. The server loads it over the array at boot and reloads it on
-- a timer, and the array stays as the answer when this table cannot be read.
--
-- The ladder must rise: GradeForPoints walks it upwards and stops at the first
-- entry the total does not reach, so a flat pair makes a grade unreachable and
-- a falling pair makes every grade above it unreachable. Grade 0 is pinned at
-- zero because that is where an account registers. The panel enforces both;
-- the CHECK below catches a row written by hand.

CREATE TABLE IF NOT EXISTS grade_thresholds (
    grade smallint PRIMARY KEY CHECK (grade BETWEEN 0 AND 65),
    required bigint NOT NULL CHECK (required >= 0 AND required <= 2000000000),
    updated_at timestamptz NOT NULL DEFAULT now(),
    updated_by varchar(64) NOT NULL DEFAULT ''
);

INSERT INTO grade_thresholds (grade, required) VALUES
    (0, 0),
    (1, 2000),
    (2, 2500),
    (3, 3500),
    (4, 5000),
    (5, 7000),
    (6, 9500),
    (7, 12500),
    (8, 16000),
    (9, 20000),
    (10, 24500),
    (11, 29500),
    (12, 35000),
    (13, 41000),
    (14, 47500),
    (15, 54500),
    (16, 62000),
    (17, 70000),
    (18, 79000),
    (19, 89000),
    (20, 101000),
    (21, 116000),
    (22, 135000),
    (23, 159000),
    (24, 189000),
    (25, 226000),
    (26, 271000),
    (27, 325000),
    (28, 389000),
    (29, 464000),
    (30, 551000),
    (31, 641000),
    (32, 745000),
    (33, 865000),
    (34, 1010000),
    (35, 1180000),
    (36, 1375000),
    (37, 1595000),
    (38, 1845000),
    (39, 2125000),
    (40, 2435000),
    (41, 2775000),
    (42, 3150000),
    (43, 3560000),
    (44, 4005000),
    (45, 4485000),
    (46, 5010000),
    (47, 5580000),
    (48, 6195000),
    (49, 6855000),
    (50, 7570000),
    (51, 8340000),
    (52, 9165000),
    (53, 10045000),
    (54, 10990000),
    (55, 12000000),
    (56, 13075000),
    (57, 14767500),
    (58, 17306250),
    (59, 20691250),
    (60, 24922500),
    (61, 30000000),
    (62, 35923750),
    (63, 42693750),
    (64, 50310000),
    (65, 58772500)
ON CONFLICT (grade) DO NOTHING;

COMMENT ON TABLE grade_thresholds IS
    'Lifetime GP totals for the rank ladder: row g is the total that leaves grade g.';
