-- ============================================================================
-- Exercise 6 · Preventing lost updates with SELECT FOR UPDATE
-- ============================================================================
-- Terminals: A and B.   Time: 10 min.   Level: introductory.
--
-- In the last lesson, both ATMs read the same balance and one overwrote the
-- other's withdrawal. Let's use a row lock to make them take turns reading and
-- updating the account. Use the A and B connections from the [setup page](/).
--
-- Part 1 · Taking turns with the balance --------------------------------------

-- At **Read Committed**, putting each ATM's read and update in a transaction isn't
-- enough on its own: both could still read the old balance before either writes.
-- This time each ATM will lock the account before reading it and hold the lock
-- until it finishes updating. We'll use the same $150 and $10 withdrawals.

-- [A] Reset the bank, start a transaction, and lock the account
\i workshop/trip/reset.sql
BEGIN;
SELECT balance FROM accounts WHERE id = 1 FOR UPDATE;
--  balance
-- ---------
--      200

-- `SELECT ... FOR UPDATE` reads the balance and locks the row. A holds that
-- lock until the transaction ends. A calculates $200 - $150 = $50.

-- [B] ⏳ Start a transaction and try to lock the same account
BEGIN;
SELECT balance FROM accounts WHERE id = 1 FOR UPDATE;

-- B waits for A's lock before it can read and lock the row. Leave the query
-- running and switch back to A.

-- [A] Save the new balance and commit
UPDATE accounts SET balance = 50 WHERE id = 1;
COMMIT;

-- A's commit saves the withdrawal and releases the lock. B's query can finish.

-- [B] The read finishes
--  balance
-- ---------
--       50

-- B reads the balance A committed, not the $200 balance from before A's
-- withdrawal. B now holds the row lock and calculates $50 - $10 = $40.

-- [B] Save the new balance and commit
UPDATE accounts SET balance = 40 WHERE id = 1;
COMMIT;

-- [A] Check the balance
SELECT balance FROM accounts WHERE id = 1;
--  balance
-- ---------
--       40

-- Both withdrawals are accounted for. To make this work, every path that reads
-- the balance and then writes a calculated value must lock the row first and
-- keep the lock until its transaction ends.
