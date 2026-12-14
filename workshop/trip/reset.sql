-- Reset the bank to its starting state. Every exercise begins with:
--   \i workshop/trip/reset.sql
-- If this hangs, another terminal still has a transaction open: type ROLLBACK;
-- there (or run :kick in the Observer).

\set echo_before :ECHO
\set ECHO none
SELECT current_database() = 'acid_trip' AS in_acid_trip \gset
\if :in_acid_trip
\set QUIET 1
SET client_min_messages = warning;
DROP TABLE IF EXISTS receipts, transfers, accounts;

-- Money is always integer cents. CHECK: no account may go negative.
CREATE TABLE accounts (
  id            int    PRIMARY KEY,
  owner         text   NOT NULL,
  balance_cents bigint NOT NULL CHECK (balance_cents >= 0)
);

-- One row per approved ATM withdrawal. request_id is the ATM's idempotency key.
CREATE TABLE receipts (
  request_id   text        PRIMARY KEY,
  account_id   int         NOT NULL REFERENCES accounts(id),
  amount_cents bigint      NOT NULL CHECK (amount_cents > 0),
  created_at   timestamptz NOT NULL DEFAULT now()
);

-- One row per completed transfer. request_id comes from the web form.
CREATE TABLE transfers (
  request_id   text        PRIMARY KEY,
  from_id      int         NOT NULL REFERENCES accounts(id),
  to_id        int         NOT NULL REFERENCES accounts(id),
  amount_cents bigint      NOT NULL CHECK (amount_cents > 0),
  created_at   timestamptz NOT NULL DEFAULT now()
);

INSERT INTO accounts VALUES (1, 'You', 10000), (2, 'Jenny', 5000);   -- $100 and $50

-- Two example transfers you sent Jenny earlier this month.
INSERT INTO transfers VALUES
  ('TR-1', 1, 2, 2500, '2026-12-01 09:00+00'),
  ('TR-2', 1, 2, 1500, '2026-12-05 18:30+00');

RESET client_min_messages;
\unset QUIET
\set ECHO :echo_before
SELECT id, owner, balance_cents FROM accounts ORDER BY id;
\else
\echo 'reset.sql only runs in the acid_trip database. Connect with workshop/trip/psql.sh'
\set ECHO :echo_before
\endif
