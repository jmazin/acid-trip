-- ============================================================================
-- Exercise 1 · All or nothing
-- ============================================================================
-- Terminals: A.   Time: 15 min.   Level: introductory.
--
-- The problem: you send Jenny $80. That's two changes: take $80 out of your
-- account, put $80 into hers. If the first happens and the second doesn't,
-- the money is gone. How do we make two changes happen together, or not at
-- all?
--
-- Money is stored in cents: 10000 is $100.00, and 2000 is $20.00.
--
-- Shape of every step:  -- [terminal] what happens.


-- Part 1 · You're already using transactions ---------------------------------

-- [A] Reset the bank
\i workshop/trip/reset.sql
--  1 | You   | 10000
--  2 | Jenny |  5000

-- PREDICT: the bank charges everyone a $60 fee in one statement. You have
-- $100, Jenny has $50. What happens to your balance?

-- [A] Charge the fee
UPDATE accounts SET balance_cents = balance_cents - 6000;
-- ERROR:  new row for relation "accounts" violates check constraint "accounts_balance_cents_check"
-- DETAIL:  Failing row contains (2, Jenny, -1000).

-- [A] Look
SELECT id, owner, balance_cents FROM accounts ORDER BY id;
--  1 | You   | 10000      ← your $60 never came out
--  2 | Jenny |  5000

-- The DETAIL line names Jenny's row, so the database had already worked out
-- your new balance and moved on to hers before it failed. It undid yours too.
-- Every statement is all-or-nothing, even without BEGIN: one statement is
-- one transaction.


-- Part 2 · A transfer is two statements --------------------------------------

-- [A] Send Jenny $80, with a typo in her account number
UPDATE accounts SET balance_cents = balance_cents - 8000 WHERE id = 1;
-- UPDATE 1
UPDATE accounts SET balance_cents = balance_cents + 8000 WHERE id = 99;
-- UPDATE 0      ← no error. Nothing matched, and Postgres is fine with that.

-- [A] Look
SELECT id, owner, balance_cents FROM accounts ORDER BY id;
--  1 | You   | 2000       ← $80 gone
--  2 | Jenny | 5000       ← never arrived

-- Each statement was its own transaction. The first one finished and
-- committed before the second one ran. We need a way to group them.


-- Part 3 · BEGIN: group statements, and change your mind ---------------------

-- [A] Reset, and start a transaction
\i workshop/trip/reset.sql
BEGIN;
-- Your prompt changes: =*#  (the * means "inside a transaction")

-- [A] Withdraw $80, and look
UPDATE accounts SET balance_cents = balance_cents - 8000 WHERE id = 1;
SELECT balance_cents FROM accounts WHERE id = 1;           -- 2000

-- PREDICT: we change our mind and ROLLBACK. What's the balance?

-- [A] Change your mind
ROLLBACK;
SELECT balance_cents FROM accounts WHERE id = 1;           -- 10000
-- Everything since BEGIN is undone.

-- [A] Same again, but this time make it stick
BEGIN;
UPDATE accounts SET balance_cents = balance_cents - 8000 WHERE id = 1;
COMMIT;
SELECT balance_cents FROM accounts WHERE id = 1;           -- 2000
-- BEGIN opens the group. COMMIT keeps everything in it. ROLLBACK throws
-- everything in it away.


-- Part 4 · Wrap the transfer. Does that fix it? ------------------------------

-- [A] Reset, then the same typo, inside BEGIN … COMMIT
\i workshop/trip/reset.sql
BEGIN;
UPDATE accounts SET balance_cents = balance_cents - 8000 WHERE id = 1;
-- UPDATE 1
UPDATE accounts SET balance_cents = balance_cents + 8000 WHERE id = 99;
-- UPDATE 0

-- PREDICT: we COMMIT. Is the money safe now?

-- [A] Commit and look
COMMIT;
SELECT id, owner, balance_cents FROM accounts ORDER BY id;
--  1 | You   | 2000       ← still gone
--  2 | Jenny | 5000

-- A transaction can only roll back if something goes wrong, and UPDATE 0
-- isn't "wrong" to the database. You told it to COMMIT, so it did.
-- Something has to notice.


-- Part 5 · You notice. You are the app ---------------------------------------

-- [A] Reset, and the same typo again
\i workshop/trip/reset.sql
BEGIN;
UPDATE accounts SET balance_cents = balance_cents - 8000 WHERE id = 1;
-- UPDATE 1
UPDATE accounts SET balance_cents = balance_cents + 8000 WHERE id = 99;
-- UPDATE 0      ← that's wrong: Jenny's account didn't change. Don't commit.

-- [A] Look before deciding
SELECT id, owner, balance_cents FROM accounts ORDER BY id;
--  1 | You   | 2000       ← the debit is real… for now
--  2 | Jenny | 5000

-- [A] Throw it away
ROLLBACK;
SELECT id, owner, balance_cents FROM accounts ORDER BY id;
--  1 | You   | 10000      ← back
--  2 | Jenny |  5000

-- Real app code does exactly this: check the row count, ROLLBACK if it's off.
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
--
-- The throw is you noticing UPDATE 0. The catch is you typing ROLLBACK.
-- A real database error (like the CHECK in Part 1) lands in the same catch.
--
-- Why pool.connect() and not pool.query()? Each pool.query() can go out on a
-- different connection. BEGIN would open a transaction on one connection
-- while the UPDATEs autocommit on others. No error, and no transaction.
--
-- And if the process crashes between the two UPDATEs? The connection drops,
-- and Postgres rolls back everything that wasn't committed. (Exercise 4
-- shows how.)


-- Part 6 · Make the database notice ------------------------------------------

-- Record the transfer too. The foreign key on transfers.to_id says to_id
-- must be a real account, so the typo becomes a real error.

-- [A] The same typo, plus the transfer record
BEGIN;
UPDATE accounts SET balance_cents = balance_cents - 8000 WHERE id = 1;
-- UPDATE 1
UPDATE accounts SET balance_cents = balance_cents + 8000 WHERE id = 99;
-- UPDATE 0
INSERT INTO transfers (request_id, from_id, to_id, amount_cents)
  VALUES ('TR-3', 1, 99, 8000);
-- ERROR:  insert or update on table "transfers" violates foreign key constraint "transfers_to_id_fkey"
-- DETAIL:  Key (to_id)=(99) is not present in table "accounts".
-- Your prompt changes: =!#  (the ! means "this transaction has failed")

-- [A] Try to keep going
SELECT id, owner, balance_cents FROM accounts ORDER BY id;
-- ERROR:  current transaction is aborted, commands ignored until end of transaction block

-- PREDICT: we type COMMIT. What happens?

-- [A] Commit, and look
COMMIT;
-- ROLLBACK      ← you asked for COMMIT and got ROLLBACK
SELECT id, owner, balance_cents FROM accounts ORDER BY id;
--  1 | You   | 10000
--  2 | Jenny |  5000

-- Once anything inside a transaction fails, the whole transaction is dead.
-- You can't commit part of it.


-- Part 7 · Fix the typo ------------------------------------------------------

-- [A] Same three statements, right account
BEGIN;
UPDATE accounts SET balance_cents = balance_cents - 8000 WHERE id = 1;
-- UPDATE 1
UPDATE accounts SET balance_cents = balance_cents + 8000 WHERE id = 2;
-- UPDATE 1
INSERT INTO transfers (request_id, from_id, to_id, amount_cents)
  VALUES ('TR-3', 1, 2, 8000);
-- INSERT 0 1
COMMIT;
-- COMMIT

-- [A] Look
SELECT id, owner, balance_cents FROM accounts ORDER BY id;
--  1 | You   |  2000
--  2 | Jenny | 13000
SELECT request_id, from_id, to_id, amount_cents FROM transfers ORDER BY created_at;
--  TR-1 | 1 | 2 | 2500
--  TR-2 | 1 | 2 | 1500
--  TR-3 | 1 | 2 | 8000

-- All three changes landed together.


-- What to take away ------------------------------------------------------------
--
--   * Every statement is already all-or-nothing.
--   * BEGIN … COMMIT stretches that to as many statements as you need.
--     ROLLBACK throws them all away.
--   * A transaction rolls back on an ERROR, not on a surprising result.
--     UPDATE 0 isn't an error: your code has to check, or a constraint has
--     to turn the mistake into one.
--   * Once a statement fails, the transaction is dead. COMMIT becomes
--     ROLLBACK.
--
-- Next: two ATMs withdraw from the same account at the same time. Exercise 2
-- shows that a transaction alone doesn't stop that from going wrong.