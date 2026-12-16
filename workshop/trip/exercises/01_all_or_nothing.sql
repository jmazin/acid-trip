-- ============================================================================
-- Exercise 1 · All or nothing
-- ============================================================================
-- Terminals: one.   Time: 25–30 min.   Level: introductory.
--
-- A transaction groups database changes so they happen together or not at all.
-- Let's start with a single statement and see what happens when it fails.
--
-- If you haven't connected to PostgreSQL yet, follow the setup instructions on
-- the [start page](/).
--
-- Part 1 · One statement, two rows -----------------------------------

-- We'll first see how PostgreSQL handles a single statement. The bank will
-- charge each account a $60 fee.

-- [psql] Reset the bank
-- The psql command `\i` runs the SQL in a file. Here, `reset.sql` restores
-- the practice tables to their starting state and displays the `accounts` table.

\i workshop/trip/reset.sql
--  id | owner | balance
-- ----+-------+---------
--   1 | You   |     200
--   2 | Jenny |      50

-- [psql] Inspect the accounts table
-- The table has a rule that prevents balances from going below zero.

\d accounts

-- Under "Check constraints", find `CHECK (balance >= 0)`. If the
-- output opens in a pager, press `q` to return to the PostgreSQL prompt.

-- PREDICT: you have $200 and Jenny has $50. What happens to your balance?

-- [SQL] Charge the fee
UPDATE accounts SET balance = balance - 60;
-- ERROR:  new row for relation "accounts" violates check constraint "accounts_balance_check"
-- DETAIL:  Failing row contains (2, Jenny, -10).

-- There is no `WHERE` clause, so the statement attempts to charge every
-- account. Jenny's new balance would be -10, which breaks the rule.

-- [SQL] Look at the balances
SELECT id, owner, balance FROM accounts ORDER BY id;
--  id | owner | balance
-- ----+-------+---------
--   1 | You   |     200
--   2 | Jenny |      50

-- Your balance is unchanged too. **A single statement is atomic** (all-or-nothing):
-- when the fee fails for Jenny, none of the statement's changes are saved.

-- By default, PostgreSQL runs each statement as its own transaction. The fee
-- was one statement, so all its changes happened together or not at all.
-- A transfer takes two statements. What happens if one of them fails?


-- Part 2 · A transfer split in two --------------------------------------------

-- Let's try to send Jenny $250. We'll need two statements: one withdraws the
-- money from your account, and the other deposits it into hers. You don't have enough
-- to cover the withdrawal, but we'll still run the deposit to see what happens
-- if the app doesn't stop when the first statement fails.

-- [psql] Reset the bank
\i workshop/trip/reset.sql

-- PREDICT: the withdrawal will fail. What happens if we still run the deposit?

-- [SQL] Try the transfer and look at the balances
UPDATE accounts SET balance = balance - 250 WHERE id = 1;
UPDATE accounts SET balance = balance + 250 WHERE id = 2;
SELECT id, owner, balance FROM accounts ORDER BY id;
-- ERROR:  new row for relation "accounts" violates check constraint "accounts_balance_check"
-- DETAIL:  Failing row contains (1, You, -50).
-- UPDATE 1
--  id | owner | balance
-- ----+-------+---------
--   1 | You   |     200  ← withdrawal failed
--   2 | Jenny |     300  ← deposit succeeded

-- The constraint rejects the withdrawal because your balance would be -50.
-- The failed withdrawal didn't stop the next statement. Each ran in its own
-- transaction, so Jenny received $250 even though it never left your account.


-- Part 3 · Group the transfer -------------------------------------------------

-- We can group both transfer statements in one transaction.
-- [`BEGIN`](https://www.postgresql.org/docs/17/sql-begin.html) starts it;
-- [`COMMIT`](https://www.postgresql.org/docs/17/sql-commit.html) saves its
-- changes together.
--
-- Let's start with a transfer that succeeds.

-- [psql] Reset the bank
\i workshop/trip/reset.sql

-- [SQL] Start a transaction
BEGIN;
-- Your prompt changes to `Workshop*=#`. The `*` means a transaction is open.

-- [SQL] Withdraw $80 and deposit it into Jenny's account
UPDATE accounts SET balance = balance - 80 WHERE id = 1;
UPDATE accounts SET balance = balance + 80 WHERE id = 2;

-- [SQL] Look at the balances in this connection
SELECT id, owner, balance FROM accounts ORDER BY id;
--  id | owner | balance
-- ----+-------+---------
--   1 | You   |     120
--   2 | Jenny |     130

-- This connection sees the changes, but we haven't committed them yet. Leave
-- this transaction open and open another terminal window or tab in the project
-- directory. Run the command for your system in the new terminal to connect.

-- [Shell] macOS
--   $ workshop/trip/psql.sh

-- [Shell] Windows PowerShell
--   $ ./workshop/trip/psql.cmd

-- [SQL] Look from the second connection
-- PREDICT: what balances will the second connection see?

SELECT id, owner, balance FROM accounts ORDER BY id;
--  id | owner | balance
-- ----+-------+---------
--   1 | You   |     200
--   2 | Jenny |      50

-- The second connection sees the original balances because the transfer hasn't
-- been committed. PostgreSQL uses **multiversion concurrency control (MVCC)**
-- to manage which versions of data each transaction can see. We'll explore it
-- further in [the MVCC lesson](/lessons/seeing-double/).

-- [SQL] Return to the first connection and commit the transfer
COMMIT;
-- The prompt returns to `Workshop=#` when the transaction ends.

-- Both statements succeeded, so `COMMIT` saved their changes together.

-- [SQL] Look again from the second connection
SELECT id, owner, balance FROM accounts ORDER BY id;
--  id | owner | balance
-- ----+-------+---------
--   1 | You   |     120
--   2 | Jenny |     130

-- Now the second connection sees the committed transfer. Continue in the first
-- connection for the rest of this lesson.

-- Part 4 · An error inside a transaction --------------------------------------

-- Let's try the $250 transfer again, this time inside a transaction.

-- [psql] Reset the bank
\i workshop/trip/reset.sql

-- [SQL] Start a transaction and try to withdraw $250
BEGIN;
UPDATE accounts SET balance = balance - 250 WHERE id = 1;
-- ERROR:  new row for relation "accounts" violates check constraint "accounts_balance_check"
-- DETAIL:  Failing row contains (1, You, -50).

-- Your prompt changes to `Workshop!=#`. The `!` means the transaction failed.

-- PREDICT: if we try the deposit now, will PostgreSQL run it?

-- [SQL] Try the deposit anyway
UPDATE accounts SET balance = balance + 250 WHERE id = 2;
-- ERROR:  current transaction is aborted, commands ignored until end of transaction block

-- The error aborted the transaction, so PostgreSQL rejects the deposit.

-- PREDICT: what happens if we try to commit the failed transaction?

-- [SQL] Try to commit
COMMIT;
-- `ROLLBACK`

-- PostgreSQL reports `ROLLBACK`: it discarded the failed transaction instead
-- of committing it. [`ROLLBACK`](https://www.postgresql.org/docs/17/sql-rollback.html)
-- cancels a transaction's changes.

-- [SQL] Look at the balances
SELECT id, owner, balance FROM accounts ORDER BY id;
--  id | owner | balance
-- ----+-------+---------
--   1 | You   |     200
--   2 | Jenny |      50

-- Neither balance changed. The transaction stopped the failed withdrawal and
-- the deposit from leaving the accounts in an inconsistent state.
--
-- In application code, we would normally issue `ROLLBACK` after an error rather
-- than trying to commit. Next, we'll see why an app might also roll back when
-- there hasn't been an error.


-- Part 5 · You are the app ---------------------------------------------------

-- We can notice an unexpected result and choose to roll back. Let's try
-- that with a transfer to account 99, which doesn't exist.

-- [psql] Reset the bank
\i workshop/trip/reset.sql

-- [SQL] Try the transfer with a typo
BEGIN;
UPDATE accounts SET balance = balance - 80 WHERE id = 1;
-- `UPDATE 1`
UPDATE accounts SET balance = balance + 80 WHERE id = 99;
-- `UPDATE 0` ← that's wrong: Jenny's account didn't change. Don't commit.

-- `UPDATE 0` is not an error. If we committed now, the withdrawal would be
-- saved even though the deposit didn't happen. The app needs to check the
-- result and choose to roll back.

-- [SQL] Look before deciding
SELECT id, owner, balance FROM accounts ORDER BY id;
--  id | owner | balance
-- ----+-------+---------
--   1 | You   |     120  ← visible in this transaction
--   2 | Jenny |      50

-- [SQL] Roll back the transfer
ROLLBACK;
SELECT id, owner, balance FROM accounts ORDER BY id;
--  id | owner | balance
-- ----+-------+---------
--   1 | You   |     200  ← back
--   2 | Jenny |      50

-- Real app code does exactly this: **check the row count, ROLLBACK if it's off.**

-- Here's the same thing in Node with the pg library. rowCount is psql's
-- "UPDATE 1":
--
--   const client = await pool.connect();      // one connection, start to finish
--   try {
--     await client.query("BEGIN");
--
--     const debit = await client.query(
--       "UPDATE accounts SET balance = balance - $1 WHERE id = $2",
--       [dollars, fromId]);
--     if (debit.rowCount !== 1) throw new Error(`No account ${fromId}`);
--
--     const credit = await client.query(
--       "UPDATE accounts SET balance = balance + $1 WHERE id = $2",
--       [dollars, toId]);
--     if (credit.rowCount !== 1) throw new Error(`No account ${toId}`);  // ← UPDATE 0
--
--     await client.query("COMMIT");
--   } catch (err) {
--     await client.query("ROLLBACK");          // ← what you just typed
--     throw err;
--   } finally {
--     client.release();
--   }

-- The throw is you noticing UPDATE 0. The catch is you typing ROLLBACK.
-- A database error (like the constraint error in the previous lesson) lands in the same catch.

-- And if the process crashes between the two UPDATEs? The connection drops,
-- and Postgres rolls back everything that wasn't committed. (The recovery lesson
-- shows how.)


-- What to take away ------------------------------------------------------------
--
-- * By default, each statement is its own transaction. A single statement's
--   changes happen together or not at all.
-- * `BEGIN` groups statements in a transaction. `COMMIT` saves their changes;
--   `ROLLBACK` discards them.
-- * An error aborts an open transaction, but `UPDATE 0` isn't an error. The
--   application must check the result and decide whether to roll back.
--
-- Next: two ATMs withdraw from the same account at the same time.
-- [Exercise 2](/lessons/whos-watching/) shows that a transaction alone doesn't
-- stop that from going wrong.
