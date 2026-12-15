-- ============================================================================
-- Exercise 4 · MVCC: one row, several versions
-- ============================================================================
-- Terminals: A and B.   Time: 10 min.   Level: introductory.
-- This lesson uses sessions A and B. See [lesson 2](/trip/02-lost-updates/) for how to open them.
-- This lesson takes a closer look at how PostgreSQL keeps multiple row versions.
--
-- The problem: ATM A is halfway through a withdrawal. It has changed your
-- balance to $20 but hasn't committed. ATM B reads your balance right now.
-- It doesn't wait, and it sees $100. But A already changed the row. Where
-- does B's $100 come from?
--
-- The answer: an `UPDATE` creates a new version of the row and leaves the
-- old one in place. Each reader picks the version it's allowed to see. That's
-- MVCC: multiversion concurrency control.
--
-- Every row version carries hidden columns that help PostgreSQL decide what
-- a query can see. `xmin` is the transaction ID (xid) that created the version.
-- `xmax` identifies a transaction that replaced or deleted it; zero means
-- none has done so. It can also be used for row locks.
--
-- `ctid` identifies a physical location as (page, slot). In the page view
-- below, an old version's `ctid` can point to its replacement.
--
-- Every transaction that changes data gets an xid. Postgres keeps a record
-- of each xid's outcome: in progress, committed or aborted.
--
-- The rule, roughly: you see a version if its `xmin` committed and its `xmax`
-- didn't. (Your snapshot decides which commits count for you. That's the
-- difference between Read Committed and Repeatable Read in lesson 2.)
--
-- [A] Set up the page shortcut
-- Run this in A to define a shortcut we'll use in the exercise:

\set page 'SELECT lp AS slot, lp_flags, t_xmin AS xmin, t_xmax AS xmax, t_ctid AS ctid FROM heap_page_items(get_raw_page(''accounts'', 0));'

-- `:page` lists every row version physically on the `accounts` page, whether
-- anyone can see it or not. `heap_page_items` is from the `pageinspect` extension.


-- Part 1 · A writes, B reads -------------------------------------------------

-- [A] Reset, and look at the page
\i workshop/trip/reset.sql

-- [A] Look at the page
:page
--  slot | lp_flags | xmin | xmax | ctid
--     1 |        1 |  740 |    0 | (0,1)      ← You, $100
--     2 |        1 |  740 |    0 | (0,2)      ← Jenny, $50

-- Two rows, two versions, both created by the reset's INSERT (xid 740 here;
-- your numbers will differ). `lp_flags` 1 means a normal row version.

-- [A] Start a withdrawal. Don't commit.
BEGIN;
UPDATE accounts SET balance_cents = balance_cents - 8000 WHERE id = 1;
SELECT ctid, xmin, xmax, balance_cents FROM accounts WHERE id = 1;
--  ctid  | xmin | xmax | balance_cents
-- -------+------+------+---------------
-- (0,3) |  745 |    0 |          2000

-- A sees its own new version: slot 3, created by A (xid 745).

-- PREDICT: B reads the same row now. Does it wait? What does it see?

-- [B] Read the balance
SELECT ctid, xmin, xmax, balance_cents FROM accounts WHERE id = 1;
--  ctid  | xmin | xmax | balance_cents
-- -------+------+------+---------------
-- (0,1) |  740 |  745 |         10000

-- B doesn't wait, and it gets a DIFFERENT version: slot 1, the original.
-- Its `xmax` says "replaced by 745", but 745 hasn't committed, so for B this
-- is still the current version.

-- [A] Both versions are physically on the page
:page
--  slot | lp_flags | xmin | xmax | ctid
--     1 |        1 |  740 |  745 | (0,3)      ← You, $100: replaced by 745
--     2 |        1 |  740 |    0 | (0,2)      ← Jenny
--     3 |        1 |  745 |    0 | (0,3)      ← You, $20: created by 745

-- Two rows, three versions. Slot 1's `ctid` points at slot 3: "my newer
-- version is over there." The `UPDATE` never touched slot 1's balance. It
-- only stamped slot 1's `xmax` and added slot 3.
--
-- A normal `SELECT` can read the old version without waiting for A's update.


-- Part 2 · Commit, then clean up ----------------------------------------------

-- [A] Commit the withdrawal
COMMIT;

-- [B] Read again
SELECT ctid, xmin, xmax, balance_cents FROM accounts WHERE id = 1;
--  ctid  | xmin | xmax | balance_cents
-- -------+------+------+---------------
-- (0,3) |  745 |    0 |          2000

-- 745 committed, so now B sees slot 3.

-- [A] What did COMMIT change on the page?
:page                                      -- the same three slots as before
-- Nothing. `COMMIT` didn't touch the rows at all. It only recorded "745
-- committed". A later Read Committed query can now see slot 3.
--
-- Slot 1 is an old version, but it still takes up space. A transaction with
-- an older snapshot might still need it; in this exercise, none does.

-- [A] VACUUM clears out dead versions
VACUUM accounts;
:page
--  slot | lp_flags | xmin | xmax | ctid
--     1 |        2 |      |      |          ← only a signpost now
--     2 |        1 |  740 |    0 | (0,2)
--     3 |        1 |  745 |    0 | (0,3)

-- The $100 version is gone. `lp_flags` 2 means "redirect": slot 1 just points
-- to slot 3. It has to stay, because the index on id still points at slot 1:
-- the `UPDATE` didn't add an index entry (the WAL exercise calls this a HOT
-- update).


-- Part 3 · What does ROLLBACK actually do? -----------------------------------

-- PREDICT: A updates the row, then rolls back. What's on the page afterwards?

-- [A] Update and roll back
BEGIN;
UPDATE accounts SET balance_cents = balance_cents - 1000 WHERE id = 1;
SELECT pg_current_xact_id() AS xid \gset
ROLLBACK;
:page
--  slot | lp_flags | xmin | xmax | ctid
--     1 |        2 |      |      |
--     2 |        1 |  740 |    0 | (0,2)
--     3 |        1 |  745 |  748 | (0,4)      ← "replaced by 748"
--     4 |        1 |  748 |    0 | (0,4)      ← the $10 version, still here
SELECT pg_xact_status(:'xid'::xid8);        -- aborted
-- `ROLLBACK` didn't touch the page either. The new version is still there,
-- and slot 3 still says "replaced by 748". Postgres only recorded "748
-- aborted". Readers check that, and ignore slot 4: a version whose creator
-- aborted never existed, as far as they're concerned. `VACUUM` removes it
-- later.

SELECT ctid, xmin, xmax, balance_cents FROM accounts WHERE id = 1;
--  ctid  | xmin | xmax | balance_cents
-- -------+------+------+---------------
-- (0,3) |  745 |  748 |          2000

-- You still see slot 3, even though its `xmax` says 748. 748 aborted, so
-- that `xmax` doesn't count.
--
-- The old row version is still available after `ROLLBACK`. Other transactions
-- ignore the uncommitted version, preserving the all-or-nothing behavior from
-- lesson 1.


-- What to take away ------------------------------------------------------------
--
-- * `UPDATE` creates a new row version and stamps the old one's `xmax`.
--   `DELETE` stamps `xmax` on the old version.
-- * `COMMIT` and `ROLLBACK` record the transaction's outcome. Readers use
--   that outcome to decide which version they see.
-- * An ordinary `SELECT` can read a visible version without waiting for a
--   concurrent update to the row.
-- * Dead versions can be cleaned up by `VACUUM`.
--
-- The WAL lesson uses the same rule to explain what happens to an
-- uncommitted change after a crash.
