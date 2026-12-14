-- ============================================================================
-- Exercise 2 · Lost updates: why BEGIN and COMMIT are not enough
-- ============================================================================
-- Terminals: A and B (ATM A and ATM B).   Time: 15 min.   Level: introductory.
--
-- The problem: your account has $100. Two ATMs each withdraw $80. The app
-- reads the balance, works out the new balance in application code, and
-- writes that number back. Each ATM also files a receipt.
--
-- psql plays the application: "\gset" stores a query result in a psql
-- variable, and ":new_balance" uses it, just as app code would.
--
-- Shape of every step:  -- [terminal] what happens.  ⏳ = this step blocks.


-- Part 1 · Read, calculate in the app, write back (no transaction) -----------

-- [A] Reset the bank (either terminal will do)
\i workshop/trip/reset.sql

-- [A] ATM A reads the balance and calculates $100 − $80
SELECT balance_cents, balance_cents - 8000 AS new_balance
FROM accounts WHERE id = 1 \gset
\echo ATM A read :balance_cents and will write :new_balance
-- → ATM A read 10000 and will write 2000

-- [B] ATM B does the same, at the same moment
SELECT balance_cents, balance_cents - 8000 AS new_balance
FROM accounts WHERE id = 1 \gset
\echo ATM B read :balance_cents and will write :new_balance
-- → ATM B read 10000 and will write 2000

-- PREDICT: both ATMs now write their number back. What will the balance be?
-- How much cash left the bank?

-- [A] ATM A writes its result, files a receipt, and dispenses $80
UPDATE accounts SET balance_cents = :new_balance WHERE id = 1;   -- UPDATE 1
INSERT INTO receipts (request_id, account_id, amount_cents) VALUES ('ATM-A-1', 1, 8000);

-- [B] ATM B writes its result, files a receipt, and dispenses $80
UPDATE accounts SET balance_cents = :new_balance WHERE id = 1;   -- UPDATE 1
INSERT INTO receipts (request_id, account_id, amount_cents) VALUES ('ATM-B-1', 1, 8000);

-- [A] What happened?
SELECT balance_cents FROM accounts WHERE id = 1;           -- 2000
SELECT count(*), sum(amount_cents) FROM receipts;          -- 2 | 16000
-- Both succeeded. $160 left the bank, but the balance only went down by $80.
-- B's write silently replaced A's: a LOST UPDATE. No error, no warning.


-- Part 2 · The same code inside BEGIN … COMMIT (Read Committed) --------------

-- [A] Reset
\i workshop/trip/reset.sql

-- [A] ATM A opens a transaction, reads, calculates
BEGIN;
SELECT balance_cents - 8000 AS new_balance FROM accounts WHERE id = 1 \gset
\echo ATM A will write :new_balance
-- → ATM A will write 2000

-- [B] ATM B opens a transaction, reads, calculates
BEGIN;
SELECT balance_cents - 8000 AS new_balance FROM accounts WHERE id = 1 \gset
\echo ATM B will write :new_balance
-- → ATM B will write 2000 (A hasn't written anything yet)

-- [A] ATM A writes. This takes a row lock on account 1.
UPDATE accounts SET balance_cents = :new_balance WHERE id = 1;   -- UPDATE 1
INSERT INTO receipts (request_id, account_id, amount_cents) VALUES ('ATM-A-1', 1, 8000);

-- PREDICT: B now writes. Will it wait? Will it fail when A commits?

-- [B] ⏳ ATM B writes. Blocks: A holds the row lock.
UPDATE accounts SET balance_cents = :new_balance WHERE id = 1;

-- What's going on?
--
-- When A updated the row, Postgres
-- marked it "being changed by A." That mark is a ROW LOCK. Anyone else who
-- wants to change that row has to wait until A finishes.
--
-- A changed account 1, but A hasn't committed. A might still ROLLBACK, and
-- then its change would disappear. So Postgres doesn't know yet which
-- version of the row is real: the old 10000, or A's 2000.
--
-- If B could change the row now, it might build on a change that's about to
-- vanish. Postgres won't allow that.
--
-- What a row lock does and doesn't do:
--   * It blocks other WRITES to that one row. Jenny's row is not locked.
--   * It doesn't block READS. Another terminal could SELECT account 1 right
--     now and get 10000 back immediately. It can't see A's uncommitted change.
--   * It's held until A runs COMMIT or ROLLBACK, not just until A's UPDATE
--     finishes.

-- [A] See it for yourself. Ask Postgres who is waiting on whom:
SELECT pg_backend_pid() AS my_pid;
SELECT pid, pg_blocking_pids(pid) AS waiting_for, wait_event_type,
      query
FROM pg_stat_activity
WHERE datname = current_database() AND pid <> pg_backend_pid();
-- B's row shows waiting_for = {A's pid}, with wait_event_type = Lock.


-- [A] ATM A commits. B's UPDATE unblocks: UPDATE 1.
COMMIT;

-- [B] ATM B files its receipt and commits too
INSERT INTO receipts (request_id, account_id, amount_cents) VALUES ('ATM-B-1', 1, 8000);
COMMIT;

-- [A] Still lost
SELECT balance_cents FROM accounts WHERE id = 1;           -- 2000
SELECT count(*), sum(amount_cents) FROM receipts;          -- 2 | 16000
-- The lock made B wait, but B then wrote the number it had calculated from a
-- stale read. The lock protects the row, not the value you read earlier.
-- Read Committed only promises that each statement sees committed data.


-- Part 3 · The fix inside the database: an atomic conditional UPDATE ---------

-- [A] Reset
\i workshop/trip/reset.sql

-- [A] ATM A: calculate and check inside one statement
BEGIN;
UPDATE accounts SET balance_cents = balance_cents - 8000
WHERE id = 1 AND balance_cents >= 8000
RETURNING balance_cents;                                   -- 2000, UPDATE 1

-- [B] ⏳ ATM B: same statement. Blocks on the row lock.
BEGIN;
UPDATE accounts SET balance_cents = balance_cents - 8000
WHERE id = 1 AND balance_cents >= 8000
RETURNING balance_cents;

-- [A] ATM A files its receipt and commits. B unblocks with UPDATE 0.
INSERT INTO receipts (request_id, account_id, amount_cents) VALUES ('ATM-A-1', 1, 8000);
COMMIT;

-- [B] UPDATE 0 means declined. The app stops here: no receipt, no cash.
ROLLBACK;

-- [A] Correct
SELECT balance_cents FROM accounts WHERE id = 1;           -- 2000
SELECT count(*), sum(amount_cents) FROM receipts;          -- 1 | 8000
-- After the wait, Read Committed re-reads the newest version of the row and
-- re-checks the WHERE clause against it: $20 >= $80 is false, so 0 rows.


-- Part 4 · The fix in the app: SELECT … FOR UPDATE before you calculate ------

-- FOR UPDATE = "read this row and lock it, because I'm about to change it."
-- In Part 2 the lock came at the WRITE, after both ATMs had already read
-- 10000. Here it comes at the READ. B can't even see the balance until A
-- is done, so B's number can't be stale.
--
-- Catch: only other locking reads and writes wait. A plain SELECT still
-- reads straight through. Every code path that reads-then-writes this row
-- has to use FOR UPDATE, or the lost update comes back.

-- [A] Reset
\i workshop/trip/reset.sql

-- [A] ATM A reads WITH a row lock, then calculates
BEGIN;
SELECT balance_cents FROM accounts WHERE id = 1 FOR UPDATE \gset
\echo ATM A read :balance_cents
-- → ATM A read 10000

-- [B] ⏳ ATM B tries the same locking read. Blocks, before it has read anything.
BEGIN;
SELECT balance_cents FROM accounts WHERE id = 1 FOR UPDATE \gset
\echo ATM B read :balance_cents

-- [A] ATM A: enough money? Yes, so write, file the receipt, commit.
SELECT :balance_cents >= 8000 AS enough;                   -- t
UPDATE accounts SET balance_cents = :balance_cents - 8000 WHERE id = 1;
INSERT INTO receipts (request_id, account_id, amount_cents) VALUES ('ATM-A-1', 1, 8000);
COMMIT;

-- [B] B's read has now returned the NEW balance. Enough money?
\echo ATM B read :balance_cents
SELECT :balance_cents >= 8000 AS enough;                   -- f
-- → ATM B read 2000. Declined: the app stops here.
ROLLBACK;

-- [A] Correct again
SELECT balance_cents FROM accounts WHERE id = 1;           -- 2000
SELECT count(*), sum(amount_cents) FROM receipts;          -- 1 | 8000


-- Part 5 (optional) · Part 2 again, at REPEATABLE READ (snapshot isolation) ------------------------

-- Repeatable read (in Postgres): your transaction works from a snapshot taken at the start. 
-- If you try to change a row someone else changed since then, Postgres stops you with an error, and you retry.

-- Repeatable read takes a snapshot when your transaction starts, then
-- guarantees it:
--   * Reads: you only ever see that snapshot. Ask twice, get the same answer.
--   * Writes: you can't change a row someone else changed after your
--     snapshot was taken. Postgres stops you with an error instead.

-- Both ATMs take their snapshot, see 10000, and work out 2000. So far this is the same as Part 2.
-- A writes and commits. The row now holds 2000.
-- B tries to write to the same row. Postgres checks whether the row has changed since B's snapshot. It has, so B's decision was based on data that's out of date. Postgres rejects the write with an error.

-- B would get the same error if it wrote 2000, 9999 or anything else. The check is whether the row changed, not what the new value is.

-- Read committed has no snapshot that lasts the whole transaction, so B has nothing that can be out of date. Postgres just applies the write, and A's update is lost.

-- In one sentence: under repeatable read, you can't change a row that someone else changed after your snapshot was taken.

-- [A] Reset
\i workshop/trip/reset.sql

-- [A] ATM A
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT balance_cents - 8000 AS new_balance FROM accounts WHERE id = 1 \gset
\echo ATM A read :new_balance

-- [B] ATM B
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT balance_cents - 8000 AS new_balance FROM accounts WHERE id = 1 \gset
\echo ATM B read :new_balance

-- [A] ATM A writes
UPDATE accounts SET balance_cents = :new_balance WHERE id = 1;
INSERT INTO receipts (request_id, account_id, amount_cents) VALUES ('ATM-A-1', 1, 8000);

-- [B] ⏳ ATM B writes. Blocks on the row lock, as before.
UPDATE accounts SET balance_cents = :new_balance WHERE id = 1;

-- [A] ATM A commits. This time B gets an error instead of UPDATE 1:
COMMIT;
-- B: ERROR:  could not serialize access due to concurrent update   (SQLSTATE 40001)

-- [B] B's transaction is dead. End it; the app would retry from BEGIN.
ROLLBACK;

-- [B] The retry reads the new balance, so it is declined
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT balance_cents - 8000 AS new_balance FROM accounts WHERE id = 1 \gset
\echo ATM B would write :new_balance
-- → ATM B would write -6000: negative, so the app declines
ROLLBACK;

-- [A] Correct
SELECT balance_cents FROM accounts WHERE id = 1;           -- 2000
SELECT count(*) FROM receipts;                             -- 1
