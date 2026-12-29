-- ============================================================================
-- Exercise 1 · All or nothing
-- ============================================================================
-- Terminals: two.   Time: 35–45 min.   Level: introductory.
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
--
-- So one statement is safe from being left half-finished. But apps often use
-- more than one: read a balance, then save a new one. What could go wrong if
-- someone else changes the balance in between?


-- Part 2 · Two ATMs read the same balance -----------------------------------

-- An ATM app might read the balance, calculate the result, then write that
-- result back. What if two ATMs do this at the same time? Each statement
-- runs in its own transaction.
--
-- We'll use two connections, A and B. If you're still connected from the
-- previous lesson, type `\q` to leave psql. Then open two terminals in the
-- project directory and connect using the commands for your system.

-- [Shell] macOS: open connection A
--   $ workshop/trip/psql.sh A

-- [Shell] macOS: open connection B in another terminal
--   $ workshop/trip/psql.sh B

-- [Shell] Windows PowerShell: open connection A
--   $ ./workshop/trip/psql.cmd A

-- [Shell] Windows PowerShell: open connection B in another terminal
--   $ ./workshop/trip/psql.cmd B

-- The prompts show the connection name and process ID, for example `A[123]=#`
-- and `B[456]=#`. Your process IDs will be different. Resetting in A resets
-- the shared practice tables for both connections.

-- [A] Reset the bank
\i workshop/trip/reset.sql

-- A wants to withdraw $120; B wants to withdraw $70. Each statement below
-- runs in its own transaction. Follow the steps in order, switching connections.

-- [A] Read the balance
SELECT balance FROM accounts WHERE id = 1;
--  balance
-- ---------
--      200

-- [B] Read before A writes
SELECT balance FROM accounts WHERE id = 1;
--  balance
-- ---------
--      200

-- Both apps saw $200. A calculates $200 - $120 = $80; B calculates
-- $200 - $70 = $130. We'll write those calculated numbers as an app would.

-- [A] Save A's result
UPDATE accounts SET balance = 80 WHERE id = 1;

-- PREDICT: what balance will be left after B saves its result?

-- [B] Save B's result and check
UPDATE accounts SET balance = 130 WHERE id = 1;
SELECT balance FROM accounts WHERE id = 1;
--  balance
-- ---------
--      130

-- B overwrote A's change with a value calculated from the old balance. This
-- is a *lost update*: both withdrawals total $190, so the balance should be $10.

-- Section · Do the calculation in one statement -------------------------------

-- For this withdrawal, there's an easier way: ask PostgreSQL to subtract from
-- the current balance in the `UPDATE` itself. There is no saved result from
-- an earlier read to overwrite someone else's change.

-- [A] Reset and withdraw $120
\i workshop/trip/reset.sql
UPDATE accounts SET balance = balance - 120 WHERE id = 1;

-- [B] Withdraw $70 and check the balance
UPDATE accounts SET balance = balance - 70 WHERE id = 1;
SELECT balance FROM accounts WHERE id = 1;
--  balance
-- ---------
--       10

-- Both withdrawals are accounted for: $200 - $120 - $70 = $10. B subtracted
-- from the balance A had left, not from a number it read earlier.
--
-- But what if the job takes more than one statement, like moving money from one
-- account to another?


-- Part 3 · Transactions and atomicity -----------------------------------------

-- Section · A transfer in two steps -------------------------------------------

-- Let's send Jenny $250. A transfer needs to withdraw money from one account
-- and deposit it into another. We don't have enough for the withdrawal, but
-- we'll run the deposit anyway to see what happens if the app carries on.

-- [A] Reset the bank
\i workshop/trip/reset.sql

-- PREDICT: the withdrawal will fail. What happens if we still run the deposit?

-- [A] Try both steps and check the balances
UPDATE accounts SET balance = balance - 250 WHERE id = 1;
UPDATE accounts SET balance = balance + 250 WHERE id = 2;
SELECT id, owner, balance FROM accounts ORDER BY id;
-- ERROR:  new row for relation "accounts" violates check constraint "accounts_balance_check"
-- DETAIL:  Failing row contains (1, You, -50).
-- UPDATE 1
--  id | owner | balance
-- ----+-------+---------
--   1 | You   |     200
--   2 | Jenny |     300

-- The withdrawal failed, but the deposit succeeded: each statement ran in its
-- own transaction. We need a way to treat the two changes as one operation.

-- Section · Group the transfer ------------------------------------------------

-- We can group both changes in one transaction. Let's start with a transfer we
-- can afford: $80 to Jenny.

-- [A] Reset, start a transaction, and make both changes
\i workshop/trip/reset.sql
BEGIN;
UPDATE accounts SET balance = balance - 80 WHERE id = 1;
UPDATE accounts SET balance = balance + 80 WHERE id = 2;

-- [`BEGIN`](https://www.postgresql.org/docs/17/sql-begin.html) starts a
-- transaction. The statements that follow belong to it until we end it.
--
-- A's prompt now includes a `*`, for example `A[123]*=#`. The `*` means a
-- transaction is open. The changes aren't permanent yet.

-- [A] Check the balances inside the transaction
SELECT id, owner, balance FROM accounts ORDER BY id;
--  id | owner | balance
-- ----+-------+---------
--   1 | You   |     120
--   2 | Jenny |     130

-- PREDICT: A hasn't committed. What will the other ATM see?

-- [B] Check the balances from the other ATM
SELECT id, owner, balance FROM accounts ORDER BY id;
--  id | owner | balance
-- ----+-------+---------
--   1 | You   |     200
--   2 | Jenny |      50

-- B still sees the original balances. How can Jenny have $130 for A and $50 for B
-- at the same time? When A updated the rows, PostgreSQL didn't write over the
-- old ones. It added new versions and kept the old ones:

--   Jenny's row    Balance    Who sees it
--   old version    $50        B
--   new version    $130       only A, until it commits

-- This is called **multiversion concurrency control (MVCC)**. B can read without
-- waiting for A, and doesn't see A's unfinished transfer. We'll look at the
-- stored versions in the [row versions lesson](/lessons/postgresql-row-versions/).

-- [A] Commit the transfer
COMMIT;

-- [`COMMIT`](https://www.postgresql.org/docs/17/sql-commit.html) saves both
-- changes together and ends the transaction. The `*` disappears from the prompt.

-- [B] Check the balances again
SELECT id, owner, balance FROM accounts ORDER BY id;
--  id | owner | balance
-- ----+-------+---------
--   1 | You   |     120
--   2 | Jenny |     130

-- Now B sees both changes. The money left your account and reached Jenny's.
--
-- B could only read what A had *committed*. That's PostgreSQL's default behavior,
-- and it has a fitting name: **Read Committed**. It will matter again later, when
-- a report doesn't add up.
--
-- PostgreSQL also accepts `END` as another way to say `COMMIT`.
--
-- That transfer worked. What about the $250 one that went wrong?

-- Section · When a step fails -------------------------------------------------

-- Let's try the $250 transfer again, this time in a transaction. We'll deposit
-- the money into Jenny's account first, so there's a change to undo when the
-- withdrawal fails.

-- [A] Reset the bank and deposit $250 inside a transaction
\i workshop/trip/reset.sql
BEGIN;
UPDATE accounts SET balance = balance + 250 WHERE id = 2;
SELECT id, owner, balance FROM accounts ORDER BY id;
--  id | owner | balance
-- ----+-------+---------
--   1 | You   |     200
--   2 | Jenny |     300

-- [A] Try to withdraw $250 from your account
UPDATE accounts SET balance = balance - 250 WHERE id = 1;
-- ERROR:  new row for relation "accounts" violates check constraint "accounts_balance_check"
-- DETAIL:  Failing row contains (1, You, -50).

-- The withdrawal fails, and the error aborts the whole transaction. In A's
-- prompt, the `*` changes to a `!`, for example `A[123]!=#`.

-- PREDICT: can A still check the balances before ending the transaction?

-- [A] Try another statement
SELECT id, owner, balance FROM accounts ORDER BY id;
-- ERROR:  current transaction is aborted, commands ignored until end of transaction block

-- PostgreSQL rejects further queries, even a `SELECT`, until the transaction
-- ends. What happens to Jenny's deposit if we try to commit anyway?

-- [A] Try to commit
COMMIT;
-- ROLLBACK

-- PostgreSQL reports `ROLLBACK` and discards the transaction, including the
-- deposit that A could see earlier. In application code, we would normally issue
-- [`ROLLBACK`](https://www.postgresql.org/docs/17/sql-rollback.html) after an
-- error rather than trying to commit.

-- [A] Check the balances after the rollback
SELECT id, owner, balance FROM accounts ORDER BY id;
--  id | owner | balance
-- ----+-------+---------
--   1 | You   |     200
--   2 | Jenny |      50

-- Neither balance changed. The deposit was undone even though it succeeded
-- before the withdrawal failed.
--
-- This time, an error told PostgreSQL that something was wrong. But what if a
-- step goes wrong *without* an error?


-- Part 4 · When nothing fails, but it's still wrong ----------------------

-- Let's send Jenny $80, but mistype the account number. We'll deposit the money
-- into account 99, which doesn't exist.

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

-- You noticed the problem and chose to roll back. In a real app, your code has
-- to do that: **check how many rows changed, and roll back if it's wrong.**

-- Here's the idea in Node with the pg library, where `rowCount` is the number
-- after `UPDATE`:

--   try {
--     await client.query("BEGIN");
--     // ...withdraw from your account and check it the same way...
--     const credit = await client.query(
--       "UPDATE accounts SET balance = balance + 80 WHERE id = $1", [toId]);
--     if (credit.rowCount !== 1) throw new Error("Account not found");
--     await client.query("COMMIT");
--   } catch (err) {
--     await client.query("ROLLBACK");
--     throw err;
--   }

-- The `throw` is you noticing `UPDATE 0`. The `ROLLBACK` is the one you just
-- typed. A database error, like the one in the previous lesson, ends up in the
-- same `catch`.

-- Now we can keep a transfer from being left half-finished. But remember the two
-- ATMs, where B overwrote A's withdrawal? Would a transaction have prevented that?


-- What to take away ------------------------------------------------------------
--
-- * By default, each statement is its own transaction. A single statement's
--   changes happen together or not at all.
-- * `BEGIN` groups statements in a transaction. `COMMIT` saves their changes;
--   `ROLLBACK` discards them.
-- * An error aborts an open transaction, but `UPDATE 0` isn't an error. The
--   application must check the result and decide whether to roll back.
--
-- Next: do transactions fix the two ATMs problem?
-- [Row locks and lost updates](/lessons/row-locks/) finds out.
