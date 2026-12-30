-- ============================================================================
-- Exercise 2 · Isolation and concurrency
-- ============================================================================
-- Terminals: A and B (two concurrent sessions).   Time: 25–30 min.   Level: introductory.
-- We'll explore concurrent updates, row locks, and transaction isolation.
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



-- Part 3 · A report that doesn't add up ----------------------------------------------------

-- The bank wants a report showing your balance and how much you've withdrawn
-- today. It needs two queries. What if you use an ATM between them?

-- [A] Reset the bank, start the report, and read the balance
\i workshop/trip/reset.sql
BEGIN;
SELECT balance FROM accounts WHERE id = 1;
--  balance
-- ---------
--      200

-- [B] Withdraw $80, record the receipt, and commit
BEGIN;
UPDATE accounts SET balance = balance - 80 WHERE id = 1;
INSERT INTO receipts (request_id, account_id, amount) VALUES ('ATM-B-1', 1, 80);
COMMIT;

-- PREDICT: A's transaction began before the withdrawal. Will its next query
-- include the $80?

-- [A] Read today's withdrawal total
SELECT COALESCE(sum(amount), 0) AS withdrawn_today FROM receipts
WHERE account_id = 1 AND created_at >= CURRENT_DATE AND created_at < CURRENT_DATE + INTERVAL '1 day';
--  withdrawn_today
-- -----------------
--               80

-- The report says you withdrew $80 and still have $200. That doesn't add up:
-- you started with $200, so you should have $120 left.

-- [A] Read the balance again, then end the transaction
SELECT balance FROM accounts WHERE id = 1;
--  balance
-- ---------
--      120
COMMIT;

-- The same query in the same transaction gave a different answer. The first
-- balance came from before the withdrawal, and the total came from after it.
--
-- A transaction's *isolation level* controls which changes from other
-- transactions it can see. Under PostgreSQL's default, **Read Committed**, a
-- statement doesn't see another transaction's uncommitted changes. Each
-- statement gets a fresh look at what's been committed, even in the middle of
-- a transaction. B committed between A's queries, so A's later queries saw
-- the withdrawal.
--
-- That's often fine, but this report needs both queries to describe the same
-- moment. How can we do that?


-- Part 4 · A report that stays consistent ----------------------------------

-- Our report mixed a balance from before a withdrawal with a total from after
-- it. We could combine these two queries into one statement, but real reports
-- may need many. We need another way to make them agree.

-- Section · Lock the account -------------------------------------------------

-- We already have one tool that might help. If the report locks the account row
-- with `SELECT ... FOR UPDATE`, the withdrawal can't change the balance until
-- the report finishes.

-- [A] Reset, start the report, and lock the account
\i workshop/trip/reset.sql
BEGIN;
SELECT balance FROM accounts WHERE id = 1 FOR UPDATE;
--  balance
-- ---------
--      200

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

-- Can we get a consistent report without making the withdrawal wait?

-- Section · A consistent snapshot ---------------------------------------------

-- We can change the transaction's isolation level from **Read Committed** to
-- **Repeatable Read**. It uses the same snapshot for each query in the transaction.
-- Let's try the report again while a withdrawal runs between its reads.

-- [A] Reset, start a Repeatable Read report, and read the balance
\i workshop/trip/reset.sql
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT balance FROM accounts WHERE id = 1;
--  balance
-- ---------
--      200

-- [B] Withdraw $80, record the receipt, and commit
BEGIN;
UPDATE accounts SET balance = balance - 80 WHERE id = 1;
INSERT INTO receipts (request_id, account_id, amount) VALUES ('ATM-B-1', 1, 80);
COMMIT;

-- [A] Read today's withdrawal total and finish the report
SELECT COALESCE(sum(amount), 0) AS withdrawn_today FROM receipts
WHERE account_id = 1 AND created_at >= CURRENT_DATE AND created_at < CURRENT_DATE + INTERVAL '1 day';
COMMIT;
--  withdrawn_today
-- -----------------
--                0

-- The report shows the $200 balance and $0 withdrawn from its snapshot. B's
-- withdrawal committed without waiting, after the report's first query began,
-- so it isn't in this report.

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

-- The report only read data. But what if a **Repeatable Read** transaction tries to
-- change a row that is newer than its snapshot? Let's bring back the two ATMs.

-- Both ATMs read $200. As before, A withdraws $150 and calculates $50; B
-- withdraws $10 and calculates $190. A writes first; B waits. When A commits,
-- will B's update succeed as it did under **Read Committed**?

-- [A] Reset, start a transaction, and read the balance
\i workshop/trip/reset.sql
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT balance FROM accounts WHERE id = 1;
--  balance
-- ---------
--      200

-- [B] Start a transaction and read the balance
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT balance FROM accounts WHERE id = 1;
--  balance
-- ---------
--      200

-- [A] Save A's result and record the withdrawal
UPDATE accounts SET balance = 50 WHERE id = 1;
INSERT INTO receipts (request_id, account_id, amount) VALUES ('ATM-A-1', 1, 150);

-- [B] ⏳ Try to save B's result
UPDATE accounts SET balance = 190 WHERE id = 1;
-- B waits for A's row lock, as before. Switch back to A.

-- [A] Commit
COMMIT;

-- [B] The update fails
-- ERROR:  could not serialize access due to concurrent update

-- This time PostgreSQL doesn't let B overwrite A's change. The error's code,
-- `40001`, tells the app that it can retry the transaction.

-- [B] Roll back
ROLLBACK;

-- The app must retry from the beginning, including the read and calculation.
-- Repeating only the `UPDATE` would write the same outdated number.

-- [B] Retry with a fresh read
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT balance FROM accounts WHERE id = 1;
--  balance
-- ---------
--       50

-- Now B calculates $50 - $10 = $40.

-- [B] Save the new result, record the withdrawal, and commit
UPDATE accounts SET balance = 40 WHERE id = 1;
INSERT INTO receipts (request_id, account_id, amount) VALUES ('ATM-B-1', 1, 10);
COMMIT;

-- [A] Check the balance and withdrawal total
SELECT balance FROM accounts WHERE id = 1;
--  balance
-- ---------
--       40
SELECT count(*) AS withdrawals, sum(amount) AS total FROM receipts;
--  withdrawals | total
-- -------------+-------
--            2 |   160

-- Both withdrawals are accounted for: $200 - $160 = $40.
--
-- We've handled errors, mistakes, and other people using the bank at the same
-- time. But PostgreSQL has been running the whole time. What if it crashes
-- right after we commit?

-- What to take away ----------------------------------------------------------
--
-- * Under **Read Committed**, a later `SELECT` can see changes committed since
--   an earlier one, even within the same transaction.
-- * A lost update can happen when two transactions calculate from the same
--   balance and write their saved results. A lock taken at the write doesn't
--   refresh an earlier calculation.
-- * An atomic `UPDATE` can calculate from the current balance. Alternatively,
--   `SELECT ... FOR UPDATE` can lock the row before reading and calculating.
-- * **Repeatable Read** provides a consistent snapshot across queries. In this
--   example, it rejects the conflicting update; the application must roll
--   back and retry the whole transaction with a fresh snapshot.
--
-- Next: what happens when PostgreSQL crashes? [Crash recovery](/lessons/crash-recovery/)
-- explores the write-ahead log and crash recovery.
