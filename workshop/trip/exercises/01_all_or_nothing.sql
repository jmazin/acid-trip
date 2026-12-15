-- ============================================================================
-- Exercise 1 · All or nothing
-- ============================================================================
-- Terminals: one.   Time: 15 min.   Level: introductory.
--
-- You send Jenny $80. That means taking $80 out of your account and putting
-- $80 into hers. If the first happens and the second doesn't, the money is
-- gone. How do we make the two changes happen together, or not at all?
--
-- Money is stored in cents: 10000 is $100.00, and 2000 is $20.00.
--
-- If you haven't connected to PostgreSQL yet, follow the setup and connection
-- instructions on the [start page](/) or in the README.
--
-- Part 1 · You're already using transactions ---------------------------------

-- [psql] Reset the bank
-- The psql command `\i` runs the SQL in a file. Here, `reset.sql` restores
-- the practice tables to their starting state, then displays the `accounts`
-- table so we can see the starting balances.

\i workshop/trip/reset.sql
--  id | owner | balance_cents
-- ----+-------+---------------
--   1 | You   |         10000
--   2 | Jenny |          5000

-- The accounts table has a rule that prevents balances from going below zero.
-- Let's ask PostgreSQL to show us the rule before trying an update.

-- [psql] Inspect the accounts table
\d accounts

-- This shows the table's columns and rules. Under "Check constraints", find
-- `CHECK (balance_cents >= 0)`: it requires every balance to be zero or more.
-- If the output opens in a pager, press `q` to return to the psql prompt.

-- PREDICT: the bank charges everyone a $60 fee in one statement. You have
-- $100, Jenny has $50. What happens to your balance?

-- [SQL] Charge the fee
UPDATE accounts SET balance_cents = balance_cents - 6000;
-- ERROR:  new row for relation "accounts" violates check constraint "accounts_balance_cents_check"
-- DETAIL:  Failing row contains (2, Jenny, -1000).

-- There is no `WHERE` clause, so this statement attempts to charge every
-- account. The `DETAIL` line shows why it failed: Jenny's new balance would
-- be -1000, which breaks the rule against negative balances.

-- [SQL] Look
SELECT id, owner, balance_cents FROM accounts ORDER BY id;
--  id | owner | balance_cents
-- ----+-------+---------------
--   1 | You   |         10000  ← your $60 never came out
--   2 | Jenny |          5000

-- Your balance is unchanged too. By default, PostgreSQL runs **each statement
-- as its own transaction**. That's why the fee was all-or-nothing.

-- **Note:** If the bank wanted to charge only accounts that can afford the fee, it
-- could add `WHERE balance_cents >= 6000`. That would charge your account and
-- skip Jenny's.


-- Part 2 · A transfer is two statements --------------------------------------

-- Now we'll try a transfer using two separate statements: one withdraws $80
-- from your account, and the other deposits it into Jenny's. The deposit has
-- a typo: it uses account 99, which doesn't exist.

-- [SQL] Send Jenny $80, with a typo in her account number
-- PREDICT: what will happen to your balance and Jenny's when the deposit
-- uses an account number that doesn't exist?

UPDATE accounts SET balance_cents = balance_cents - 8000 WHERE id = 1;
-- `UPDATE 1`
UPDATE accounts SET balance_cents = balance_cents + 8000 WHERE id = 99;
-- `UPDATE 0` ← no error. Nothing matched, and Postgres is fine with that.

-- [SQL] Look
SELECT id, owner, balance_cents FROM accounts ORDER BY id;
--  id | owner | balance_cents
-- ----+-------+---------------
--   1 | You   |          2000  ← $80 gone
--   2 | Jenny |          5000  ← never arrived

-- Each statement was its own transaction. The first change was saved before
-- the second statement ran. We need a way to group them.


-- Part 3 · BEGIN, COMMIT, and ROLLBACK: group statements and choose what happens ---------------------

-- `BEGIN` starts a transaction so the statements that follow are grouped
-- together. `ROLLBACK` cancels their changes; `COMMIT` saves them together.
-- Let's try each one.

-- [psql] Reset the bank
\i workshop/trip/reset.sql

-- [SQL] Start a transaction
BEGIN;
-- Your prompt changes: =*#  (the * means "inside a transaction")

-- [SQL] Withdraw $80, and look
UPDATE accounts SET balance_cents = balance_cents - 8000 WHERE id = 1;
SELECT id, owner, balance_cents FROM accounts ORDER BY id;
--  id | owner | balance_cents
-- ----+-------+---------------
--   1 | You   |          2000
--   2 | Jenny |          5000

-- PREDICT: we change our mind and ROLLBACK. What's the balance?

-- [SQL] Change your mind
ROLLBACK;
-- Your prompt changes back to `Workshop=#`: the transaction has ended.

-- [SQL] Check the balances
SELECT id, owner, balance_cents FROM accounts ORDER BY id;
--  id | owner | balance_cents
-- ----+-------+---------------
--   1 | You   |         10000
--   2 | Jenny |          5000

-- Everything since `BEGIN` is undone.

-- [SQL] Same again, but this time make it stick
BEGIN;
UPDATE accounts SET balance_cents = balance_cents - 8000 WHERE id = 1;
COMMIT;
SELECT id, owner, balance_cents FROM accounts ORDER BY id;
--  id | owner | balance_cents
-- ----+-------+---------------
--   1 | You   |          2000
--   2 | Jenny |          5000

-- **BEGIN opens the group. COMMIT keeps everything in it. ROLLBACK throws
-- everything in it away.**


-- Part 4 · Wrap the transfer. Does that fix it? ------------------------------

-- Let's try the same transfer with the wrong account number again. This time,
-- we'll put both updates inside a transaction, then commit it. Watch what
-- PostgreSQL reports for each update.

-- [psql] Reset the bank
\i workshop/trip/reset.sql

-- [SQL] Try the same typo inside a transaction
BEGIN;
UPDATE accounts SET balance_cents = balance_cents - 8000 WHERE id = 1;
-- `UPDATE 1`
UPDATE accounts SET balance_cents = balance_cents + 8000 WHERE id = 99;
-- `UPDATE 0`

-- PREDICT: the withdrawal updated one row, but the deposit updated none.
-- If we COMMIT now, will the withdrawal be saved or rolled back?

-- [SQL] Commit and look
COMMIT;
SELECT id, owner, balance_cents FROM accounts ORDER BY id;
--  id | owner | balance_cents
-- ----+-------+---------------
--   1 | You   |          2000  ← still gone
--   2 | Jenny |          5000

-- A transaction can only roll back if something goes wrong, and **`UPDATE 0`**
-- isn't an error to the database. You told it to COMMIT, so it did.
-- Something has to notice.


-- Part 5 · You are the app ---------------------------------------------------

-- [psql] Reset the bank
\i workshop/trip/reset.sql

-- [SQL] Try the same typo again
BEGIN;
UPDATE accounts SET balance_cents = balance_cents - 8000 WHERE id = 1;
-- `UPDATE 1`
UPDATE accounts SET balance_cents = balance_cents + 8000 WHERE id = 99;
-- `UPDATE 0` ← that's wrong: Jenny's account didn't change. Don't commit.

-- [SQL] Look before deciding
SELECT id, owner, balance_cents FROM accounts ORDER BY id;
--  id | owner | balance_cents
-- ----+-------+---------------
--   1 | You   |          2000  ← visible in this transaction
--   2 | Jenny |          5000

-- This connection sees the withdrawal, but we haven't committed it. Let's see
-- what another connection sees. Leave this transaction open and open another
-- terminal window or tab in the project directory. Run the command for your
-- system in the new terminal to connect again.

-- [Shell] macOS
--   $ workshop/trip/psql.sh

-- [Shell] Windows PowerShell
--   $ powershell -NoProfile -ExecutionPolicy Bypass -File ./workshop/trip/psql.ps1

-- [SQL] Look from the second connection
-- PREDICT: will this connection see your balance as $20 or $100?

SELECT id, owner, balance_cents FROM accounts ORDER BY id;
--  id | owner | balance_cents
-- ----+-------+---------------
--   1 | You   |         10000
--   2 | Jenny |          5000

-- The second connection still sees the original balance because the withdrawal
-- hasn't been committed. The first connection can see its own change; other
-- connections cannot see it yet. PostgreSQL uses **multiversion concurrency
-- control (MVCC)** to manage which versions of data each transaction can see.
-- We'll explore MVCC further in lesson 4.

-- [SQL] Return to the first connection and roll back
ROLLBACK;
SELECT id, owner, balance_cents FROM accounts ORDER BY id;
--  id | owner | balance_cents
-- ----+-------+---------------
--   1 | You   |         10000  ← back
--   2 | Jenny |          5000

-- Real app code does exactly this: **check the row count, ROLLBACK if it's off.**

-- Here's the same thing in Node with the pg library. rowCount is psql's
-- "UPDATE 1":
--
--   const client = await pool.connect();      // one connection, start to finish
--   try {
--     await client.query("BEGIN");
--
--     const debit = await client.query(
--       "UPDATE accounts SET balance_cents = balance_cents - $1 WHERE id = $2",
--       [cents, fromId]);
--     if (debit.rowCount !== 1) throw new Error(`No account ${fromId}`);
--
--     const credit = await client.query(
--       "UPDATE accounts SET balance_cents = balance_cents + $1 WHERE id = $2",
--       [cents, toId]);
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
-- A real database error (like the CHECK in Part 1) lands in the same catch.

-- And if the process crashes between the two UPDATEs? The connection drops,
-- and Postgres rolls back everything that wasn't committed. (Exercise 3
-- shows how.)


-- Part 6 · Make the database notice ------------------------------------------

-- Record the transfer too. The foreign key on transfers.to_id says to_id
-- must be a real account, so the typo becomes a real error.

-- [SQL] The same typo, plus the transfer record
BEGIN;
UPDATE accounts SET balance_cents = balance_cents - 8000 WHERE id = 1;
-- `UPDATE 1`
UPDATE accounts SET balance_cents = balance_cents + 8000 WHERE id = 99;
-- `UPDATE 0`
INSERT INTO transfers (request_id, from_id, to_id, amount_cents)
  VALUES ('TR-1', 1, 99, 8000);
-- ERROR:  insert or update on table "transfers" violates foreign key constraint "transfers_to_id_fkey"
-- DETAIL:  Key (to_id)=(99) is not present in table "accounts".

-- Your prompt changes to `Workshop=!#`: the `!` means the transaction has failed.

-- [SQL] Try to keep going
SELECT id, owner, balance_cents FROM accounts ORDER BY id;
-- ERROR:  current transaction is aborted, commands ignored until end of transaction block

-- PREDICT: we type COMMIT. What happens?

-- [SQL] Commit, and look
COMMIT;
-- ROLLBACK      ← you asked for COMMIT and got ROLLBACK
SELECT id, owner, balance_cents FROM accounts ORDER BY id;
--  id | owner | balance_cents
-- ----+-------+---------------
--   1 | You   |         10000
--   2 | Jenny |          5000

-- **Once a statement fails, the transaction is aborted.** You can't commit
-- part of it.


-- Part 7 · Fix the typo ------------------------------------------------------

-- [SQL] Same three statements, right account
BEGIN;
UPDATE accounts SET balance_cents = balance_cents - 8000 WHERE id = 1;
UPDATE accounts SET balance_cents = balance_cents + 8000 WHERE id = 2;
INSERT INTO transfers (request_id, from_id, to_id, amount_cents)
  VALUES ('TR-1', 1, 2, 8000);
COMMIT;
--   BEGIN
--   UPDATE 1
--   UPDATE 1
--   INSERT 0 1
--   COMMIT

-- [SQL] Look
SELECT id, owner, balance_cents FROM accounts ORDER BY id;
--  id | owner | balance_cents
-- ----+-------+---------------
--   1 | You   |          2000
--   2 | Jenny |         13000
SELECT request_id, from_id, to_id, amount_cents FROM transfers ORDER BY created_at;
--  request_id | from_id | to_id | amount_cents
-- ------------+---------+-------+--------------
--  TR-1       |       1 |     2 |         8000

-- All three changes landed together.


-- What to take away ------------------------------------------------------------
--
-- * Every statement is already all-or-nothing.
-- * `BEGIN` … `COMMIT` groups as many statements as you need. `ROLLBACK`
--   discards their changes instead.
-- * An `ERROR` aborts a transaction, but a surprising result doesn't.
--   UPDATE 0 isn't an error: your code has to check, or a constraint has
--   to turn the mistake into one.
-- * Once a statement fails, the transaction is aborted. If you try to
--   `COMMIT`, PostgreSQL rolls it back instead.
--
-- Next: two ATMs withdraw from the same account at the same time.
-- [Exercise 2](/02-lost-updates/) shows that a transaction alone doesn't
-- stop that from going wrong.
