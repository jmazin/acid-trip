-- ============================================================================
-- Exercise 3 · The write-ahead log and crash recovery
-- ============================================================================
-- Terminals: A, B and Shell (a plain terminal in the repository root).
-- Time: 30–45 min.   Level: intermediate.
--
-- The ATM just told you that your withdrawal went through. A second later, the
-- database crashes. Was the ATM telling the truth? We'll make a withdrawal, then
-- look at what PostgreSQL stores before and after a crash.
--
-- We'll use `docker kill` to stop the PostgreSQL container abruptly, then
-- restart it to watch recovery. This simulates a PostgreSQL crash: Docker
-- Desktop and your computer keep running, so it isn't a power failure.
-- The operating system may still have file data cached in memory. The psql
-- sessions disconnect when the container stops.
--
-- See [Two ATMs, one balance](/lessons/two-atms-one-balance/) for how to open sessions A and B,
-- and reconnect after the container restarts.
--
-- Part 1 · Where does a committed withdrawal go? -----------------------------

-- [A] Reset the bank
\i workshop/trip/reset.sql

-- PREDICT: `reset.sql` just created the `accounts` table and inserted your $200.
-- Where is this information stored?

-- [A] Look for the $200 balance
\set has200 'SELECT position(decode(''c800000000000000'', ''hex'') IN get_raw_page(''accounts'', 0)) > 0 AS in_ram, position(decode(''c800000000000000'', ''hex'') IN pg_read_binary_file(pg_relation_filepath(''accounts''))) > 0 AS in_data_file;'
:has200
--  in_ram | in_data_file
-- --------+--------------
--  t      | f              ← usually

-- PostgreSQL keeps table pages in *memory* and stores them in *data files*.
--
-- `:has200` looks for the $200 balance in PostgreSQL's memory and in the
-- table's data file. `t` means it was found; `f` means it wasn't.

-- (We're actually just searching for a byte pattern here. For $200, the shortcut looks
-- for `c8 00 00 00 00 00 00 00`: 200 in hexadecimal is `c8`, stored as an
-- eight-byte `bigint`, lowest byte first.)

-- A simplified picture of a typical result after the reset:

--   PostgreSQL memory                   accounts data file
--   +------------------------+          +------------------------+
--   | Page 0                 |          |                        |
--   | id | owner | balance   |          |                        |
--   |  1 | You   | $200      |          |                        |
--   | Dirty: yes             |          |                        |
--   +------------------------+          +------------------------+

-- The reset inserted the starting balances, changing the page in memory.
-- In this result, PostgreSQL hasn't written the $200 to the data file yet.
-- The insert committed, so how could PostgreSQL recover the balance after
-- a crash?

-- Why keep changes in memory instead of writing them straight to storage?
-- A transaction can change several table pages. Writing all those pages to
-- storage and waiting for each write to finish before committing can be slow.
-- But if PostgreSQL crashes before the pages are written, how can a committed
-- transaction survive?

-- PostgreSQL records changes in a *write-ahead log* (WAL). With the default
-- settings, `COMMIT` waits for the WAL to be flushed to storage (written
-- durably, with confirmation from the operating system), while the table pages
-- can be written later. After a crash, PostgreSQL can use the WAL to recover
-- committed changes.

-- Here's a simplified picture of the reset. The WAL contains records of
-- changes and commits, rather than a copy of the table:

--   PostgreSQL memory       Storage
--   +------------------+    +--------------------------------------------------+
--   | balance: $200    |    | accounts data file     write-ahead log           |
--   | dirty: yes       |    | +------------------+   +----------------------+  |
--   |                  |    | |                  |   | account change       |  |
--   |                  |    | |                  |   | COMMIT (flushed)     |  |
--   +------------------+    | +------------------+   +----------------------+  |
--                           +--------------------------------------------------+

-- Before PostgreSQL 7.1 introduced WAL in 2001, PostgreSQL forced data
-- modifications to disk before each commit. Some users disabled those
-- flushes for speed, at the risk of corruption after a crash. The
-- [7.1 release notes](https://www.postgresql.org/docs/7.1/release-7-1.html)
-- describe how WAL improved performance.

-- [A] Check whether the page is dirty
\set dirty 'SELECT relblocknumber AS page, isdirty FROM pg_buffercache WHERE reldatabase = (SELECT oid FROM pg_database WHERE datname = current_database()) AND relfilenode = pg_relation_filenode(''accounts'') AND relforknumber = 0;'
:dirty                                                     -- 0 | t
-- PostgreSQL loads table data into memory in 8 KB pages. `:dirty` checks the
-- `accounts` page: `t` means it has changed and needs to be written to the
-- data file; `f` means it isn't marked for writing. The reset usually leaves
-- page 0 dirty.
--
-- Background writes can make your results different.

-- [A] Force a checkpoint, then look again
CHECKPOINT;
:has200                                                    -- t | t
:dirty                                                     -- 0 | f
-- The page is no longer marked dirty, and the file read contains $200.

--   PostgreSQL memory                   accounts data file
--   +------------------------+          +------------------------+
--   | Page 0                 |          |                        |
--   | id | owner | balance   |          | id | owner | balance   |
--   |  1 | You   | $200      |          |  1 | You   | $200      |
--   | Dirty: no              |          |                        |
--   +------------------------+          +------------------------+

-- A `CHECKPOINT` writes changed pages to the data files and flushes them to
-- storage. It also records a recovery starting point in the WAL: changes
-- before that point are safely reflected in the data files.
-- After a crash, recovery starts from that point instead of replaying the
-- entire WAL. Older WAL files can be recycled once they are no longer needed
-- for other purposes, such as replication or archiving.
-- Postgres runs one automatically every 5 minutes by default
-- (`checkpoint_timeout`), or sooner if a lot of WAL has piled up.
-- `CHECKPOINT;` just forces one now.
--
-- We have a clean starting point: the data file says $200.

-- PostgreSQL records changes in the WAL before writing the corresponding
-- changes to the table's data file. Let's find what our withdrawal writes
-- to that log.

-- [A] Remember where the WAL ends right now
SELECT pg_current_wal_insert_lsn() AS start_lsn \gset
\echo :start_lsn
-- → something like 0/1A36D50

-- `\gset` is a psql command that saves the result in a variable, here
-- `start_lsn`. `\echo` displays it, and `:start_lsn` uses its value.

-- That's an LSN, a Log Sequence Number: a position in the WAL, counted in
-- bytes from the very start of the log. Think of the WAL as one endless file
-- that only ever grows. Every record has an LSN, and a later record has a
-- bigger one. An LSN such as `0/1A36D50` represents one position in the WAL.
-- We'll use it to find the records written by our transaction. For details on
-- the format, see the [PostgreSQL documentation](https://www.postgresql.org/docs/17/datatype-pg-lsn.html).

-- For example, the WAL might look like this (your positions will differ):

--   LSN              WAL record
--   0/41D27C10  -->  account update
--   0/41D29D48  -->  COMMIT

-- The LSN marks where a record starts; it isn't the record itself.

-- Two functions report LSNs we use here:
--   pg_current_wal_insert_lsn()  where the next WAL record will go (in RAM)
--   pg_current_wal_flush_lsn()   how far the WAL is safely on disk

-- The flush LSN marks how far PostgreSQL has flushed the WAL. If a record
-- ends at or before that position, the whole record has been flushed.
-- A flush asks the operating system to make data durable on storage and waits
-- for confirmation. Until then, data might still be in memory and could be
-- lost if the machine loses power.

-- [A] Withdraw $80, note the transaction's ID, and commit
BEGIN;
UPDATE accounts SET balance = balance - 80
WHERE id = 1
RETURNING balance;                                   -- 120
SELECT pg_current_xact_id() AS xid \gset
\echo :xid
-- → a number, like 1790
COMMIT;
-- That number is this transaction's ID, its *xid*. Every transaction that
-- changes data gets one, and every WAL record it writes is stamped with it.
-- That's how recovery connects a change to its COMMIT record: they carry the
-- same xid. Postgres also keeps a small record of every xid's outcome (in
-- progress, committed or aborted). We'll look one up in the next lesson.

-- PREDICT: `COMMIT` has returned. Will the file read contain the $120 yet?

-- [A] What did this transaction write to the WAL, and is it on disk?
-- This query finds WAL records written by our transaction since `start_lsn`.
-- `on_disk` shows whether each record ends at or before the flush LSN:
-- `t` confirms it has been flushed.
SELECT start_lsn, xid, resource_manager AS rmgr, record_type,
       end_lsn <= pg_current_wal_flush_lsn() AS on_disk
FROM pg_get_wal_records_info(:'start_lsn', pg_current_wal_insert_lsn())
WHERE xid = :'xid'::xid;
--   start_lsn  | xid  |    rmgr     | record_type | on_disk
--  ------------+------+-------------+-------------+---------
--   0/41D27C10 | 1790 | Heap        | HOT_UPDATE  | t
--   0/41D29D48 | 1790 | Transaction | COMMIT      | t

-- These two records have the same transaction ID. `Heap | HOT_UPDATE`
-- records the change to the row; `Transaction | COMMIT` records the commit.
-- The change was logged first. With the default settings, `COMMIT` waits for
-- its WAL record to be flushed before returning. In the next lesson, one of
-- these records will be missing.

-- `rmgr` means resource manager: the part of PostgreSQL responsible for the
-- record. `HOT_UPDATE` is a type of update that can avoid updating indexes.
-- This small example will usually produce one because the balance isn't indexed.

-- [A] Check the balance PostgreSQL shows
SELECT id, owner, balance FROM accounts ORDER BY id;
--  id | owner | balance
-- ----+-------+---------
--   1 | You   |     120
--   2 | Jenny |      50

-- The committed $120 balance is visible to queries. Now let's see whether its
-- bytes can also be found in the shared buffer and in the data file.

-- [A] Is the $120 in the table's data file?
\set has120 'SELECT position(decode(''7800000000000000'', ''hex'') IN get_raw_page(''accounts'', 0)) > 0 AS in_ram, position(decode(''7800000000000000'', ''hex'') IN pg_read_binary_file(pg_relation_filepath(''accounts''))) > 0 AS in_data_file;'
:has120
--  in_ram | in_data_file
-- --------+--------------
--  t      | f              ← usually
:dirty                                                     -- 0 | t
-- The `SELECT` showed the $120 balance. If `in_ram` is true, `:has120` also
-- found the $120 bytes in PostgreSQL's shared buffer. If `in_data_file` is
-- false, this file read doesn't find them there yet.
-- `COMMIT` waited for the WAL to be flushed, but it didn't have to wait for
-- this table page to be written. PostgreSQL can write the page later, which
-- helps keep commits fast.
--
-- Sometimes PostgreSQL writes the page before you check. You may see
-- `in_data_file = t` and `isdirty = f`; the crash exercise still works.


-- Part 2 · Crash right after COMMIT -------------------------------------------

-- PREDICT: we crash PostgreSQL now. After the restart, which balance will a
-- query see: the original $200 or the committed $120?

-- [Shell] Crash PostgreSQL
--   $ docker kill acid-trip

-- [Shell] Restart PostgreSQL
--   $ docker start acid-trip

-- [Shell] Wait a few seconds, then read the log
--   $ docker logs --tail 10 acid-trip
-- database system was not properly shut down; automatic recovery in progress
-- redo starts at 0/…
-- invalid record length at 0/…: expected at least 24, got 0
-- redo done at 0/…
-- checkpoint starting: end-of-recovery immediate wait
-- checkpoint complete: wrote 42 buffers (0.3%); … lsn=0/…, redo lsn=0/…
-- database system is ready to accept connections

-- The `redo starts at` and `redo done at` lines show recovery replaying WAL
-- records. The end-of-recovery checkpoint writes recovered pages before
-- PostgreSQL accepts connections. Changes from committed transactions become
-- visible again; changes from unfinished transactions do not. Log messages
-- and positions may vary.

-- [A] Reconnect as A, then set up the balance shortcut again
-- Use the command for A from [Two ATMs, one balance](/lessons/two-atms-one-balance/). The old psql session disconnected, so
-- the shortcut needs to be defined again in this new session.

\set has120 'SELECT position(decode(''7800000000000000'', ''hex'') IN get_raw_page(''accounts'', 0)) > 0 AS in_ram, position(decode(''7800000000000000'', ''hex'') IN pg_read_binary_file(pg_relation_filepath(''accounts''))) > 0 AS in_data_file;'
:has120
--  in_ram | in_data_file
-- --------+--------------
--  t      | t

-- The $120 bytes can now be read from the data file. Recovery replayed any
-- necessary WAL and ran a checkpoint before accepting connections.

-- [A] Check the balances PostgreSQL shows now
SELECT owner, balance FROM accounts ORDER BY id;     -- You 120, Jenny 50
-- The committed withdrawal survived the crash. Recovery found its WAL records
-- and brought the data file up to date. The SELECT shows the current balances,
-- even if the raw page also contains bytes from an older version.
--
-- A committed withdrawal survives. But what if PostgreSQL crashes halfway
-- through a transaction, before the `COMMIT`?


-- Part 3 · Crash BEFORE COMMIT ------------------------------------------------

-- This time, an ATM takes $80 off your balance, but PostgreSQL crashes before
-- the transaction commits. Is your money gone?
--
-- We'll look for the unfinished withdrawal after the crash. psql variables vanish when the server dies, so we save the numbers we need
-- to files in /tmp, which survives a restart. \g FILE writes a query's result
-- to a file, and \set NAME `cat FILE` reads it back.

-- [A] Reset the bank
\i workshop/trip/reset.sql

-- [A] Save where the WAL is now
SELECT pg_current_wal_insert_lsn() \g (tuples_only=on format=unaligned) /tmp/trip_lsn

-- [A] Start a withdrawal and save its transaction ID. Don't commit.
BEGIN;
UPDATE accounts SET balance = balance - 80
WHERE id = 1
RETURNING balance;                                   -- 120
SELECT pg_current_xact_id() \g (tuples_only=on format=unaligned) /tmp/trip_xid
\! cat /tmp/trip_xid
-- → a number, like 1813: this transaction's xid, as in the previous lesson.

-- [B] Meanwhile Jenny is paid $10, committed
UPDATE accounts SET balance = balance + 10 WHERE id = 2;
-- B isn't in an explicit transaction, so its update commits on its own. There's
-- only one WAL for the whole server. B's commit flushed it to disk, and that
-- took A's `UPDATE` record along too. So A's uncommitted change is
-- now on disk, in the WAL.

-- PREDICT: we crash PostgreSQL. A's change is in the WAL. Does it count?
-- What are the two balances after the restart?

-- [Shell] Crash and restart
--   $ docker kill acid-trip
--   $ docker start acid-trip

-- Wait a few seconds before reconnecting. If you see "the database system is
-- not yet accepting connections", PostgreSQL is still recovering. Try again.

-- [A] Reconnect, reload the saved numbers, look
\set lsn `cat /tmp/trip_lsn`
\set xid `cat /tmp/trip_xid`
\echo :lsn :xid
-- → something like 0/41D2A1B0 1813

SELECT owner, balance FROM accounts ORDER BY id;     -- You 200, Jenny 60
-- Your withdrawal is gone. Jenny's $10 survived.

-- [A] But A's change WAS in the WAL. Here's every record stamped with A's xid:
SELECT start_lsn, xid, resource_manager AS rmgr, record_type
FROM pg_get_wal_records_info(:'lsn', pg_current_wal_insert_lsn())
WHERE xid = :'xid'::xid;
--   start_lsn  | xid  | rmgr | record_type
--  ------------+------+------+-------------
--   0/41D66040 | 1813 | Heap | HOT_UPDATE

-- Compare with the previous lesson. There, the transaction wrote two records:
-- the change (Heap | HOT_UPDATE) and the decision (Transaction | COMMIT). Here there's
-- only the change. The `COMMIT` record is missing, because A never committed.

SELECT pg_xact_status(:'xid'::xid8);                        -- aborted
-- Recovery replayed A's `UPDATE` like everything else. But a change only counts
-- if its transaction has a `COMMIT` record, and A's doesn't. So A's transaction
-- is treated like a `ROLLBACK`: the $120 version of the row may still
-- be stored, but queries can't see it. PostgreSQL can eventually reclaim
-- that space for reuse.
--
-- So PostgreSQL can store more than one version of a row at once. Can we see them?

-- What to take away ------------------------------------------------------------
--
-- * With the default durability settings, `COMMIT` waits for its WAL record
--   to be flushed. The table's data pages can be written later.
-- * After a PostgreSQL crash, recovery replays the WAL. Committed changes
--   remain visible; changes from unfinished transactions do not.
--
-- For a deeper look, explore [pg_walinspect](https://www.postgresql.org/docs/17/pgwalinspect.html)
-- and [synchronous_commit](https://www.postgresql.org/docs/17/runtime-config-wal.html#GUC-SYNCHRONOUS-COMMIT).
--
-- Next: how can two transactions see different versions of the same row?
-- [The MVCC lesson](/lessons/postgresql-row-versions/) explores multiversion concurrency control (MVCC).
