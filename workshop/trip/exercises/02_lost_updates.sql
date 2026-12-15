-- ============================================================================
-- Exercise 2 · Lost updates: why BEGIN and COMMIT are not enough
-- ============================================================================
-- Terminals: A and B (ATM A and ATM B).   Time: 15 min.   Level: introductory.
-- The problem: your account has $100. Two ATMs each withdraw $80. The app
-- reads the balance, works out the new balance in application code, and
-- writes that number back. Each ATM also files a receipt.
--
-- This lesson uses two connections, named A and B. If your connections from
-- lesson 1 are still open, type `\q` in each to return to your regular
-- terminals. Then, from the project directory, run the A command in one
-- terminal and the B command in another. Choose the commands for your system.
--
-- Shape of every step:  -- [terminal] what happens.  ⏳ = this step blocks.

-- [Shell] macOS: open session A
--   $ workshop/trip/psql.sh A

-- [Shell] macOS: open session B in another terminal
--   $ workshop/trip/psql.sh B

-- [Shell] Windows PowerShell: open session A
--   $ powershell -NoProfile -ExecutionPolicy Bypass -File ./workshop/trip/psql.ps1 -Name A

-- [Shell] Windows PowerShell: open session B in another terminal
--   $ powershell -NoProfile -ExecutionPolicy Bypass -File ./workshop/trip/psql.ps1 -Name B

-- Each prompt shows its name and PostgreSQL process ID, for example
-- `A[123]=#` or `B[456]=#`. Your numbers will be different.


-- Part 1 · Read, calculate in the app, write back (no transaction) -----------

-- [A] Reset the bank (either terminal will do)
\i workshop/trip/reset.sql

-- [A] ATM A reads the balance, calculates $100 − $80, and stores it in `new_balance`
SELECT balance_cents, balance_cents - 8000 AS new_balance
FROM accounts WHERE id = 1 \gset
\echo ATM A read :balance_cents and will write :new_balance
-- → ATM A read 10000 and will write 2000

-- Here psql plays the application: `\gset` stores the query's result in psql
-- variables, and `:new_balance` uses the stored value, just as app code would.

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

-- An *isolation level* controls what a transaction can see when other
-- transactions are running. PostgreSQL's default is called Read Committed.
-- At this level, each SELECT sees data committed before that SELECT began,
-- as well as changes made by its own transaction. A later SELECT can see
-- changes that another transaction committed in between.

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

-- When A updated the row, PostgreSQL took a **row lock**. Another transaction
-- that wants to change that row must wait until A commits or rolls back.

-- A changed account 1, but A hasn't committed. A might still ROLLBACK, and
-- then its change would disappear. So Postgres doesn't know yet which
-- version of the row is real: the old 10000, or A's 2000.

-- If B could change the row now, it might build on a change that's about to
-- vanish. Postgres won't allow that.

-- The lock blocks other writes to account 1; it doesn't lock Jenny's row.
-- A plain SELECT can still read account 1 and see 10000, because A's change
-- isn't committed. The lock lasts until A commits or rolls back.

-- [A] See it for yourself. Ask Postgres who is waiting on whom:
SELECT pg_backend_pid() AS my_pid;
SELECT pid, pg_blocking_pids(pid) AS waiting_for, wait_event_type,
      query
FROM pg_stat_activity
WHERE datname = current_database() AND pid <> pg_backend_pid();
-- In B's row, `waiting_for` shows A's process ID and `wait_event_type` is `Lock`.


-- [A] ATM A commits. B's UPDATE unblocks: UPDATE 1.
COMMIT;

-- [B] ATM B files its receipt and commits too
INSERT INTO receipts (request_id, account_id, amount_cents) VALUES ('ATM-B-1', 1, 8000);
COMMIT;

-- [A] Still lost
SELECT balance_cents FROM accounts WHERE id = 1;           -- 2000
SELECT count(*), sum(amount_cents) FROM receipts;          -- 2 | 16000
-- The lock made B wait, but B then wrote the number it had calculated from
-- the earlier balance. That balance was current when B read it, but became
-- stale after A committed. The lock can't update B's earlier calculation.
-- Read Committed doesn't protect a calculation made from an earlier read.


-- Part 3 · The fix inside the database: an atomic conditional UPDATE ---------

-- What were the ATMs doing? Each read the balance, calculated 2000, and
-- stored it in `new_balance` before writing it back. That's a common pattern
-- in application code: read a value, calculate, then save the result. Here,
-- though, both calculations used the same $100 balance. B's stored result
-- didn't change when A withdrew money.

-- What if we let PostgreSQL check the balance and subtract $80 in the same
-- UPDATE? Instead of writing a saved number, each ATM asks the database to
-- subtract from the current balance, but only if there is enough money.

-- [A] Reset
\i workshop/trip/reset.sql

-- [A] ATM A: calculate and check inside one statement
-- PREDICT: if both ATMs try this update, can they both withdraw $80 from
-- the $100 account?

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
-- 10000. Here it comes at the READ. B's locking read waits until A is done,
-- then reads the updated balance instead of calculating from the old one.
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


-- Part 5 · Try again with Repeatable Read -------------------------------------

-- Another approach is to change the transaction's isolation level. Let's
-- repeat Part 2 using Repeatable Read instead of the default, Read Committed.
-- PostgreSQL takes a snapshot at the transaction's first query; later queries
-- see that same snapshot, plus the transaction's own changes.

-- If another transaction changes and commits a row after that snapshot,
-- PostgreSQL rejects an attempt to update that row. The transaction must be
-- rolled back and retried. This doesn't prevent every concurrency problem.

-- Both ATMs will read $100 and calculate $20. A writes first; B waits. When A
-- commits, will B's update succeed as it did under Read Committed?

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

-- What to take away ----------------------------------------------------------

-- A lost update can happen when two transactions calculate from the same
-- balance and later write their saved results. A row lock on the write alone
-- doesn't refresh an earlier calculation.

-- To avoid it, calculate and check in one UPDATE, or lock the row before
-- reading it and calculating. Both approaches let the second withdrawal see
-- that the remaining balance is too low.

-- Repeatable Read rejects the conflicting update instead. The application
-- must roll back and retry the whole transaction using a fresh snapshot.
