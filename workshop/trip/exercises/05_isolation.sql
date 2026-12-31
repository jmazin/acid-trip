-- ============================================================================
-- Exercise 5 · Isolation and row locks
-- ============================================================================
-- Terminals: A and B.   Time: 10 min.   Level: introductory.
--
-- What can one connection see or change while another transaction is open?
-- Use connections A and B. See the [setup instructions](/) if you need them.
--
-- Part 1 · One account, two ATMs ---------------------------------------------

-- We'll withdraw $150 in A and leave the transaction open. Then we'll read and
-- update the same account from B.

-- [A] Reset the bank and withdraw $150
\i workshop/trip/reset.sql
BEGIN;
UPDATE accounts SET balance = balance - 150 WHERE id = 1 RETURNING balance;
--  balance
-- ---------
--       50

-- `RETURNING balance` shows A's new balance. The update belongs to A's open
-- transaction; leave it uncommitted for now.

-- PREDICT: what balance will B see while A's transaction is open?

-- [B] Read the balance
SELECT balance FROM accounts WHERE id = 1;
--  balance
-- ---------
--      200

-- B sees the last committed balance, not A's uncommitted withdrawal.
-- PostgreSQL's default *isolation level* is called **Read Committed**. At this
-- level, an ordinary `SELECT` can read that balance without waiting for A.

-- [B] ⏳ Try to withdraw $10 from the same account
UPDATE accounts SET balance = balance - 10 WHERE id = 1 RETURNING balance;

-- B's update waits. A holds a **row lock** on the account, so another transaction
-- cannot change that row until A commits or rolls back. Leave B's update running
-- and switch back to A.
--
-- B didn't need to issue `BEGIN`: by default, PostgreSQL runs the statement in
-- its own transaction. That transaction remains open while the update waits.
-- A could commit, leaving $50, or roll back, restoring $200; B must wait to
-- know which balance to update.

-- [A] See who B is waiting for
SELECT pg_backend_pid() AS my_pid;
SELECT pid, pg_blocking_pids(pid) AS waiting_for, wait_event_type, query
FROM pg_stat_activity
WHERE application_name = 'B' AND datname = current_database();

-- `query` shows B's update, and `waiting_for` matches A's `my_pid`.
-- `wait_event_type` is `Lock`.

-- [A] Commit the withdrawal
COMMIT;

-- A's commit saves the withdrawal and releases the row lock. B can continue.

-- [B] The update finishes
--  balance
-- ---------
--       40

-- B subtracts $10 from the $50 A committed. Both withdrawals are accounted for.
-- Since B's update ran in its own transaction, it commits when the statement
-- succeeds.
