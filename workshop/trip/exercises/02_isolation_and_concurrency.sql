-- ============================================================================
-- Exercise 2 · Lost updates: when BEGIN and COMMIT aren't enough
-- ============================================================================
-- Terminals: A and B (ATM A and ATM B).   Time: 25–30 min.   Level: introductory.
-- Your account has $200. Two ATMs try to withdraw money. The app
-- reads the balance, works out the new balance in application code, and
-- writes that number back. Each ATM also files a receipt.
--
-- This lesson uses two connections, named A and B. If your connections from
-- the previous lessons are still open, type `\q` in each to return to your regular
-- terminals. Then, from the project directory, run the A command in one
-- terminal and the B command in another. Choose the commands for your system.
--
-- Each prompt shows its name and PostgreSQL process ID, for example
-- `A[123]=#` or `B[456]=#`. Your numbers will be different.
--
-- Shape of every step:  -- [terminal] what happens.  ⏳ = this step blocks.

-- [Shell] macOS: open session A
--   $ workshop/trip/psql.sh A

-- [Shell] macOS: open session B in another terminal
--   $ workshop/trip/psql.sh B

-- [Shell] Windows PowerShell: open session A
--   $ ./workshop/trip/psql.cmd A

-- [Shell] Windows PowerShell: open session B in another terminal
--   $ ./workshop/trip/psql.cmd B



-- Part 1 · What can a transaction see? ---------------------------------------

-- An *isolation level* controls what a transaction can see when other
-- transactions are running. PostgreSQL's default is called Read Committed.
-- At this level, each `SELECT` sees data committed before it began, as well as
-- changes made by its own transaction. If another transaction commits a change,
-- the next `SELECT` can see it, even within the same transaction.

-- Let's see this in action.

-- [A] Reset the bank
\i workshop/trip/reset.sql

-- [A] Start a transaction and read the balance
BEGIN;
SELECT balance FROM accounts WHERE id = 1;
--  balance
-- ---------
--     200

-- [B] Withdraw $150
-- B is not in an explicit transaction, so this statement commits on its own.

UPDATE accounts SET balance = balance - 150 WHERE id = 1;
SELECT balance FROM accounts WHERE id = 1;
--  balance
-- ---------
--      50

-- PREDICT: A is still in the same transaction. What balance will it read now?

-- [A] Read the balance again
SELECT balance FROM accounts WHERE id = 1;
--  balance
-- ---------
--      50

-- A's second `SELECT` sees B's committed change, even though A's transaction
-- began before B made it.

-- [A] End the transaction
COMMIT;

-- Next we'll see why this doesn't necessarily prevent lost updates.

-- Part 2 · Two ATMs, one balance ----------------------------------------------

-- [A] Reset the bank for the ATM example
\i workshop/trip/reset.sql

-- The account has $200. ATM A tries to withdraw $150, and ATM B tries to
-- withdraw $100. Each reads the balance, calculates a new balance in
-- application code, and stores it before writing it back. We'll use psql to
-- act out what the application does.

-- [A] ATM A opens a transaction, reads, calculates
BEGIN;
SELECT balance - 150 AS new_balance FROM accounts WHERE id = 1 \gset
\echo ATM A will set the balance to :new_balance
-- → ATM A will set the balance to 50

-- Here psql plays the application: `\gset` stores the result in a variable,
-- `\echo` displays it, and `:new_balance` uses it.

-- [B] ATM B opens a transaction, reads, calculates
BEGIN;
SELECT balance - 100 AS new_balance FROM accounts WHERE id = 1 \gset
\echo ATM B will set the balance to :new_balance
-- → ATM B will set the balance to 100 (A hasn't written anything yet)

-- [A] ATM A writes
UPDATE accounts SET balance = :new_balance WHERE id = 1;   -- UPDATE 1
INSERT INTO receipts (request_id, account_id, amount) VALUES ('ATM-A-1', 1, 150);

-- PREDICT: B now writes. Will it wait? Will it fail when A commits?

-- [B] ⏳ ATM B writes. Blocks: A holds the row lock.
UPDATE accounts SET balance = :new_balance WHERE id = 1;

-- When A updated the row, PostgreSQL automatically took a **row lock** on account 1. Another transaction
-- that wants to change that row **must wait until A commits or rolls back**.

-- A changed account 1, but A hasn't committed. A might still ROLLBACK, and
-- then its change would disappear. So Postgres doesn't know yet which
-- version of the row is real: the old 200, or A's 50.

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
INSERT INTO receipts (request_id, account_id, amount) VALUES ('ATM-B-1', 1, 100);
COMMIT;

-- [A] What happened?
SELECT balance FROM accounts WHERE id = 1;           -- 100
SELECT count(*), sum(amount) FROM receipts;          -- 2 | 250
-- The lock made B wait, but B then wrote the number it had calculated from
-- the earlier balance, replacing A's $50 balance with $100. This is a *lost update*.
-- B calculated and saved $100 before it waited. When A commits, B still has
-- that saved value—it isn't recalculated from the new balance.
-- Read Committed doesn't protect a calculation made from an earlier read.


-- Part 3 · Update the current balance -----------------------------------------

-- What were the ATMs doing? Each read the balance, calculated a new value, and
-- stored it in `new_balance` before writing it back. That's a common pattern
-- in application code: read a value, calculate, then save the result. Here,
-- though, both calculations used the same $200 balance. B's stored result
-- didn't change when A withdrew money.

-- What if each ATM asks PostgreSQL to subtract its withdrawal from the current balance,
-- instead of writing a number calculated from an earlier read? Like the updates
-- in the all-or-nothing lessons, this `UPDATE` is atomic. It also calculates the new balance
-- within the statement, using the current balance rather than a value saved
-- from an earlier read.

-- [A] Reset
\i workshop/trip/reset.sql

-- [A] ATM A: subtract from the current balance
-- PREDICT: can A withdraw $150 and B withdraw $100 from the $200 account?

BEGIN;
UPDATE accounts SET balance = balance - 150
WHERE id = 1
RETURNING balance;                                   -- 50, UPDATE 1

-- [B] ⏳ ATM B: subtract $100. Blocks on the row lock.
BEGIN;
UPDATE accounts SET balance = balance - 100
WHERE id = 1
RETURNING balance;

-- [A] ATM A files its receipt and commits. B unblocks and gets an error.
INSERT INTO receipts (request_id, account_id, amount) VALUES ('ATM-A-1', 1, 150);
COMMIT;
-- B: ERROR:  new row for relation "accounts" violates check constraint "accounts_balance_check"
-- DETAIL:  Failing row contains (1, You, -50).

-- B's update tries to subtract $100 from the remaining $50. The balance
-- constraint rejects the negative result, so B's transaction has failed.

-- [B] Roll back. The app declines the withdrawal: no receipt, no cash.
ROLLBACK;

-- [A] Correct
SELECT balance FROM accounts WHERE id = 1;           -- 50
SELECT count(*), sum(amount) FROM receipts;          -- 1 | 150
-- After the wait, PostgreSQL applies B's update to the current $50 balance.
-- The result would be negative, so the constraint rejects the update.


-- Part 4 · Lock the row before checking the daily limit ----------------------

-- Section · Two checks, one limit ---------------------------------------------

-- For this example, the bank has a $100 daily withdrawal limit. The account has $200, so
-- it can afford two $80 withdrawals, but together they exceed the daily limit.
-- The app checks today's receipts before it approves a withdrawal.
-- We'll play the app and decide whether to proceed after each check.

-- [A] Reset the bank
\i workshop/trip/reset.sql

-- [A] ATM A checks today's total
BEGIN;
SELECT COALESCE(sum(amount), 0) AS withdrawn_today FROM receipts
WHERE account_id = 1 AND created_at >= CURRENT_DATE AND created_at < CURRENT_DATE + INTERVAL '1 day';
--  withdrawn_today
-- -----------------
--                0

-- [B] ATM B checks before A records a withdrawal
BEGIN;
SELECT COALESCE(sum(amount), 0) AS withdrawn_today FROM receipts
WHERE account_id = 1 AND created_at >= CURRENT_DATE AND created_at < CURRENT_DATE + INTERVAL '1 day';
--  withdrawn_today
-- -----------------
--                0

-- Both checks say $80 is within the limit. Each app decides to proceed.

-- [A] ATM A withdraws, records the receipt, and commits
UPDATE accounts SET balance = balance - 80 WHERE id = 1;
INSERT INTO receipts (request_id, account_id, amount) VALUES ('ATM-A-1', 1, 80);
COMMIT;

-- [B] ATM B proceeds based on its earlier check
UPDATE accounts SET balance = balance - 80 WHERE id = 1;
INSERT INTO receipts (request_id, account_id, amount) VALUES ('ATM-B-1', 1, 80);
COMMIT;

-- [A] Check the result
SELECT balance FROM accounts WHERE id = 1;                 -- 40
SELECT count(*), sum(amount) FROM receipts;                -- 2 | 160
-- Both withdrawals were affordable, but together they exceeded the $100
-- daily limit. The balance constraint doesn't check the receipts.

-- The app could instead check the total after inserting the receipt but before
-- `COMMIT`, and roll back if it exceeds the limit. But there's another way to
-- check the limit before making any changes.

-- Section · Lock before checking ----------------------------------------------

-- Each ATM can first lock the same account row, *then* check the receipts.
-- The second ATM's locking read waits until the first transaction ends. We can
-- do this with `SELECT ... FOR UPDATE`.
--
-- This works only if every withdrawal uses `FOR UPDATE` before checking: a
-- plain `SELECT` still reads without waiting.

-- [A] Reset and try again
\i workshop/trip/reset.sql

-- [A] Lock the account, then check today's total
BEGIN;
SELECT balance FROM accounts WHERE id = 1 FOR UPDATE;
SELECT COALESCE(sum(amount), 0) AS withdrawn_today FROM receipts
WHERE account_id = 1 AND created_at >= CURRENT_DATE AND created_at < CURRENT_DATE + INTERVAL '1 day';
--  withdrawn_today
-- -----------------
--                0

-- [B] ⏳ Try to lock the same account. This waits for A.
BEGIN;
SELECT balance FROM accounts WHERE id = 1 FOR UPDATE;

-- [A] Withdraw $80, record the receipt, and commit
UPDATE accounts SET balance = balance - 80 WHERE id = 1;
INSERT INTO receipts (request_id, account_id, amount) VALUES ('ATM-A-1', 1, 80);
COMMIT;

-- [B] The lock is acquired. Now check today's total.
SELECT COALESCE(sum(amount), 0) AS withdrawn_today FROM receipts
WHERE account_id = 1 AND created_at >= CURRENT_DATE AND created_at < CURRENT_DATE + INTERVAL '1 day';
--  withdrawn_today
-- -----------------
--               80

-- Another $80 would exceed the $100 limit, so the app declines and rolls back.
ROLLBACK;

-- [A] Check the result
SELECT balance FROM accounts WHERE id = 1;                 -- 120
SELECT count(*), sum(amount) FROM receipts;                -- 1 | 80
-- The limit is application logic; PostgreSQL doesn't enforce it automatically.
-- Locking is one way to make the checks take turns. Plain reads can still proceed.


-- Part 5 · Repeatable Read and retries -------------------------------------

-- Section · Lock the account -------------------------------------------------

-- Imagine a daily report that reads the balance, a withdrawal summary, and
-- batches of receipts in separate queries. Withdrawals can happen while the
-- report runs, but its results should describe the same point in time.
--
-- We'll use a simplified report: one query reads the balance and another reads
-- today's withdrawal total. We could read both values in one SQL statement,
-- which gets a consistent snapshot under Read Committed. For a report that
-- needs separate queries, one way to keep them consistent is to lock the
-- account row before reading.

-- [A] Reset, start the report, and lock the account
\i workshop/trip/reset.sql
BEGIN;
SELECT balance, statement_timestamp() AS report_started_at
FROM accounts WHERE id = 1 FOR UPDATE;
--  balance |       report_started_at
-- ---------+-------------------------------
--      200 | 2026-12-15 10:00:00-05   ← example; your time will differ

-- `report_started_at` records when the report's first query began. We'll use
-- it to distinguish this report from changes that happen later.

-- [B] ⏳ Try to withdraw $80. The update waits for A's lock.
BEGIN;
UPDATE accounts SET balance = balance - 80 WHERE id = 1;

-- [A] Read today's withdrawal total and finish the report
SELECT COALESCE(sum(amount), 0) AS withdrawn_today FROM receipts
WHERE account_id = 1 AND created_at >= CURRENT_DATE AND created_at < CURRENT_DATE + INTERVAL '1 day';
COMMIT;
--  withdrawn_today
-- -----------------
--                0

-- The report shows a $200 balance and $0 withdrawn today.

-- [B] The update has finished. Record the withdrawal and commit.
INSERT INTO receipts (request_id, account_id, amount) VALUES ('ATM-B-1', 1, 80);
COMMIT;

-- The report was consistent, but the withdrawal had to wait for it to finish.
-- Some reports can take a long time. Withdrawals from this account would be
-- blocked until the report ends!

-- Saving the balance in a variable wouldn't keep the later receipts query
-- consistent with it.

-- Can we get a consistent report without making the withdrawal wait?

-- Section · A consistent snapshot ---------------------------------------------

-- We can change the transaction's isolation level from Read Committed to
-- Repeatable Read. It uses the same snapshot for each query in the transaction.
-- Let's try the report again while a withdrawal runs between its reads.

-- [A] Reset, start a Repeatable Read report, and read the balance
\i workshop/trip/reset.sql
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT balance, statement_timestamp() AS report_started_at
FROM accounts WHERE id = 1;
--  balance |       report_started_at
-- ---------+-------------------------------
--      200 | 2026-12-15 10:05:00-05   ← example; your time will differ

-- [B] Withdraw $80, record the receipt, and commit
BEGIN;
UPDATE accounts SET balance = balance - 80 WHERE id = 1;
INSERT INTO receipts (request_id, account_id, amount) VALUES ('ATM-B-1', 1, 80);
COMMIT;
SELECT clock_timestamp() AS checked_after_commit;
-- checked_after_commit is the time this query ran, just after B committed.

-- [A] Read today's withdrawal total and finish the report
SELECT COALESCE(sum(amount), 0) AS withdrawn_today FROM receipts
WHERE account_id = 1 AND created_at >= CURRENT_DATE AND created_at < CURRENT_DATE + INTERVAL '1 day';
COMMIT;
--  withdrawn_today
-- -----------------
--                0

-- The report shows the $200 balance and $0 withdrawn from its snapshot. B's
-- withdrawal committed without waiting, after the report's first query began,
-- so it isn't in this report. The timestamp is the query's start time, not an
-- exact timestamp of the database snapshot.

-- [A] Check the current balance and withdrawal total
SELECT balance FROM accounts WHERE id = 1;
SELECT sum(amount) AS withdrawn_today FROM receipts
WHERE account_id = 1 AND created_at >= CURRENT_DATE AND created_at < CURRENT_DATE + INTERVAL '1 day';
--  balance
-- ---------
--      120
--  withdrawn_today
-- -----------------
--               80

-- A new transaction sees the $120 balance and the $80 withdrawal. The earlier
-- report was consistent at the time of its snapshot.

-- Section · When a write conflicts --------------------------------------------

-- A Repeatable Read transaction can also write. If another transaction changes
-- and commits a row after its snapshot, PostgreSQL rejects an attempt to update
-- that row. The transaction must roll back and retry. Let's see this with the
-- two ATMs from the lost-update example.

-- Both ATMs read $200. A calculates $50; B calculates $100. A writes first;
-- B waits. When A commits, will B's update succeed as it did under Read
-- Committed?

-- [A] Reset
\i workshop/trip/reset.sql

-- [A] ATM A
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT balance - 150 AS new_balance FROM accounts WHERE id = 1 \gset
\echo ATM A will set the balance to :new_balance
-- → ATM A will set the balance to 50

-- [B] ATM B
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT balance - 100 AS new_balance FROM accounts WHERE id = 1 \gset
\echo ATM B will set the balance to :new_balance
-- → ATM B will set the balance to 100

-- [A] ATM A writes
UPDATE accounts SET balance = :new_balance WHERE id = 1;
INSERT INTO receipts (request_id, account_id, amount) VALUES ('ATM-A-1', 1, 150);

-- [B] ⏳ ATM B writes. Blocks on the row lock, as before.
UPDATE accounts SET balance = :new_balance WHERE id = 1;

-- [A] ATM A commits. This time B gets an error instead of UPDATE 1:
COMMIT;
-- B: ERROR:  could not serialize access due to concurrent update   (SQLSTATE 40001)

-- [B] B's transaction is dead. End it; the app would retry from BEGIN.
ROLLBACK;

-- [B] The retry reads the new balance, so it is declined
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT balance - 100 AS new_balance FROM accounts WHERE id = 1 \gset
\echo ATM B would set the balance to :new_balance
-- → ATM B would set the balance to -50: negative, so the app declines
ROLLBACK;

-- [A] Correct
SELECT balance FROM accounts WHERE id = 1;           -- 50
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
-- Next: what happens when PostgreSQL crashes? [Lesson 3](/lessons/commit-and-crash/)
-- explores the write-ahead log and crash recovery.
