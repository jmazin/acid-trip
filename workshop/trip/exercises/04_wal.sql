-- ============================================================================
-- Exercise 4 · The write-ahead log and crash recovery
-- ============================================================================
-- Terminals: A, B and Shell (a plain terminal in the repository root).
-- Time: 20 min.   Level: introductory.
--
-- The problem: the power goes out in the middle of the day. Some
-- withdrawals had committed, some were halfway through. After the restart,
-- which ones count?
--
-- The idea, in three sentences:
--   1. Every change is written to a log, the WAL (write-ahead log), BEFORE
--      it goes into the table's data file.
--   2. COMMIT waits until your changes and a COMMIT record are safely on disk
--      in the WAL. The table's data file is updated later, in the background.
--   3. After a crash, Postgres replays the WAL. Changes from transactions with
--      a COMMIT record count. Everything else is thrown away.
--
-- Why not just write the data files at COMMIT? Two problems:
--
--   Speed. A transfer changes two account rows, which in a real table sit on
--   different pages in different places on disk. Add the indexes and the
--   transfers row, and COMMIT would have to write several 8 KB pages (even
--   if only 8 bytes changed in each), scattered across the disk, and wait for
--   every one. With a WAL, COMMIT appends a few small records to the end of
--   one file and waits for one flush. The page writes happen later, in the
--   background, and many changes to the same page go out together.
--
--   Crashes. Say Postgres writes the debit page, then dies before the credit
--   page. On disk, $80 has left your account and never reached Jenny's, and
--   nothing on disk says what was in progress. So after the restart Postgres
--   can't finish the transfer or undo it. (Even one page isn't safe: an 8 KB
--   page spans several disk sectors, and a power cut can leave it half old
--   and half new, a "torn page".)
--   With a WAL, the plan is written down before any data page is touched.
--   After a crash, Postgres reads the log. COMMIT record: redo the change.
--   No COMMIT record: it doesn't count. The data files can be in any state,
--   because the WAL says what they should hold.
--
-- In short: the WAL is a crash-safe record of what should happen, so the
-- data files can be updated later, in any order. (The same log also drives
-- replication, where standby servers replay the primary's WAL, and
-- point-in-time recovery.)
--
-- "Just write to disk" isn't hypothetical: it's how Postgres worked until
-- version 7.1 (April 2001). Before each COMMIT, it forced every changed data
-- page to disk. That was slow enough that many people ran it with -F, a flag
-- that turned the disk flushes off: fast, but a crash could corrupt the
-- database. 7.1 added the WAL, so a COMMIT only has to flush one log file,
-- and the release notes told those users they could probably stop using -F.
--
-- "docker kill" sends SIGKILL: no clean shutdown, and everything in RAM is
-- lost. Every psql terminal disconnects. Reconnect with workshop/trip/psql.sh.
--
-- Shortcuts for this exercise. Paste them into A first:
\set dirty 'SELECT relblocknumber AS page, isdirty FROM pg_buffercache WHERE reldatabase = (SELECT oid FROM pg_database WHERE datname = current_database()) AND relfilenode = pg_relation_filenode(''accounts'') AND relforknumber = 0;'
\set has100 'SELECT position(decode(''1027000000000000'', ''hex'') IN get_raw_page(''accounts'', 0)) > 0 AS in_ram, position(decode(''1027000000000000'', ''hex'') IN pg_read_binary_file(pg_relation_filepath(''accounts''))) > 0 AS in_data_file;'
\set has20 'SELECT position(decode(''d007000000000000'', ''hex'') IN get_raw_page(''accounts'', 0)) > 0 AS in_ram, position(decode(''d007000000000000'', ''hex'') IN pg_read_binary_file(pg_relation_filepath(''accounts''))) > 0 AS in_data_file;'
--
-- What :dirty shows:
-- Postgres doesn't edit the table's data file directly. It loads the table
-- in 8 KB pages into RAM (the "shared buffers") and changes rows there. A
-- page that has been changed in RAM but not yet written back to disk is
-- DIRTY. Later, a checkpoint or the background writer writes it to disk.
--
-- pg_buffercache lists every page currently in RAM. :dirty narrows that down
-- to the accounts table and prints one row:
--
--    page | isdirty
--   ------+---------
--       0 | f
--
--   page     which 8 KB page of the table. accounts is tiny: only page 0.
--   isdirty  f = RAM and the data file on disk match.
--            t = RAM has changes the data file doesn't have yet.
--
-- What :has100 and :has20 show:
-- :dirty only says RAM and disk differ. These two look for an actual balance
-- in both places:
--   in_ram        is it in the page in RAM? get_raw_page reads the page
--                 through Postgres's RAM.
--   in_data_file  is it in the table's data file? pg_read_binary_file reads
--                 the file through the operating system, skipping Postgres's
--                 RAM. pg_relation_filepath('accounts') is the file's path,
--                 something like base/16384/16390. That file IS the table.
-- A balance is a bigint: 8 bytes, stored lowest byte first. So they search
-- for these bytes:
--   :has100   10000 cents = 0x2710  →  10 27 00 00 00 00 00 00
--   :has20     2000 cents = 0x07D0  →  d0 07 00 00 00 00 00 00


-- Part 1 · Where does a committed withdrawal go? -----------------------------

-- [A] Reset the bank
\i workshop/trip/reset.sql

-- PREDICT: reset.sql just created the accounts table and inserted your $100.
-- Is your $100 in the table's data file on disk yet?

-- [A] Look
:has100
--  in_ram | in_data_file
--  t      | f              (usually)
:dirty                                                     -- 0 | t
-- Not even the reset has reached the data file. The new rows are in RAM and
-- in the WAL. Nothing has forced them into the table's file yet, so they
-- aren't there.

-- [A] Force a checkpoint, then look again
CHECKPOINT;
:has100                                                    -- t | t
:dirty                                                     -- 0 | f
-- Now the data file has your $100, and RAM and disk match.
--
-- A CHECKPOINT writes every changed page from RAM into the data files, then
-- puts a marker in the WAL: "everything up to here is in the data files."
-- That marker solves two problems:
--   * Recovery starts at the last checkpoint, not at the beginning of time.
--     Everything before it is already safe in the data files.
--   * WAL from before the checkpoint isn't needed anymore, so Postgres can
--     recycle it instead of keeping it forever.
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

-- PREDICT: COMMIT has returned. Is the $20 in the table's data file on disk?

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
--                Changing a balance never touches an indexed column (only id
--                is indexed), so here it's always HOT_UPDATE.
--
-- Remember this pair. In Part 3, one of them will be missing.

-- [A] Is the $20 in the table's data file?
:has20
--  in_ram | in_data_file
--  t      | f              (usually)
:dirty                                                     -- 0 | t
-- No. The $20 is in RAM and in the WAL. The data file still says $100.
-- COMMIT didn't wait for the data file. It only waited for the WAL.
--
-- This is the speed reason from the top of the file, happening for real:
-- the fast append to the WAL before COMMIT returns, the slow page write
-- later. (Sometimes the background writer writes the page early, and you'll
-- see in_data_file = t and isdirty = f. Part 2 still works.)


-- Part 2 · Crash right after COMMIT -------------------------------------------

-- PREDICT: we pull the plug now. The data file says $100, the WAL says $20.
-- After the restart, which one wins?

-- [Shell] Crash, restart, and read the log (wait a few seconds after start)
--   $ docker kill atm
--   $ docker start atm
--   $ docker logs --tail 10 atm 2>&1
-- database system was not properly shut down; automatic recovery in progress
-- redo starts at 0/…
-- invalid record length at 0/…: expected at least 24, got 0
-- redo done at 0/…
-- checkpoint starting: end-of-recovery immediate wait
-- checkpoint complete: wrote 42 buffers (0.3%); … lsn=0/…, redo lsn=0/…
-- database system is ready to accept connections
--
-- Line by line:
--
-- redo starts at 0/…
--   Recovery begins replaying the WAL at this LSN: the last checkpoint.
--
-- invalid record length at 0/…: expected at least 24, got 0
--   Looks like an error. It isn't: it's how recovery finds the END of the
--   WAL. Nothing marks where the WAL ends. WAL files are created full-size
--   and filled with zeros, so recovery reads record after record until it
--   hits one that can't be real. Every record starts with its length, and
--   the smallest possible record is 24 bytes. Past the last real record it
--   reads zeros: length 0. Impossible, so that's the end.
--   (You might instead see "incorrect resource manager data checksum" or
--   "record with incorrect prev-link". Same meaning: WAL files get reused,
--   so the space after the last record can hold leftovers from an old file.
--   Every record carries a checksum, and leftovers fail it. This is also
--   why a record half-written at the moment of the crash is never replayed:
--   its checksum doesn't match, so the WAL "ends" just before it.)
--
-- redo done at 0/…
--   The last complete record. Everything in between has been replayed into
--   pages in RAM.
--
-- checkpoint starting: end-of-recovery immediate wait
--   Before letting anyone in, write all those replayed pages to the data
--   files, so a second crash wouldn't have to replay the same WAL again.
--   immediate: as fast as possible (normal checkpoints spread their writes
--   over minutes). wait: don't accept connections until it's done.
--
-- checkpoint complete: wrote 42 buffers (0.3%); … redo lsn=0/…
--   42 dirty pages (8 KB each) went to the data files, your $20 page among
--   them. redo lsn is where the NEXT recovery would start: everything
--   before it is now safely in the data files.

-- [A] Reconnect (workshop/trip/psql.sh A) and look
SELECT owner, balance_cents FROM accounts ORDER BY id;     -- You 2000, Jenny 5000
-- The WAL wins. "redo starts at" is the CHECKPOINT from Part 1: that's the
-- marker it left in the WAL. Everything before it was already in the data
-- files, so recovery only had to replay from there. It found your UPDATE and
-- its COMMIT record, and applied the UPDATE to the old page. The data file
-- was behind, and the WAL brought it up to date.

-- [A] And the data file, now? The shortcuts died with the server, so this
-- is :has20's data-file check, typed out.
SELECT position(decode('d007000000000000', 'hex')
                IN pg_read_binary_file(pg_relation_filepath('accounts'))) > 0
         AS in_data_file;                                  -- t
-- Before the crash: f. Now: t. Recovery replayed the WAL onto the page, then
-- ran a checkpoint ("checkpoint starting: end-of-recovery" in the logs) that
-- wrote the page to the data file. The data file has caught up with the WAL.
--
-- That's what COMMIT promises: once it returns, your change survives a crash.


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

-- PREDICT: we pull the plug. A's change is in the WAL. Does it count?
-- What are the two balances after the restart?

-- [Shell] Crash and restart
--   $ docker kill atm
--   $ docker start atm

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
-- is treated exactly like a ROLLBACK: the $20 version of the row exists, but
-- nobody can see it, and VACUUM will clean it up later.


-- What to take away ------------------------------------------------------------
--
--   * The WAL is the truth. The data files catch up later.
--   * COMMIT = "your COMMIT record is on disk in the WAL." Nothing less.
--   * After a crash: COMMIT record in the WAL → the change counts.
--                    No COMMIT record        → it never happened.
--
-- This is how the all-or-nothing from exercise 1 survives the database itself
-- dying halfway, not just your code.
--
-- For a deeper look, explore pg_walinspect and synchronous_commit.