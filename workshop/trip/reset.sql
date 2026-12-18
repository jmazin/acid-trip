-- Reset the bank to its starting state. Every exercise begins with:
--   \i workshop/trip/reset.sql
-- If this hangs, another terminal may still have a transaction open: type
-- ROLLBACK; in that terminal.

\set echo_before :ECHO
\set ECHO none
SELECT current_database() = 'acid_trip' AS in_acid_trip \gset
\if :in_acid_trip
\set QUIET 1
SET client_min_messages = warning;
DROP TABLE IF EXISTS trip_cards, receipts, transfers, accounts;

-- Money is stored as whole dollars for this workshop. CHECK: no account may go negative.
CREATE TABLE accounts (
  id            int    PRIMARY KEY,
  owner         text   NOT NULL,
  balance       bigint NOT NULL CHECK (balance >= 0)
);

-- One row per approved ATM withdrawal, identified by request_id.
CREATE TABLE receipts (
  request_id   text        PRIMARY KEY,
  account_id   int         NOT NULL REFERENCES accounts(id),
  amount       bigint      NOT NULL CHECK (amount > 0),
  created_at   timestamptz NOT NULL DEFAULT now()
);

-- One row per completed transfer. request_id comes from the web form.
CREATE TABLE transfers (
  request_id   text        PRIMARY KEY,
  from_id      int         NOT NULL REFERENCES accounts(id),
  to_id        int         NOT NULL REFERENCES accounts(id),
  amount       bigint      NOT NULL CHECK (amount > 0),
  created_at   timestamptz NOT NULL DEFAULT now()
);

INSERT INTO accounts VALUES (1, 'You', 200), (2, 'Jenny', 50);   -- $200 and $50

RESET client_min_messages;
\unset QUIET
\set ECHO :echo_before
SELECT id, owner, balance FROM accounts ORDER BY id;
\else
\echo 'reset.sql only runs in the acid_trip database. See README for connection commands.'
\set ECHO :echo_before
\endif
