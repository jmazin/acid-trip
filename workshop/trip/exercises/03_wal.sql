-- ============================================================================
-- Exercise 3 · The write-ahead log and crash recovery
-- ============================================================================
-- Terminals: A, B and Shell (a plain terminal in the repository root).
-- Time: 30–45 min.   Level: intermediate.
-- See lesson 2 for how to open sessions A and B.
--
-- If PostgreSQL crashes, which transactions survive? We'll compare a
-- withdrawal that committed with one that was still in progress.
--
-- The idea, in three sentences:
--   1. PostgreSQL writes changes to a log, the WAL (write-ahead log), before
--      writing the corresponding changes to the table's data file.
--   2. With the default settings, COMMIT waits for the WAL records to be
--      flushed to storage. The table's data file can be updated later.
--   3. After a crash, Postgres replays the WAL. Changes from transactions with
--      a COMMIT record are visible; unfinished transactions are not.
--
-- A flush means asking the operating system to make written data durable on
-- storage, then waiting for confirmation. It's more than handing data to
-- the operating system: data still sitting only in memory could be lost if
-- the machine loses power.
--
-- Writing the WAL first lets PostgreSQL recover after a crash without waiting
-- for every changed table page to be flushed at each commit.
--
-- We'll use `docker kill` to stop PostgreSQL without a clean shutdown. This
-- simulates a PostgreSQL process crash, not a power failure: the operating
-- system and its file cache keep running. The psql sessions disconnect; use
-- the commands in lesson 2 to reconnect after the container restarts.
--
-- [A] Set up the shortcuts
-- Run these commands in A. They define shortcuts we'll use in the exercise.

\set dirty 'SELECT relblocknumber AS page, isdirty FROM pg_buffercache WHERE reldatabase = (SELECT oid FROM pg_database WHERE datname = current_database()) AND relfilenode = pg_relation_filenode(''accounts'') AND relforknumber = 0;'
\set has100 'SELECT position(decode(''1027000000000000'', ''hex'') IN get_raw_page(''accounts'', 0)) > 0 AS in_ram, position(decode(''1027000000000000'', ''hex'') IN pg_read_binary_file(pg_relation_filepath(''accounts''))) > 0 AS in_data_file;'
\set has20 'SELECT position(decode(''d007000000000000'', ''hex'') IN get_raw_page(''accounts'', 0)) > 0 AS in_ram, position(decode(''d007000000000000'', ''hex'') IN pg_read_binary_file(pg_relation_filepath(''accounts''))) > 0 AS in_data_file;'

-- What `:dirty` shows:
-- Postgres doesn't edit the table's data file directly. It loads the table
-- in 8 KB pages into RAM (the "shared buffers") and changes rows there. A
-- changed page awaiting writeback from shared buffers is called DIRTY.
-- A checkpoint or background process can write it to the operating system.

-- `pg_buffercache` lists pages in PostgreSQL's shared buffers. `:dirty` narrows that down
-- to the accounts table and prints one row:

--    page | isdirty
--   ------+---------
--       0 | f

--   page     which 8 KB page of the table. accounts is tiny: only page 0.
--   isdirty  f = the page isn't marked as needing writeback.
--            t = the page has been changed and needs writeback.

-- What `:has100` and `:has20` show:
-- These shortcuts look for the bytes of a balance in the shared buffer and
-- in the data file as read through the operating system:

--   in_ram        is it in the page in RAM? get_raw_page reads the page
--                 through Postgres's RAM.
--   in_data_file  is it in the table's data file? pg_read_binary_file reads
--                 the file through the operating system, skipping Postgres's
--                 RAM. pg_relation_filepath('accounts') is the file's path,
--                 something like base/16384/16390.

-- A file read can be served from the operating system's cache. Finding bytes
-- in the file does not by itself prove they have reached durable storage.
-- The byte search can also find old row versions, not just visible balances.

-- A balance is a bigint: 8 bytes, stored lowest byte first. So they search
-- for these bytes:

--   :has100   10000 = 0x2710  →  10 27 00 00 00 00 00 00
--   :has20     2000 = 0x07D0  →  d0 07 00 00 00 00 00 00


-- Part 1 · Where does a committed withdrawal go? -----------------------------

-- [A] Reset the bank
\i workshop/trip/reset.sql

-- PREDICT: reset.sql just created the accounts table and inserted your $100.
-- Can the bytes for your $100 be read from the table's data file yet?

-- [A] Look
:has100
--  in_ram | in_data_file
-- --------+--------------
--  t      | f              ← usually
:dirty                                                     -- 0 | t
-- If `in_data_file` is false, the bytes aren't in the file as the operating
-- system reads it yet. Background writes can make your result different.

-- [A] Force a checkpoint, then look again
CHECKPOINT;
:has100                                                    -- t | t
:dirty                                                     -- 0 | f
-- The page is no longer marked dirty, and the file read contains $100.
--
-- A CHECKPOINT writes changed pages to the data files and flushes them to
-- storage. It also records a recovery starting point in the WAL: changes
-- before that point are safely reflected in the data files.
-- After a crash, recovery starts from that point instead of replaying the
-- entire WAL. Older WAL files can be recycled once they are no longer needed
-- for other purposes, such as replication or archiving.
-- Postgres runs one automatically every 5 minutes by default
-- (checkpoint_timeout), or sooner if a lot of WAL has piled up.
-- CHECKPOINT; just forces one now.
--
-- We have a clean starting point: the data file says $100.

-- [A] Remember where the WAL ends right now
SELECT pg_current_wal_insert_lsn() AS start_lsn \gset
\echo :start_lsn
-- → something like 0/1A36D50
--
-- That's an LSN, a Log Sequence Number: a position in the WAL, counted in
-- bytes from the very start of the log. Think of the WAL as one endless file
-- that only ever grows. Every record has an LSN, and a later record always
-- has a bigger one. The two halves are hex: 0/1A36D50 means byte 0x1A36D50,
-- about 27 million bytes in.
--
-- Two functions report LSNs we use here:
--   pg_current_wal_insert_lsn()  where the next WAL record will go (in RAM)
--   pg_current_wal_flush_lsn()   how far the WAL is safely on disk
-- So "is my COMMIT record on disk?" just means: is its LSN at or before
-- the flush LSN?

-- [A] Withdraw $80, note the transaction's ID, and commit
BEGIN;
UPDATE accounts SET balance_cents = balance_cents - 8000
WHERE id = 1 AND balance_cents >= 8000
RETURNING balance_cents;                                   -- 2000
SELECT pg_current_xact_id() AS xid \gset
\echo :xid
-- → a number, like 1790
COMMIT;
-- That number is this transaction's ID, its xid. Every transaction that
-- changes data gets one, and every WAL record it writes is stamped with it.
-- That's how recovery connects a change to its COMMIT record: they carry the
-- same xid. Postgres also keeps a small record of every xid's outcome (in
-- progress, committed or aborted), which pg_xact_status() reads in Part 3.

-- PREDICT: COMMIT has returned. Will the file read contain the $20 yet?

-- [A] What did this transaction write to the WAL, and is it on disk?
-- Every WAL record since start_lsn that's stamped with our xid. on_disk:
-- does the record end at or before the flush LSN?
SELECT start_lsn, xid, resource_manager AS rmgr, record_type,
       end_lsn <= pg_current_wal_flush_lsn() AS on_disk
FROM pg_get_wal_records_info(:'start_lsn', pg_current_wal_insert_lsn())
WHERE xid = :'xid'::xid;
--   start_lsn  | xid  |    rmgr     | record_type | on_disk
--  ------------+------+-------------+-------------+---------
--   0/41D27C10 | 1790 | Heap        | HOT_UPDATE  | t
--   0/41D29D48 | 1790 | Transaction | COMMIT      | t
--
-- Two separate records, same xid:
--   1. Heap | HOT_UPDATE   the change: your new $20 row version.
--   2. Transaction | COMMIT   the decision: "transaction 1790 counts."
-- The change is logged first, as it happens. The COMMIT record is logged
-- last, when you type COMMIT. Both are on disk: COMMIT didn't return until
-- the COMMIT record was flushed.
--
--   rmgr         "resource manager": which part of Postgres wrote the record
--                and knows how to replay it. Heap = the table data itself.
--                Transaction = commits and aborts. (Btree = indexes, …)
--   HOT_UPDATE   this is your UPDATE. Postgres has two kinds of update
--                record, and HOT is the cheaper one:
--                  HOT_UPDATE  the new row version fits on the same page and
--                              no indexed column changed. Only the table page
--                              is touched. (HOT = "heap-only tuple".)
--                  UPDATE      an indexed column changed, or the page was
--                              full. The new version needs its own index
--                              entry, so you'd also see Btree | INSERT_LEAF.
--                Changing a balance does not touch an indexed column, so
--                this small example will usually show HOT_UPDATE.
--
-- Remember this pair. In Part 3, one of them will be missing.

-- [A] Is the $20 in the table's data file?
:has20
--  in_ram | in_data_file
-- --------+--------------
--  t      | f              ← usually
:dirty                                                     -- 0 | t
-- If `in_data_file` is false, this file read doesn't find the $20 bytes yet.
-- COMMIT waited for the WAL, not for this table page to be written.
--
-- This is the speed reason from the top of the file, happening for real:
-- the fast append to the WAL before COMMIT returns, the slow page write
-- later. (Sometimes the background writer writes the page early, and you'll
-- see in_data_file = t and isdirty = f. Part 2 still works.)


-- Part 2 · Crash right after COMMIT -------------------------------------------

-- PREDICT: we crash PostgreSQL now. After the restart, which balance will a
-- query see: the original $100 or the committed $20?

-- [Shell] Crash, restart, and read the log (wait a few seconds after start)
--   $ docker kill acid-trip
--   $ docker start acid-trip
--   $ docker logs --tail 10 acid-trip 2>&1
-- database system was not properly shut down; automatic recovery in progress
-- redo starts at 0/…
-- invalid record length at 0/…: expected at least 24, got 0
-- redo done at 0/…
-- checkpoint starting: end-of-recovery immediate wait
-- checkpoint complete: wrote 42 buffers (0.3%); … lsn=0/…, redo lsn=0/…
-- database system is ready to accept connections
--
-- The `redo starts at` and `redo done at` lines show recovery replaying WAL
-- records. The end-of-recovery checkpoint writes recovered pages before
-- PostgreSQL accepts connections. Log messages and positions may vary.

-- [A] Reconnect as A, then set up the balance shortcut again
-- Use the command for A in lesson 2. The old psql session disconnected, so
-- the shortcut needs to be defined again in this new session.

\set has20 'SELECT position(decode(''d007000000000000'', ''hex'') IN get_raw_page(''accounts'', 0)) > 0 AS in_ram, position(decode(''d007000000000000'', ''hex'') IN pg_read_binary_file(pg_relation_filepath(''accounts''))) > 0 AS in_data_file;'

-- [A] Look for the $20 balance
:has20
--  in_ram | in_data_file
-- --------+--------------
--  t      | t
-- The $20 bytes can now be read from the data file. Recovery replayed any
-- necessary WAL and ran a checkpoint before accepting connections.

-- [A] Check the balances PostgreSQL shows now
SELECT owner, balance_cents FROM accounts ORDER BY id;     -- You 2000, Jenny 5000
-- The committed withdrawal survived the crash. Recovery found its WAL records
-- and brought the data file up to date. The SELECT shows the current balances,
-- even if the raw page also contains bytes from an older version.


-- Part 3 · Crash BEFORE COMMIT ------------------------------------------------

-- psql variables vanish when the server dies, so we save the numbers we need
-- to files in /tmp, which survives a restart. \g FILE writes a query's result
-- to a file, and \set NAME `cat FILE` reads it back.

-- [A] Reset, and save where the WAL is now
\i workshop/trip/reset.sql
SELECT pg_current_wal_insert_lsn() \g (tuples_only=on format=unaligned) /tmp/trip_lsn

-- [A] Start a withdrawal and save its transaction ID. Don't commit.
BEGIN;
UPDATE accounts SET balance_cents = balance_cents - 8000
WHERE id = 1 AND balance_cents >= 8000
RETURNING balance_cents;                                   -- 2000
SELECT pg_current_xact_id() \g (tuples_only=on format=unaligned) /tmp/trip_xid
\! cat /tmp/trip_xid
-- → a number, like 1813: this transaction's xid, as in Part 1.

-- [B] Meanwhile Jenny is paid $10, committed
UPDATE accounts SET balance_cents = balance_cents + 1000 WHERE id = 2;
-- There's only one WAL for the whole server. B's COMMIT flushed it to disk,
-- and that took A's UPDATE record along too. So A's uncommitted change is
-- now on disk, in the WAL.

-- PREDICT: we crash PostgreSQL. A's change is in the WAL. Does it count?
-- What are the two balances after the restart?

-- [Shell] Crash and restart
--   $ docker kill acid-trip
--   $ docker start acid-trip

-- [A] Reconnect, reload the saved numbers, look
\set lsn `cat /tmp/trip_lsn`
\set xid `cat /tmp/trip_xid`
\echo :lsn :xid
-- → something like 0/41D2A1B0 1813
-- If xid has a SELECT glued onto it, the lines got joined when you pasted:
-- \set reads to the end of its line and joins everything it finds. Run the
-- two \set lines again, one at a time.

SELECT owner, balance_cents FROM accounts ORDER BY id;     -- You 10000, Jenny 6000
-- Your withdrawal is gone. Jenny's $10 survived.

-- [A] But A's change WAS in the WAL. Here's every record stamped with A's xid:
SELECT start_lsn, xid, resource_manager AS rmgr, record_type
FROM pg_get_wal_records_info(:'lsn', pg_current_wal_insert_lsn())
WHERE xid = :'xid'::xid;
--   start_lsn  | xid  | rmgr | record_type
--  ------------+------+------+-------------
--   0/41D66040 | 1813 | Heap | HOT_UPDATE
--
-- Compare with Part 1. There, the transaction wrote two records: the change
-- (Heap | HOT_UPDATE) and the decision (Transaction | COMMIT). Here there's
-- only the change. The COMMIT record is missing, because A never committed.

SELECT pg_xact_status(:'xid'::xid8);                        -- aborted
-- Recovery replayed A's UPDATE like everything else. But a change only counts
-- if its transaction has a COMMIT record, and A's doesn't. So A's transaction
-- is treated exactly like a ROLLBACK: the $20 version of the row may still
-- be stored, but queries can't see it.

-- What to take away ------------------------------------------------------------
-- With the default durability settings, COMMIT waits for its WAL record to be
-- flushed. The table's data pages can be written later.
--
-- After a PostgreSQL crash, recovery replays the WAL. Committed changes remain
-- visible; changes from unfinished transactions do not.
--
-- This is how the all-or-nothing from lesson 1 survives a database crash.

-- For a deeper look, explore [pg_walinspect](https://www.postgresql.org/docs/17/pgwalinspect.html)
-- and [synchronous_commit](https://www.postgresql.org/docs/17/runtime-config-wal.html#GUC-SYNCHRONOUS-COMMIT).
