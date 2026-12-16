-- ============================================================================
-- Exercise 2 · Lost updates: when BEGIN and COMMIT aren't enough
-- ============================================================================
-- Terminals: A and B (ATM A and ATM B).   Time: 25–30 min.   Level: introductory.
-- Your account has $200. In the first examples, two ATMs each withdraw $150. The app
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
-- At this level, each `SELECT` sees data committed before that `SELECT` began,
-- as well as changes made by its own transaction. A later `SELECT` can see
-- changes that another transaction committed in between.

-- First, let's see a later `SELECT` find a change committed by another
-- connection. A will stay in the same transaction for both reads.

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

-- PREDICT: A is still in the same transaction. What balance will it read now?

-- [A] Read the balance again, then end the transaction
SELECT balance FROM accounts WHERE id = 1;
COMMIT;
--  balance
-- ---------
--      50

-- A's second `SELECT` sees B's committed change, even though A's transaction
-- began before B made it. Next we'll see why this doesn't necessarily prevent
-- lost updates.

-- Part 2 · Two ATMs, one balance ----------------------------------------------

-- [A] Reset the bank for the ATM example
\i workshop/trip/reset.sql

-- The account has $200. Each ATM tries to withdraw $150: it reads the balance,
-- calculates a new balance in application code, and stores it before writing
-- it back. We'll use psql to act out what the application does.

-- [A] ATM A opens a transaction, reads, calculates
BEGIN;
SELECT balance - 150 AS new_balance FROM accounts WHERE id = 1 \gset
\echo ATM A will write :new_balance
-- → ATM A will write 50

-- Here psql plays the application: `\gset` stores the result in a variable,
-- `\echo` displays it, and `:new_balance` uses it.

-- [B] ATM B opens a transaction, reads, calculates
BEGIN;
SELECT balance - 150 AS new_balance FROM accounts WHERE id = 1 \gset
\echo ATM B will write :new_balance
-- → ATM B will write 50 (A hasn't written anything yet)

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
INSERT INTO receipts (request_id, account_id, amount) VALUES ('ATM-B-1', 1, 150);
COMMIT;

-- [A] What happened?
SELECT balance FROM accounts WHERE id = 1;           -- 50
SELECT count(*), sum(amount) FROM receipts;          -- 2 | 300
-- The lock made B wait, but B then wrote the number it had calculated from
-- the earlier balance, replacing A's update. This is a *lost update*.
-- That balance was current when B read it, but became
-- stale after A committed. The lock can't update B's earlier calculation.
-- Read Committed doesn't protect a calculation made from an earlier read.


-- Part 3 · Update the current balance -----------------------------------------

-- What were the ATMs doing? Each read the balance, calculated 50, and
-- stored it in `new_balance` before writing it back. That's a common pattern
-- in application code: read a value, calculate, then save the result. Here,
-- though, both calculations used the same $200 balance. B's stored result
-- didn't change when A withdrew money.

-- What if each ATM asks PostgreSQL to subtract $150 from the current balance,
-- instead of writing a number calculated from an earlier read? Like the updates
-- in the all-or-nothing lessons, this `UPDATE` is atomic. It also calculates the new balance
-- within the statement, using the current balance rather than a value saved
-- from an earlier read.

-- [A] Reset
\i workshop/trip/reset.sql

-- [A] ATM A: subtract from the current balance
-- PREDICT: if both ATMs try this update, can they both withdraw $150 from
-- the $200 account?

BEGIN;
UPDATE accounts SET balance = balance - 150
WHERE id = 1
RETURNING balance;                                   -- 50, UPDATE 1

-- [B] ⏳ ATM B: same statement. Blocks on the row lock.
BEGIN;
UPDATE accounts SET balance = balance - 150
WHERE id = 1
RETURNING balance;

-- [A] ATM A files its receipt and commits. B unblocks and gets an error.
INSERT INTO receipts (request_id, account_id, amount) VALUES ('ATM-A-1', 1, 150);
COMMIT;
-- B: ERROR:  new row for relation "accounts" violates check constraint "accounts_balance_check"
-- DETAIL:  Failing row contains (1, You, -100).

-- B's update tries to subtract $150 from the remaining $50. The balance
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

-- Section · Lock before checking ----------------------------------------------

-- We need to coordinate the check and withdrawal. Each ATM can first lock the
-- same account row with `SELECT ... FOR UPDATE`, then check the receipts.
-- The second ATM's locking read waits until the first transaction ends. This
-- works only if every withdrawal uses `FOR UPDATE` before checking: a plain
-- `SELECT` still reads without waiting.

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
-- The lock makes the checks take turns. Plain reads can still proceed.


-- Part 5 · Repeatable Read and retries -------------------------------------

-- Section · A summary caught between two reads --------------------------------

-- A bank summary reads your balance and Jenny's in separate queries, then adds
-- them together. A transfer between the accounts shouldn't change their total.
-- Under Read Committed, can a transfer between the reads change the result?

-- [A] Reset the bank
\i workshop/trip/reset.sql

-- [A] Start the summary and remember your balance
BEGIN;
SELECT balance AS yours FROM accounts WHERE id = 1 \gset
\echo Your balance: :yours
-- → Your balance: 200

-- [B] Transfer $80 to Jenny and commit
BEGIN;
UPDATE accounts SET balance = balance - 80 WHERE id = 1;
UPDATE accounts SET balance = balance + 80 WHERE id = 2;
COMMIT;

-- [A] Read Jenny's balance and add it to the earlier result
SELECT balance AS jenny FROM accounts WHERE id = 2 \gset
SELECT :yours AS yours, :jenny AS jenny, :yours + :jenny AS total;
COMMIT;
--  yours | jenny | total
-- -------+-------+-------
--    200 |   130 |   330

-- The summary combines your old balance with Jenny's new one. It reports $330,
-- even though the total was $250 both before and after the transfer.

-- Section · Lock both accounts ------------------------------------------------

-- We could lock both account rows before reading them. Let's try that.

-- [A] Reset, start the summary, and lock both accounts
\i workshop/trip/reset.sql
BEGIN;
SELECT id, balance FROM accounts WHERE id IN (1, 2) ORDER BY id FOR UPDATE;

-- [B] ⏳ Try the transfer. The first update waits for A's lock.
BEGIN;
UPDATE accounts SET balance = balance - 80 WHERE id = 1;

-- [A] Read both balances and finish the summary
SELECT balance AS yours FROM accounts WHERE id = 1 \gset
SELECT balance AS jenny FROM accounts WHERE id = 2 \gset
SELECT :yours AS yours, :jenny AS jenny, :yours + :jenny AS total;
COMMIT;
--  yours | jenny | total
-- -------+-------+-------
--    200 |    50 |   250

-- [B] The first update has finished. Complete the transfer and commit.
UPDATE accounts SET balance = balance + 80 WHERE id = 2;
COMMIT;

-- The summary was consistent, but the transfer had to wait for it to finish.
-- Can we get a consistent summary without making the transfer wait?

-- Section · A consistent snapshot ---------------------------------------------

-- We can change the transaction's isolation level from Read Committed to
-- Repeatable Read. It uses the same snapshot for each query in the transaction.
-- Let's try the summary again while the transfer runs between its reads.

-- [A] Reset, start a Repeatable Read transaction, and read your balance
\i workshop/trip/reset.sql
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT balance AS yours FROM accounts WHERE id = 1 \gset
\echo Your balance: :yours
-- → Your balance: 200

-- [B] Transfer $80 to Jenny and commit
BEGIN;
UPDATE accounts SET balance = balance - 80 WHERE id = 1;
UPDATE accounts SET balance = balance + 80 WHERE id = 2;
COMMIT;

-- [A] Read Jenny's balance and calculate the total
SELECT balance AS jenny FROM accounts WHERE id = 2 \gset
SELECT :yours AS yours, :jenny AS jenny, :yours + :jenny AS total;
COMMIT;
--  yours | jenny | total
-- -------+-------+-------
--    200 |    50 |   250

-- The summary sees both balances as they were when its first query ran. The
-- transfer committed without waiting, but its changes aren't in this summary.

-- [A] Check the current balances in a new transaction
SELECT id, owner, balance FROM accounts ORDER BY id;
--  id | owner | balance
-- ----+-------+---------
--   1 | You   |     120
--   2 | Jenny |     130

-- Section · When a write conflicts --------------------------------------------

-- A Repeatable Read transaction can also write. If another transaction changes
-- and commits a row after its snapshot, PostgreSQL rejects an attempt to update
-- that row. The transaction must roll back and retry. Let's see this with the
-- two ATMs from the lost-update example.

-- Let's see what happens when the ATMs also write. Both will read $200 and
-- calculate $50. A writes first; B waits. When A commits, will B's update
-- succeed as it did under Read Committed?

-- [A] Reset
\i workshop/trip/reset.sql

-- [A] ATM A
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT balance - 150 AS new_balance FROM accounts WHERE id = 1 \gset
\echo ATM A calculated :new_balance

-- [B] ATM B
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT balance - 150 AS new_balance FROM accounts WHERE id = 1 \gset
\echo ATM B calculated :new_balance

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
SELECT balance - 150 AS new_balance FROM accounts WHERE id = 1 \gset
\echo ATM B would write :new_balance
-- → ATM B would write -100: negative, so the app declines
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
-- Next: what happens when PostgreSQL crashes? [Lesson 3](/03-wal/)
-- explores the write-ahead log and crash recovery.
