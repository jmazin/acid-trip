-- ============================================================================
-- Exercise 4 · MVCC: one row, several versions
-- ============================================================================
-- Terminals: A and B.   Time: 10 min.   Level: introductory.
-- This lesson uses sessions A and B. See [Two ATMs, one balance](/lessons/two-atms-one-balance/) for how to open them.
--
-- A table can take up far more space than its rows need, and queries can slow
-- down as it grows. What else is in there?
--
-- We've already had a clue. During the transfer to Jenny, A and B saw different balances at the same time.
-- We said PostgreSQL keeps more than one version of a row, using multiversion
-- concurrency control (MVCC). Now let's look at the versions themselves, and see
-- how PostgreSQL decides who sees which.
--
-- [A] Set up the page shortcut
-- This query looks complicated, but don't worry about how it works. We'll focus
-- on what it shows. Run it in A to define a shortcut we'll use in the exercise:

\set page 'WITH current_xid AS (SELECT pg_snapshot_xmax(pg_current_snapshot())::text::numeric AS next_xid) SELECT lp AS slot, format(''(0,%s)'', lp)::tid AS location, lp_flags, t_xmin AS xmin, t_xmax AS xmax, t_ctid AS stored_ctid, CASE WHEN lp_flags = 2 THEN format(''(0,%s)'', lp_off)::tid END AS redirects_to, CASE WHEN t_xmin::text::numeric >= 3 THEN pg_xact_status((next_xid - mod(next_xid, 4294967296) + t_xmin::text::numeric - CASE WHEN t_xmin::text::numeric > mod(next_xid, 4294967296) THEN 4294967296 ELSE 0 END)::text::xid8) END AS xmin_status FROM heap_page_items(get_raw_page(''accounts'', 0)) CROSS JOIN current_xid;'

-- `:page` lists every row version physically on the `accounts` page, whether
-- anyone can see it or not. `location` is the page and slot; `stored_ctid`
-- can point to a replacement. `redirects_to` shows where a redirect slot
-- leads. `xmin_status` shows the creating transaction’s status, not whether
-- this row version is visible. `heap_page_items` is from
-- the `pageinspect` extension; `pg_xact_status()` supplies the status.


-- Part 1 · A writes, B reads -------------------------------------------------

-- [A] Reset, and look at the page
\i workshop/trip/reset.sql

-- [A] Look at the page
:page
--  slot | location | lp_flags |  xmin  |  xmax  | stored_ctid | redirects_to | xmin_status
--     1 | (0,1)    |        1 |    740 |      0 | (0,1)       | (null)       | committed   ← You, $200
--     2 | (0,2)    |        1 |    740 |      0 | (0,2)       | (null)       | committed   ← Jenny, $50

-- Every row version carries hidden columns that help PostgreSQL decide what
-- a query can see. `xmin` is the transaction ID (xid) that created the version.
-- `xmax` identifies a transaction that replaced or deleted it; zero means
-- none has done so. It can also be used for row locks.
--
-- `ctid` identifies a physical location as (page, slot). A `SELECT ctid`
-- returns the location of the version it sees. In `:page`, `location` shows
-- each slot's location, while `stored_ctid` can point to a replacement.
--
-- Every transaction that changes data gets an xid. Postgres keeps a record
-- of each xid's outcome: in progress, committed or aborted.
--
-- The rule, roughly: you see a version if its `xmin` committed and its `xmax`
-- didn't. Your own transaction's changes count for you right away, even before
-- you commit.
--
-- Your snapshot decides which commits count. Read Committed takes a new snapshot
-- for each statement; Repeatable Read keeps the same one for the transaction.

-- Two rows, two versions, both created by the reset's INSERT (xid 740 here;
-- your numbers will differ). `lp_flags` 1 means a normal row version.

-- [A] Start a withdrawal. Don't commit.
BEGIN;
UPDATE accounts SET balance = balance - 80 WHERE id = 1;
SELECT ctid, xmin, xmax, balance FROM accounts WHERE id = 1;
--  ctid  | xmin | xmax | balance
-- -------+------+------+---------
--  (0,3) |  745 |    0 |     120

-- A sees its own new version: slot 3, created by A (xid 745).

-- **Note:** `ctid`, `xmin`, and `xmax` are [system columns](https://www.postgresql.org/docs/17/ddl-system-columns.html).

-- PREDICT: B reads the same row now. What does it see?

-- [B] Read the balance
SELECT ctid, xmin, xmax, balance FROM accounts WHERE id = 1;
--  ctid  | xmin | xmax | balance
-- -------+------+------+---------
--  (0,1) |  740 |  745 |     200

-- B gets a DIFFERENT version: slot 1, the original.
-- Its `xmax` says "replaced by 745", but 745 hasn't committed, so for B this
-- is still the current version.

-- [A] Both versions are physically on the page
:page
--  slot | location | lp_flags |  xmin  |  xmax  | stored_ctid | redirects_to | xmin_status
--     1 | (0,1)    |        1 |    740 |    745 | (0,3)       | (null)       | committed   ← You, $200
--     2 | (0,2)    |        1 |    740 |      0 | (0,2)       | (null)       | committed   ← Jenny
--     3 | (0,3)    |        1 |    745 |      0 | (0,3)       | (null)       | in progress   ← You, $120

-- Two rows, three versions. The old version's `location` is `(0,1)`, but its
-- `stored_ctid` points to its replacement at `(0,3)`. B's `SELECT ctid` showed
-- `(0,1)` because B sees the old version. The `UPDATE` left its balance alone,
-- stamped its `xmax`, and added the new version in slot 3.

--   Page 0, before A commits
--
--   Slot 1: $200  ──points to──▶  Slot 3: $120
--   B sees this                   A sees this

-- A normal `SELECT` can read the old version without waiting for A's update.


-- Part 2 · Commit, then clean up ----------------------------------------------

-- [A] Commit the withdrawal
COMMIT;

-- [B] Read again
SELECT ctid, xmin, xmax, balance FROM accounts WHERE id = 1;
--  ctid  | xmin | xmax | balance
-- -------+------+------+---------
--  (0,3) |  745 |    0 |     120

-- 745 committed, so now B sees slot 3.

-- [A] What did COMMIT change on the page?
:page                                      -- same slots; xmin_status for 745 is now committed
-- `COMMIT` didn't change the row versions. It recorded "745 committed", so
-- the shortcut now shows that status. A later Read Committed query can see slot 3.
--
-- Slot 1 is an old version, but it still takes up space. A transaction with
-- an older snapshot might still need it; in this exercise, none does.

-- [A] VACUUM clears out dead versions
VACUUM accounts;
:page
--  slot | location | lp_flags |  xmin  |  xmax  | stored_ctid | redirects_to | xmin_status
--     1 | (0,1)    |        2 | (null) | (null) | (null)      | (0,3)        | (null)   ← signpost
--     2 | (0,2)    |        1 |    740 |      0 | (0,2)       | (null)       | committed
--     3 | (0,3)    |        1 |    745 |      0 | (0,3)       | (null)       | committed

-- The $200 version is gone. `lp_flags` 2 means "redirect": slot 1 now points
-- to slot 3, as `redirects_to` shows. It has to stay because the index on id
-- still points at slot 1:
-- the `UPDATE` didn't add an index entry. This is the HOT update we saw in the
-- WAL.


-- Part 3 · What does ROLLBACK actually do? -----------------------------------

-- PREDICT: A updates the row, then rolls back. What's on the page afterwards?

-- [A] Update and roll back
BEGIN;
UPDATE accounts SET balance = balance - 10 WHERE id = 1;
SELECT pg_current_xact_id() AS xid \gset
\echo :xid
-- → a transaction ID, such as 748; yours will differ
ROLLBACK;
:page
--  slot | location | lp_flags |  xmin  |  xmax  | stored_ctid | redirects_to | xmin_status
--     1 | (0,1)    |        2 | (null) | (null) | (null)      | (0,3)        | (null)
--     2 | (0,2)    |        1 |    740 |      0 | (0,2)       | (null)       | committed
--     3 | (0,3)    |        1 |    745 |    748 | (0,4)       | (null)       | committed   ← $120 version
--     4 | (0,4)    |        1 |    748 |      0 | (0,4)       | (null)       | aborted   ← $110 version; ignored

-- `ROLLBACK` didn't touch the page either. The new version is still there,
-- and slot 3's `stored_ctid` still points to slot 4. Postgres recorded "748
-- aborted", as `xmin_status` shows for slot 4. Readers ignore that version;
-- its space can be reclaimed later.

--   After ROLLBACK
--
--   Slot 3: $120  ──points to──▶  Slot 4: $110
--   Visible                       Aborted; ignored

SELECT ctid, xmin, xmax, balance FROM accounts WHERE id = 1;
--  ctid  | xmin | xmax | balance
-- -------+------+------+---------
--  (0,3) |  745 |  748 |     120

-- You still see slot 3, even though its `xmax` says 748. 748 aborted, so
-- that `xmax` doesn't count. `SELECT ctid` shows its location, `(0,3)`;
-- the page view's `stored_ctid` points to the aborted version at `(0,4)`.
--
-- This is how a rollback undoes a change: the old version never went away, and
-- everyone ignores the new one. The same goes for the withdrawal that was cut
-- off by the crash.

-- [A] Vacuum and inspect the page again
VACUUM accounts;
:page
-- The aborted $110 version is no longer needed. `VACUUM` can reclaim its
-- space; the exact slots and flags shown may vary. The $120 version remains
-- the visible balance.


-- Section · At work -----------------------------------------------------------

-- Every `UPDATE` leaves an old version behind. PostgreSQL normally cleans up for
-- you with *autovacuum*, which runs `VACUUM` in the background. But it can't
-- remove versions that an open transaction might still need. One transaction
-- forgotten for hours can make busy tables grow and slow down.
--
-- If that happens, look in `pg_stat_activity` for connections whose `state` is
-- `idle in transaction`. In your own code, always finish what you `BEGIN`.


-- What to take away ------------------------------------------------------------
--
-- * An `UPDATE` creates a new row version. Readers use transaction outcomes
--   to choose a visible version without waiting for a concurrent update.
-- * Old versions can remain on the page until `VACUUM` reclaims their space.
--
-- You've finished the workshop! You started with a fee that failed halfway and
-- ended up reading row versions off a page. Along the way, you've seen how to:
--
-- * group changes with `BEGIN` and `COMMIT`, and roll back when something's wrong;
-- * keep two people from overwriting each other, by calculating inside the
--   `UPDATE`, locking first, or retrying;
-- * get a consistent report while others keep working; and
-- * trust that committed changes survive a crash.
--
-- Thanks for taking the trip! If you'd like a workshop like this for your team,
-- or help explaining something technical,
-- [get in touch](https://www.learningtwice.com/#work-with-me).
