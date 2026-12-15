-- Come Take an ACID Trip With Me · one-time setup.
-- Creates the disposable database acid_trip, its extensions and the starting tables.
-- Run from the repository root (safe to run again; it starts from scratch):
--   docker exec -w / acid-trip psql -U postgres -f workshop/trip/setup.sql
-- Close any open workshop terminals first: dropping the database disconnects them.

\set QUIET 1
\pset footer off

-- Never touch your real databases: everything lives in acid_trip.
\c postgres
DROP DATABASE IF EXISTS acid_trip WITH (FORCE);
CREATE DATABASE acid_trip;
\c acid_trip

-- Contrib extensions used to look inside PostgreSQL (all ship with the postgres image).
CREATE EXTENSION pageinspect;     -- inspect raw heap pages
CREATE EXTENSION pg_walinspect;   -- inspect WAL records
CREATE EXTENSION pgrowlocks;      -- inspect row-level locks
CREATE EXTENSION pg_buffercache;  -- inspect pages in RAM

\unset QUIET
\i workshop/trip/reset.sql
