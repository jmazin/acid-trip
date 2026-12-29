-- ============================================================================
-- Exercise 2 · Isolation and concurrency
-- ============================================================================
-- Terminals: A and B (two concurrent sessions).   Time: 25–30 min.   Level: introductory.
-- We'll explore concurrent updates and how row locks can coordinate
-- decisions that involve more than one table.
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



-- Part 1 · Row locks and lost updates -----------------------------------------

-- Earlier, two ATMs read the same $200 balance, and B overwrote A's withdrawal.
-- Would a transaction have prevented that? To find out, we first need to know
-- what happens when two transactions change the same row.

-- Section · One update waits for another --------------------------------------

-- What if B tries to update an account while A's transaction is still changing
-- it? Let's withdraw $120 in A, but wait before committing.

-- [A] Reset the bank and withdraw $120
\i workshop/trip/reset.sql
BEGIN;
UPDATE accounts SET balance = balance - 120 WHERE id = 1 RETURNING balance;
--  balance
-- ---------
--       80

-- `RETURNING balance` displays the new balance, so we don't need a separate
-- `SELECT`.

-- PREDICT: A hasn't committed. What happens if B withdraws $10 now?

-- [B] ⏳ Try to withdraw $10 from the same account
UPDATE accounts SET balance = balance - 10 WHERE id = 1 RETURNING balance;

-- Nothing happens! B is waiting. Leave the update running and switch back to A.

-- When A updated your account, PostgreSQL gave A a **row lock**. Another
-- transaction can't change that row until A commits or rolls back.
--
-- Why wait? A might commit, leaving $80, or roll back to $200. Until A finishes,
-- PostgreSQL doesn't know which balance B should subtract from.

-- [A] See who B is waiting for
SELECT pg_backend_pid() AS my_pid;
SELECT pid, pg_blocking_pids(pid) AS waiting_for, wait_event_type, query
FROM pg_stat_activity
WHERE application_name = 'B' AND datname = current_database();

-- Don't worry about how this query works. `query` shows B's update, and
-- `waiting_for` matches `my_pid`: B is waiting for A. `wait_event_type` is `Lock`.

-- [A] Commit the withdrawal
COMMIT;

-- Ending the transaction releases A's lock, so B can continue.

-- [B] The update finishes
--  balance
-- ---------
--       70

-- B subtracted $10 from the $80 that A committed. Both withdrawals counted.
--
-- The lock only makes other *changes* to the row wait. An ordinary `SELECT`
-- can still read it, just as B could read Jenny's balance during the transfer.

-- Section · Does a transaction prevent a lost update? -------------------------

-- Updates to the same row wait their turn. That sounds like it should fix the
-- two ATMs. Let's put each ATM's read and write in a transaction and find out.
-- Again, A withdraws $120 and B withdraws $70.

-- [A] Reset, start a transaction, and read the balance
\i workshop/trip/reset.sql
BEGIN;
SELECT balance FROM accounts WHERE id = 1;
--  balance
-- ---------
--      200

-- [B] Start a transaction and read the balance
BEGIN;
SELECT balance FROM accounts WHERE id = 1;
--  balance
-- ---------
--      200

-- As before, A calculates $80 and B calculates $130.

-- [A] Save A's result
UPDATE accounts SET balance = 80 WHERE id = 1;

-- [B] ⏳ Try to save B's result
UPDATE accounts SET balance = 130 WHERE id = 1;
-- B waits for A's row lock. Leave the update running and switch back to A.

-- PREDICT: when A commits, what will happen to B's update?

-- [A] Commit
COMMIT;

-- [B] The update finishes. Commit it
COMMIT;

-- [A] Check the balance
SELECT balance FROM accounts WHERE id = 1;
--  balance
-- ---------
--      130

-- A's withdrawal is lost again. The lock made B wait, but B still wrote the
-- number it had calculated before waiting. `BEGIN` and `COMMIT` **alone don't
-- prevent this lost update.**
--
-- We already know one fix: calculate from the current balance inside the
-- `UPDATE`. That works because everything the update needs is in the row it
-- changes. What if a decision depends on other rows?


-- Part 2 · Enforcing a card limit ---------------------------------------------

-- The bank allows at most two active debit cards per account. Card records
-- live in a separate table, `trip_cards`, and your account already has one.
-- To issue a card, the app checks the count, then inserts a row if there's room.
-- What happens if two requests check at the same time?

-- [A] Reset the bank and create the cards table
\i workshop/trip/reset.sql
CREATE TABLE trip_cards (
  card_id text PRIMARY KEY,
  account_id int NOT NULL REFERENCES accounts(id)
);
INSERT INTO trip_cards (card_id, account_id) VALUES ('existing', 1);

-- [A] Start a transaction and check the count
BEGIN;
SELECT count(*) AS active_cards FROM trip_cards WHERE account_id = 1;
--  active_cards
-- --------------
--             1

-- [B] Start a transaction and check before A issues a card
BEGIN;
SELECT count(*) AS active_cards FROM trip_cards WHERE account_id = 1;
--  active_cards
-- --------------
--             1

-- Each request sees one card and decides there's room for another.

-- [A] Issue a card
INSERT INTO trip_cards (card_id, account_id) VALUES ('card-A', 1);

-- [B] Issue another card
INSERT INTO trip_cards (card_id, account_id) VALUES ('card-B', 1);

-- [A] Commit
COMMIT;

-- [B] Commit
COMMIT;

-- [A] Check the count
SELECT count(*) AS active_cards FROM trip_cards WHERE account_id = 1;
--  active_cards
-- --------------
--             3

-- Both transactions succeeded, but the account now has three cards. Each
-- inserted a different row, so neither update overwrote the other. The
-- application checked the limit, but both checks happened before either insert.

-- Section · Lock before checking ----------------------------------------------

-- The requests need to take turns *before* checking. Each can use `SELECT ...
-- FOR UPDATE` to lock the shared account row, then count its cards. Every
-- request that issues a card must follow this same locking pattern.

-- [A] Remove the two new cards and try again
DELETE FROM trip_cards WHERE card_id IN ('card-A', 'card-B');

-- [A] Lock the account, then count its cards
BEGIN;
SELECT id FROM accounts WHERE id = 1 FOR UPDATE;
SELECT count(*) AS active_cards FROM trip_cards WHERE account_id = 1;
--  active_cards
-- --------------
--             1

-- [B] ⏳ Try to lock the account before checking
BEGIN;
SELECT id FROM accounts WHERE id = 1 FOR UPDATE;
-- B waits. Leave this running and switch back to A.

-- [A] Issue the second card and commit
INSERT INTO trip_cards (card_id, account_id) VALUES ('card-A', 1);
COMMIT;

-- [B] The lock is acquired. Now count the cards
SELECT count(*) AS active_cards FROM trip_cards WHERE account_id = 1;
--  active_cards
-- --------------
--             2

-- B's count runs after A commits, so it sees the new card.
-- The account is at its limit; the app declines the request and rolls back.

-- [B] Roll back
ROLLBACK;

-- [A] Check the result
SELECT count(*) AS active_cards FROM trip_cards WHERE account_id = 1;
--  active_cards
-- --------------
--             2

-- The limit is application logic, not a database constraint in this example.
-- Locking the account before each check makes these decisions take turns.
--
-- This would fix the two ATMs too: lock the account *before* reading its
-- balance, and B can't calculate from an outdated number.
--
-- So far, both connections have been making changes. What about one that only
-- reads, such as a report, while the ATMs keep working?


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
-- transactions it can see. We met PostgreSQL's default, **Read Committed**, during
-- the transfer to Jenny: B couldn't see A's changes until A committed. Here's the
-- other half: *each statement* gets a fresh look at what's been committed, even
-- in the middle of a transaction. B committed between A's queries, so A's later queries
-- saw the withdrawal.
--
-- That's often fine, but this report needs both queries to describe the same
-- moment. How can we do that?


-- Part 4 · Repeatable Read and retries -------------------------------------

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

-- The report only read data. But what if a Repeatable Read transaction tries to
-- change a row that is newer than its snapshot? Let's bring back the two ATMs.

-- Both ATMs read $200. As before, A withdraws $120 and calculates $80; B
-- withdraws $70 and calculates $130. A writes first; B waits. When A commits,
-- will B's update succeed as it did under Read Committed?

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
UPDATE accounts SET balance = 80 WHERE id = 1;
INSERT INTO receipts (request_id, account_id, amount) VALUES ('ATM-A-1', 1, 120);

-- [B] ⏳ Try to save B's result
UPDATE accounts SET balance = 130 WHERE id = 1;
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
--       80

-- Now B calculates $80 - $70 = $10.

-- [B] Save the new result, record the withdrawal, and commit
UPDATE accounts SET balance = 10 WHERE id = 1;
INSERT INTO receipts (request_id, account_id, amount) VALUES ('ATM-B-1', 1, 70);
COMMIT;

-- [A] Check the balance and withdrawal total
SELECT balance FROM accounts WHERE id = 1;
--  balance
-- ---------
--       10
SELECT count(*) AS withdrawals, sum(amount) AS total FROM receipts;
--  withdrawals | total
-- -------------+-------
--            2 |   190

-- Both withdrawals are accounted for: $200 - $190 = $10.
--
-- We've handled errors, mistakes, and other people using the bank at the same
-- time. But PostgreSQL has been running the whole time. What if it crashes
-- right after we commit?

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
-- Next: what happens when PostgreSQL crashes? [Crash recovery](/lessons/crash-recovery/)
-- explores the write-ahead log and crash recovery.
