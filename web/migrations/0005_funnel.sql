-- The studio funnel (docs/funnel.md in twinspear-internal): page loads that reached the game
-- (arrive) and went on to play (a run started), the goal (the first wave cleared) and a
-- "More from Twinspear" tap, counted per UTC day and source bucket. Counters only, nothing
-- that ties two rows to one person.
CREATE TABLE funnel (
  day   TEXT    NOT NULL,                 -- YYYY-MM-DD, UTC, server clock
  step  TEXT    NOT NULL CHECK (step IN ('arrive', 'play', 'goal', 'tap')),
  src   TEXT    NOT NULL,
  med   TEXT    NOT NULL DEFAULT '',
  cmp   TEXT    NOT NULL DEFAULT '',
  owner INTEGER NOT NULL DEFAULT 0,       -- 1 when the request came from an owner address
  n     INTEGER NOT NULL,
  PRIMARY KEY (day, step, src, med, cmp, owner)
);

-- The owner flag: 1 when the row came from one of Nate's addresses (web/src/owner.ts), set on
-- insert. Older rows are 0. The address itself is never stored.
ALTER TABLE runs ADD COLUMN owner INTEGER NOT NULL DEFAULT 0;
ALTER TABLE promo ADD COLUMN owner INTEGER NOT NULL DEFAULT 0;

-- `boards` holds one counter per board, so the flag has to be part of its key: the owner's
-- cash-outs count on their own row, and the leaderboard's total sums both. SQLite cannot
-- change a primary key in place, so the table is rebuilt and the existing counts kept as
-- not the owner's.
CREATE TABLE boards_new (
  rules INTEGER NOT NULL,
  mode  TEXT    NOT NULL CHECK (mode IN ('daily', 'arcade')),
  day   TEXT    NOT NULL,
  owner INTEGER NOT NULL DEFAULT 0,       -- 1 when the request came from an owner address
  total INTEGER NOT NULL,
  PRIMARY KEY (rules, mode, day, owner)
);

INSERT INTO boards_new (rules, mode, day, owner, total) SELECT rules, mode, day, 0, total FROM boards;

DROP TABLE boards;
ALTER TABLE boards_new RENAME TO boards;
