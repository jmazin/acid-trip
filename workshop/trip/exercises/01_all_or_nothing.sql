-- ============================================================================
-- Exercise 1 · All or nothing
-- ============================================================================
-- Terminals: two.   Time: 35–45 min.   Level: introductory.
--
-- A transaction groups database changes so they happen together or not at all.
-- Let's start with a single statement and see what happens when it fails.
--
-- Before you begin, follow the [setup instructions](/).
--
-- Part 1 · One update, two rows ---------------------------------------------

-- [A] Look at the accounts
-- The `accounts` table holds your balance and Jenny's.

SELECT id, owner, balance FROM accounts ORDER BY id;
--  id | owner | balance
-- ----+-------+---------
--   1 | You   |     200
--   2 | Jenny |      50

-- [A] Inspect the accounts table
-- The table has a rule that prevents balances from going below zero.

\d accounts

-- Under "Check constraints", find `CHECK (balance >= 0)`. If the
-- output opens in a pager, press `q` to return to the PostgreSQL prompt.

-- [A] Charge the fee
-- The bank is charging a $60 fee to every account. You have $200, so your
-- account can cover it. Jenny has $50, so hers can't. We'll try to charge
-- both accounts at once with a single `UPDATE`.

-- PREDICT: what happens to your balance when we run the statement?

UPDATE accounts SET balance = balance - 60;
-- ERROR:  new row for relation "accounts" violates check constraint "accounts_balance_check"
-- DETAIL:  Failing row contains (2, Jenny, -10).

-- Without a `WHERE` clause, the statement attempts to charge every account.
-- Jenny's new balance would be -10, which breaks the rule.

-- [A] Look at the balances
SELECT id, owner, balance FROM accounts ORDER BY id;
--  id | owner | balance
-- ----+-------+---------
--   1 | You   |     200
--   2 | Jenny |      50

-- Your balance is unchanged too. **A single statement is atomic** (all-or-nothing):
-- when the fee fails for Jenny, none of the statement's changes are saved.

-- PostgreSQL's [transaction tutorial](https://www.postgresql.org/docs/current/tutorial-transactions.html)
-- explains:

-- > PostgreSQL actually treats every SQL statement as being executed within a
-- > transaction. If you do not issue a `BEGIN` command, then each individual
-- > statement has an implicit `BEGIN` and (if successful) `COMMIT` wrapped
-- > around it. A group of statements surrounded by `BEGIN` and `COMMIT` is
-- > sometimes called a *transaction block*.

-- Part 2 · The withdrawal that went missing -----------------------------------

-- In the previous lesson, we used `SET balance = balance - 150` in the `UPDATE`.
-- Sometimes an app reads data first so it can make a decision before
-- updating. Suppose an ATM app uses a separate `SELECT` to check whether a
-- withdrawal can be covered, then calculates and saves the new balance.
-- What if two ATMs both read before either one saves its result?
--
-- Use the A and B connections you opened during setup. Resetting in A
-- resets the shared practice tables for both connections.

-- [A] Reset the bank
\i workshop/trip/reset.sql

-- As before, A wants to withdraw $150 and B wants to withdraw $10. Each
-- statement below runs in its own transaction. Follow the steps in order,
-- switching connections.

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

-- Both apps saw $200 and decided there was enough for their withdrawal.
-- A calculates $200 - $150 = $50; B calculates $200 - $10 = $190. We'll
-- write those calculated numbers as the apps would.

-- [A] Save A's result
UPDATE accounts SET balance = 50 WHERE id = 1;

-- PREDICT: what balance will be left after B saves its result?

-- [B] Save B's result and check
UPDATE accounts SET balance = 190 WHERE id = 1;
SELECT balance FROM accounts WHERE id = 1;
--  balance
-- ---------
--      190

-- B overwrote A's change with a value calculated from the old balance. This
-- is a *lost update*: both withdrawals total $160, so the balance should be $40.

-- Part 3 · One transfer, two statements ---------------------------------------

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

-- Section · When a step fails -------------------------------------------------

-- Let's try the $250 transfer again, this time in a transaction. We'll deposit
-- the money into Jenny's account first and check the balance, then try the
-- withdrawal.

-- [A] Reset the bank and deposit $250 inside a transaction
\i workshop/trip/reset.sql
BEGIN;
UPDATE accounts SET balance = balance + 250 WHERE id = 2;
SELECT id, owner, balance FROM accounts ORDER BY id;
--  id | owner | balance
-- ----+-------+---------
--   1 | You   |     200
--   2 | Jenny |     300

-- [`BEGIN`](https://www.postgresql.org/docs/17/sql-begin.html) starts a
-- transaction. A's prompt now includes a `*`, for example `A[123]*=#`.
-- Jenny's balance has changed inside the transaction, but the deposit is not
-- committed yet.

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
-- ends. Normally, [`COMMIT`](https://www.postgresql.org/docs/17/sql-commit.html)
-- saves the changes and ends the transaction. What happens to Jenny's deposit
-- if we try to commit this aborted transaction?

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
-- Next, we'll see what can happen when two connections update the same balance.


-- What to take away ------------------------------------------------------------
--
-- * By default, each statement is its own transaction. A single statement's
--   changes happen together or not at all.
-- * `BEGIN` groups statements in a transaction. `COMMIT` saves their changes;
--   `ROLLBACK` discards them.
-- * An error aborts an open transaction; its changes must be rolled back.
--
