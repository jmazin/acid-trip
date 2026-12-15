-- ============================================================================
-- Exercise 2 · Lost updates: when BEGIN and COMMIT aren't enough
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


-- Part 1 · What can a transaction see? ---------------------------------------

-- An *isolation level* controls what a transaction can see when other
-- transactions are running. PostgreSQL's default is called Read Committed.
-- At this level, each `SELECT` sees data committed before that `SELECT` began,
-- as well as changes made by its own transaction. A later `SELECT` can see
-- changes that another transaction committed in between.

-- First, let's see a later `SELECT` find a change committed by another
-- connection. B will stay in the same transaction for both reads.

-- [A] Reset the bank
\i workshop/trip/reset.sql

-- [B] Start a transaction and read the balance
BEGIN;
SELECT balance_cents FROM accounts WHERE id = 1;
--  balance_cents
-- ---------------
--          10000

-- [A] Withdraw $80
-- A is not in an explicit transaction, so this statement commits on its own.

UPDATE accounts SET balance_cents = balance_cents - 8000 WHERE id = 1;

-- PREDICT: B is still in the same transaction. What balance will it read now?

-- [B] Read the balance again, then end the transaction
SELECT balance_cents FROM accounts WHERE id = 1;
--  balance_cents
-- ---------------
--           2000

COMMIT;

-- B's second `SELECT` sees A's committed change, even though B's transaction
-- began before A made it. Now let's see why this doesn't necessarily prevent
-- lost updates.

-- Part 2 · Two ATMs, one balance --------------------------------------------

-- [A] Reset the bank for the ATM example
\i workshop/trip/reset.sql

-- Each ATM will read the balance, calculate the new balance and store it
-- before writing it back.

-- [A] ATM A opens a transaction, reads, calculates
BEGIN;
SELECT balance_cents - 8000 AS new_balance FROM accounts WHERE id = 1 \gset
\echo ATM A will write :new_balance
-- → ATM A will write 2000

-- Here psql plays the application: `\gset` stores the result in a variable,
-- `\echo` displays it, and `:new_balance` uses it.

-- [B] ATM B opens a transaction, reads, calculates
BEGIN;
SELECT balance_cents - 8000 AS new_balance FROM accounts WHERE id = 1 \gset
\echo ATM B will write :new_balance
-- → ATM B will write 2000 (A hasn't written anything yet)

-- [A] ATM A writes. This takes a *row lock* on account 1.
UPDATE accounts SET balance_cents = :new_balance WHERE id = 1;   -- UPDATE 1
INSERT INTO receipts (request_id, account_id, amount_cents) VALUES ('ATM-A-1', 1, 8000);

-- When A updated the row, PostgreSQL automatically took a **row lock**. Another transaction
-- that wants to change that row **must wait until A commits or rolls back**.

-- PREDICT: B now writes. Will it wait? Will it fail when A commits?

-- [B] ⏳ ATM B writes. Blocks: A holds the row lock.
UPDATE accounts SET balance_cents = :new_balance WHERE id = 1;

-- A changed account 1, but A hasn't committed. A might still ROLLBACK, and
-- then its change would disappear. So Postgres doesn't know yet which
-- version of the row is real: the old 10000, or A's 2000.

-- If B could change the row now, it might build on a change that's about to
-- vanish. Postgres won't allow that.

-- The lock blocks other *writes* to account 1 until A commits or rolls back.

-- [A] See it for yourself. Ask Postgres who is waiting on whom:
SELECT pg_backend_pid() AS my_pid;
SELECT pid, pg_blocking_pids(pid) AS waiting_for, wait_event_type,
      query
FROM pg_stat_activity
WHERE datname = current_database() AND pid <> pg_backend_pid();
-- In B's row, `waiting_for` shows A's process ID and `wait_event_type` is `Lock`.


-- [A] ATM A commits. B's `UPDATE` unblocks: UPDATE 1.
COMMIT;

-- [B] ATM B files its receipt and commits too
INSERT INTO receipts (request_id, account_id, amount_cents) VALUES ('ATM-B-1', 1, 8000);
COMMIT;

-- [A] What happened?
SELECT balance_cents FROM accounts WHERE id = 1;           -- 2000
SELECT count(*), sum(amount_cents) FROM receipts;          -- 2 | 16000
-- The lock made B wait, but B then wrote the number it had calculated from
-- the earlier balance, replacing A's update. This is a *lost update*.
-- That balance was current when B read it, but became
-- stale after A committed. The lock can't update B's earlier calculation.
-- Read Committed doesn't protect a calculation made from an earlier read.


-- Part 3 · Update using the current balance ---------

-- What were the ATMs doing? Each read the balance, calculated 2000, and
-- stored it in `new_balance` before writing it back. That's a common pattern
-- in application code: read a value, calculate, then save the result. Here,
-- though, both calculations used the same $100 balance. B's stored result
-- didn't change when A withdrew money.

-- What if each ATM asks PostgreSQL to subtract $80 from the current balance,
-- instead of writing a number calculated from an earlier read? This is an
-- *atomic* `UPDATE`: the calculation and update happen in one statement.

-- [A] Reset
\i workshop/trip/reset.sql

-- [A] ATM A: subtract from the current balance
-- PREDICT: if both ATMs try this update, can they both withdraw $80 from
-- the $100 account?

BEGIN;
UPDATE accounts SET balance_cents = balance_cents - 8000
WHERE id = 1
RETURNING balance_cents;                                   -- 2000, UPDATE 1

-- [B] ⏳ ATM B: same statement. Blocks on the row lock.
BEGIN;
UPDATE accounts SET balance_cents = balance_cents - 8000
WHERE id = 1
RETURNING balance_cents;

-- [A] ATM A files its receipt and commits. B unblocks and gets an error.
INSERT INTO receipts (request_id, account_id, amount_cents) VALUES ('ATM-A-1', 1, 8000);
COMMIT;
-- B: ERROR:  new row for relation "accounts" violates check constraint "accounts_balance_cents_check"
-- DETAIL:  Failing row contains (1, You, -6000).

-- B's update tries to subtract $80 from the remaining $20. The balance
-- constraint rejects the negative result, so B's transaction has failed.

-- [B] Roll back. The app declines the withdrawal: no receipt, no cash.
ROLLBACK;

-- [A] Correct
SELECT balance_cents FROM accounts WHERE id = 1;           -- 2000
SELECT count(*), sum(amount_cents) FROM receipts;          -- 1 | 8000
-- After the wait, PostgreSQL applies B's update to the current $20 balance.
-- The result would be negative, so the constraint rejects the update.


-- Part 4 · Lock the row before reading ------

-- The atomic `UPDATE` in Part 3 protects the balance. But suppose the bank
-- also has a daily withdrawal limit. The app needs to check today's
-- withdrawals as well as the balance before deciding whether to proceed.
-- Under Read Committed, two ATMs can both see the same total before either
-- withdrawal commits, because their checks don't wait for each other.
--
-- One option is for each ATM to lock the account row *before checking* the
-- daily total. We won't implement that limit here, but we'll use the account
-- balance to demonstrate how locking before a check works.

-- We can say "read this row and lock it, because I'm about to change it"
-- with `SELECT ... FOR UPDATE`. Taking the lock before doing the work is
-- called *pessimistic locking*.
-- In Part 2 the lock came at the WRITE, after both ATMs had already read
-- 10000. Here it comes at the READ. B's locking read waits until A is done,
-- then reads the updated balance instead of calculating from the old one.
--
-- Catch: only other locking reads and writes wait. A plain `SELECT` still
-- reads straight through. Every code path that reads-then-writes this row
-- has to use `SELECT ... FOR UPDATE`, or the lost update comes back.

-- [A] Reset
\i workshop/trip/reset.sql

-- [A] ATM A reads WITH a row lock, then calculates
BEGIN;
SELECT balance_cents - 8000 AS new_balance
FROM accounts WHERE id = 1 FOR UPDATE \gset
\echo ATM A calculated :new_balance
-- → ATM A calculated 2000

-- [B] ⏳ ATM B tries the same locking read. Blocks, before it has read anything.
BEGIN;
SELECT balance_cents - 8000 AS new_balance
FROM accounts WHERE id = 1 FOR UPDATE \gset
\echo ATM B calculated :new_balance

-- [A] ATM A calculated 2000, so write, file the receipt, and commit.
UPDATE accounts SET balance_cents = :new_balance WHERE id = 1;
INSERT INTO receipts (request_id, account_id, amount_cents) VALUES ('ATM-A-1', 1, 8000);
COMMIT;

-- [B] B's read has now returned and displays the result.
-- → ATM B calculated -6000
-- The result is negative, so the app declines the withdrawal.
ROLLBACK;

-- [A] Correct again
SELECT balance_cents FROM accounts WHERE id = 1;           -- 2000
SELECT count(*), sum(amount_cents) FROM receipts;          -- 1 | 8000


-- Part 5 · Repeatable Read and retries -------------------------------------

-- `SELECT ... FOR UPDATE` locks the rows it reads. But sometimes an app just
-- needs a consistent view without locking rows. Imagine an account summary
-- that reads the balance and withdrawal history in separate queries. It
-- doesn't update the account, so it doesn't need `FOR UPDATE`. Under Read
-- Committed, a withdrawal could commit between those queries, so the history
-- could include a withdrawal that the balance doesn't reflect.
--
-- Another approach is to use a different isolation level: Repeatable Read.
-- PostgreSQL takes a snapshot at the transaction's first query. Later queries
-- in the transaction see that same snapshot, plus the transaction's own changes. The summary can read a
-- consistent view while other transactions continue to make changes.
--
-- However, if another transaction changes and commits a row after the snapshot,
-- PostgreSQL **rejects an attempt to update that row**. The transaction must be
-- rolled back and retried. Repeatable Read doesn't prevent every concurrency
-- problem.

-- Let's return to the ATMs to see what happens when transactions also write.
-- Both will read $100 and calculate $20. A writes first; B waits. When A
-- commits, will B's update succeed as it did under Read Committed?

-- [A] Reset
\i workshop/trip/reset.sql

-- [A] ATM A
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT balance_cents - 8000 AS new_balance FROM accounts WHERE id = 1 \gset
\echo ATM A calculated :new_balance

-- [B] ATM B
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT balance_cents - 8000 AS new_balance FROM accounts WHERE id = 1 \gset
\echo ATM B calculated :new_balance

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
--
-- * Under Read Committed, a later `SELECT` can see changes committed since
--   an earlier one, even within the same transaction.
-- * A lost update can happen when two transactions calculate from the same
--   balance and write their saved results. A lock taken at the write doesn't
--   refresh an earlier calculation.
-- * An atomic `UPDATE` can calculate from the current balance. Alternatively,
--   `SELECT ... FOR UPDATE` can lock the row before reading and calculating.
-- * Repeatable Read provides a consistent snapshot across queries. In this
--   example, it rejects the conflicting update; the application must roll
--   back and retry the whole transaction with a fresh snapshot.
--
-- Next: what happens when PostgreSQL crashes? [Lesson 3](/trip/03-wal/)
-- explores the write-ahead log and crash recovery.
