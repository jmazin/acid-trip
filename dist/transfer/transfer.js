// Send Jenny $80, inside the database: row versions, the WAL, RAM vs disk, crash recovery.
// A teaching simulation: LSNs, transaction IDs and the single shared table page are illustrative.
const el = id => document.getElementById(id);
const XID = '701';
const OLD = '500'; // the transaction that created the starting balances, long committed
const names = { you: 'You', jenny: 'Jenny' };
const lsn = n => '0/' + n.toString(16).toUpperCase();
const money = n => '$' + n;
const clone = x => structuredClone(x);

let state;
let history = [];

function freshPage() {
  return { you: [{ val: 200, xmin: OLD, xmax: null }], jenny: [{ val: 50, xmin: OLD, xmax: null }] };
}

function reset() {
  history = [];
  state = {
    phase: 'ready',
    rid: '',
    committed: [OLD],     // transactions with a COMMIT record on disk
    aborted: [],          // marked by recovery: no COMMIT found
    ram: { page: freshPage(), pageLsn: 0x1600000, alive: true },
    disk: { page: freshPage(), pageLsn: 0x1600000 },
    wal: [],              // {lsn, xid, type, desc, flushed, op}
    nextLsn: 0x1600040,
    offline: false,
    rec: 0,               // recovery step 1..3
    replayed: [],
    before: null,
    client: ['Ready', 'idle'],
    wireYou: {},
    wireDb: {},
    app: 'Idle.',
  };
  draw();
}

const isCommitted = x => state.committed.includes(x);
const isAborted = x => state.aborted.includes(x);
const active = () => state.wal.some(r => r.xid === XID) && !isCommitted(XID) && !isAborted(XID) && !state.offline;

// An UPDATE: the newest version gets xmax = this transaction, and a new version is added.
function applyOp(page, rec) {
  const versions = page[rec.op.acct];
  versions[versions.length - 1].xmax = rec.xid;
  versions.push({ val: rec.op.val, xmin: rec.xid, xmax: null });
}

function append(type, desc, op) {
  const rec = { lsn: state.nextLsn, xid: XID, type, desc, flushed: false, op };
  state.nextLsn += 0x40;
  state.wal.push(rec);
  if (op) {
    applyOp(state.ram.page, rec);
    state.ram.pageLsn = rec.lsn;
  }
}

function flushWal() {
  for (const r of state.wal) r.flushed = true;
  if (state.wal.some(r => r.type === 'Transaction / COMMIT') && !isCommitted(XID)) state.committed.push(XID);
}

// The balance a new query sees: the newest version whose creator committed and whose deleter didn't.
function visible(page, acct) {
  for (const v of [...page[acct]].reverse()) {
    if (isCommitted(v.xmin) && !(v.xmax && isCommitted(v.xmax))) return v.val;
  }
  return null;
}
const latest = (page, acct) => page[acct][page[acct].length - 1].val;

const steps = {
  ready() {
    state.rid = 'TR-' + Math.random().toString(16).slice(2, 6);
    append('Heap / UPDATE', 'You −$80', { acct: 'you', val: 120 });
    state.client = ['Sending…', 'busy'];
    state.wireYou = { req: 'send $80 to Jenny · ' + state.rid };
    state.wireDb = { req: 'BEGIN · check ' + state.rid + ' · UPDATE you', reply: 'UPDATE 1' };
    state.app = 'No transfer ' + state.rid + ' yet, so it debited you. Next: credit Jenny.';
    state.phase = 'debited';
  },
  debited() {
    append('Heap / UPDATE', 'Jenny +$80', { acct: 'jenny', val: latest(state.ram.page, 'jenny') + 80 });
    append('Heap / INSERT', 'transfer ' + state.rid);
    state.wireDb = { req: 'UPDATE Jenny · INSERT transfer', reply: 'UPDATE 1 · INSERT 1' };
    state.app = 'Both accounts changed inside the transaction. Next: COMMIT.';
    state.phase = 'credited';
  },
  credited() {
    append('Transaction / COMMIT', '');
    state.wireDb = { req: 'COMMIT' };
    state.app = 'Sent COMMIT. Waiting for the database to confirm.';
    state.phase = 'commit-ram';
  },
  'commit-ram'() { finishCommit(false); },
  unknown() {
    state.client = ['Sent ✓ (only once)', 'ok'];
    state.wireYou = { req: 'send again · same ' + state.rid, reply: 'already sent ✓' };
    state.wireDb = { req: 'BEGIN · SELECT transfer ' + state.rid, reply: 'found → ROLLBACK' };
    state.app = 'Found transfer ' + state.rid + ' already committed. Replied “already sent”: no second debit.';
    state.phase = 'retried';
  },
  done() { checkpoint(); },
  retried() { checkpoint(); },
  restart1() {
    state.ram = { page: clone(state.disk.page), pageLsn: state.disk.pageLsn, alive: true };
    state.rec = 2;
    state.phase = 'restart2';
  },
  restart2() {
    state.replayed = [];
    for (const r of state.wal) {
      if (r.op && r.lsn > state.ram.pageLsn) {
        applyOp(state.ram.page, r);
        state.ram.pageLsn = r.lsn;
        state.replayed.push(r);
      }
    }
    state.rec = 3;
    state.phase = 'restart3';
  },
  restart3() {
    const seen = new Set([...state.wal.map(r => r.xid), ...Object.values(state.ram.page).flat().map(v => v.xmin)]);
    for (const x of seen) {
      if (state.wal.some(r => r.xid === x && r.type === 'Transaction / COMMIT')) {
        if (!isCommitted(x)) state.committed.push(x);
      } else if (!isCommitted(x)) state.aborted.push(x);
    }
    state.rec = 0;
    state.offline = false;
    state.wireDb = { reply: 'recovered' };
    if (!isCommitted(XID) && state.before.walCount > 0) {
      state.client = ['Please try again', 'idle'];
      state.app = 'The database restarted. Nothing was transferred.';
      state.wireYou = {};
    }
    state.phase = 'recovered';
  },
};

function finishCommit(loseReply) {
  flushWal();
  state.wireDb = { req: 'COMMIT', reply: 'COMMIT ok' };
  if (loseReply) {
    state.client = ['Something went wrong. Did it go through?', 'bad'];
    state.wireYou = { req: 'send $80 to Jenny · ' + state.rid, reply: 'sent ✓', lost: true };
    state.app = 'COMMIT ok, so it replied “sent”. It can’t tell that the reply was lost.';
    state.phase = 'unknown';
  } else {
    state.client = ['Sent $80 to Jenny ✓', 'ok'];
    state.wireYou = { req: 'send $80 to Jenny · ' + state.rid, reply: 'sent ✓' };
    state.app = 'COMMIT ok, so it replied “sent”.';
    state.phase = 'done';
  }
}

function checkpoint() {
  writePage();
  state.phase = 'checkpointed';
}

function writePage() {
  state.disk = { page: clone(state.ram.page), pageLsn: state.ram.pageLsn };
}

function power() {
  history = [];
  if (!state.offline) {
    state.before = { phase: state.phase, walCount: state.wal.length, diskHadUncommitted: false };
    state.offline = true;
    state.ram = { page: null, pageLsn: null, alive: false };
    state.wal = state.wal.filter(r => r.flushed);
    if (['debited', 'credited', 'commit-ram'].includes(state.phase)) {
      state.client = ['Service unavailable', 'bad'];
      state.app = 'Lost the database connection mid-transaction.';
      state.wireYou = { req: state.wireYou.req, reply: 'no answer', lost: true };
    }
    state.wireDb = { req: 'can’t connect', reply: 'no connection', lost: true, both: true };
    state.phase = 'offline';
  } else {
    state.before.diskHadUncommitted = Object.values(state.disk.page).flat().some(v => v.xmin === XID) && !isCommitted(XID);
    state.rec = 1;
    state.phase = 'restart1';
  }
  draw();
}

function view() {
  const p = state.phase;
  const flushedSome = state.wal.some(r => r.flushed);
  const diskHasHalf = Object.values(state.disk.page).flat().some(v => v.xmin === XID) && !isCommitted(XID);
  const texts = {
    ready: ['Send $80 to Jenny', 'Two accounts, one table page.', 'You have $200 and Jenny has $50: two rows in the accounts table, stored on the same table page. A copy of that page sits in RAM, and the table file on disk has its own copy. Press Send to move $80.'],
    debited: ['Credit Jenny', diskHasHalf ? 'Half a transfer is now on disk.' : flushedSome ? 'The debit’s WAL record is on disk.' : 'Your $80 is taken, in RAM only.',
      'The UPDATE wrote a WAL record into the WAL buffer and a new $120 version of your row into the page in RAM. The old $200 version stays, so everyone else still reads $200 (MVCC).' +
      (diskHasHalf ? ' The table file on disk now holds half a transfer: you at $120, Jenny at $50. Try crashing now.' : flushedSome ? ' The WAL record is on disk now, but there’s no COMMIT.' : ' Nothing is on disk yet.')],
    credited: ['COMMIT', 'Jenny’s $80 is added. Still uncommitted.',
      'Both UPDATEs and the transfer INSERT are in the WAL. A new query still sees $200 and $50.' +
      (diskHasHalf ? ' The table file on disk holds uncommitted versions. They won’t count without a COMMIT.' : '')],
    'commit-ram': ['Flush COMMIT to disk', 'COMMIT is in RAM.', 'The COMMIT record is in the WAL buffer, but PostgreSQL won’t answer “sent” until it’s on disk. Crash now and the transfer never happened, and your browser never heard “sent”, so no promise was broken.'],
    done: ['Write table page (checkpoint)', 'COMMIT reached disk. Sent!', 'The flush wrote the WAL buffer, COMMIT included, to disk. Only then did the app reply “sent”. The table file on disk may still show the old balances. That’s fine: the WAL on disk has everything needed to redo the transfer.'],
    unknown: ['Press Send again', 'COMMIT reached disk. Then the reply was lost.', 'The transfer is durable, but your browser never heard back. The form kept its request ID ' + state.rid + ', so pressing Send again is safe.'],
    retried: ['Write table page (checkpoint)', 'Same request ID, original answer.', 'The retry only ran SELECT … FROM transfers. Reads write nothing to the WAL, so there’s no second debit.'],
    checkpointed: ['Finished', 'Table page written.', 'A checkpoint (or the background writer) copied the page to the table file. Its page LSN now matches the last WAL record that changed it, so recovery would have nothing to redo.'],
    offline: ['Paused', 'Power lost.', 'RAM is wiped: the page in memory and the WAL buffer are gone. Only the disk is left: the table file and the WAL file.'],
    restart1: ['Read the table page', 'Restarting: crash recovery.', 'Recovery starts from what survived on disk.'],
    restart2: ['Replay WAL', 'Step 1: the table page from disk.', 'The page in RAM is now the copy from the table file, page LSN ' + lsn(state.ram.pageLsn || 0) + '. Any WAL record newer than that still has to be redone.'],
    restart3: ['Check for COMMIT', 'Step 2: replay the WAL.', state.replayed.length ? 'Redid ' + state.replayed.map(r => r.desc).join(' and ') + ' from the WAL file. The page is back to how it was before the crash. Now: which transactions actually committed?' : 'Nothing to redo: the table file was already up to date with the WAL on disk. Now: which transactions actually committed?'],
    recovered: ['Finished', isCommitted(XID) ? 'Recovered: the whole transfer survived.' : 'Recovered: no transfer.',
      isCommitted(XID)
        ? 'Transaction 701 has a COMMIT record on disk, so both halves count: you $120, Jenny $130.'
        : (state.before?.diskHadUncommitted
            ? 'The table file held transaction 701’s versions, written before the crash, but 701 has no COMMIT record. So recovery treats 701 as aborted and those versions are ignored. Half a transfer was on disk, and no one will ever see it: you $200, Jenny $50.'
            : 'Transaction 701 has no COMMIT on disk, so it counts as aborted. Neither half happened: you $200, Jenny $50.')],
  };
  return texts[p];
}

function walNote() {
  if (state.offline && !state.rec) return state.wal.length ? 'Power is off. Only the records marked Disk survived.' : 'Power is off. No record of this transfer reached the disk.';
  if (state.rec) return 'Recovery works only from the records on disk.';
  if (!state.wal.length) return 'Empty so far. Before PostgreSQL changes a page, it appends a record describing the change to the write-ahead log.';
  const ram = state.wal.filter(r => !r.flushed).length;
  let note = ram ? ram + ' record' + (ram > 1 ? 's are' : ' is') + ' only in the WAL buffer (RAM). ' : 'Every record is on disk. ';
  if (state.phase === 'commit-ram') note += 'COMMIT returns only after the WAL through the COMMIT record is flushed. ';
  if (isCommitted(XID)) note += 'The COMMIT for 701 is on disk, so both UPDATEs and the transfer record are durable together. ';
  if (isAborted(XID)) note += '701 never got a COMMIT, so its records, including any on disk, never count. ';
  if (state.phase === 'retried') note += 'The retry was a read, so it added nothing here. ';
  return note.trim();
}

function versionsHtml(page) {
  if (!page) return '';
  return ['you', 'jenny'].map(acct => page[acct].map(v => {
    const cls = isCommitted(v.xmin) ? 'ok' : isAborted(v.xmin) ? 'abt' : 'unc';
    const dead = v.xmax && isCommitted(v.xmax);
    const who = v.xmin === OLD ? 'old committed' : 'xmin ' + v.xmin + (cls === 'unc' ? ' · uncommitted' : cls === 'abt' ? ' · no COMMIT: ignored' : ' · committed');
    const tail = v.xmax && !dead ? ' · xmax ' + v.xmax + (isAborted(v.xmax) ? ' (aborted)' : '') : dead ? ' · replaced' : '';
    return '<li class="' + cls + (dead ? ' dead' : '') + '"><b>' + names[acct] + ' ' + money(v.val) + '</b><span>' + who + tail + '</span></li>';
  }).join('')).join('');
}

function draw() {
  const [label, title, note] = view();
  el('title').textContent = title;
  el('note').textContent = note;
  el('next').textContent = label;
  el('next').disabled = state.phase === 'offline' || ['checkpointed', 'recovered'].includes(state.phase);
  el('back').disabled = !history.length || state.offline;

  el('msg').textContent = state.client[0];
  el('msg').dataset.tone = state.client[1];
  el('rid').textContent = state.rid ? 'Request ID ' + state.rid : '';
  // What the web app shows: the committed balance, as a fresh page load would read it.
  el('bal').textContent = state.offline || !state.ram.page ? '—' : money(visible(state.ram.page, 'you'));
  el('appLabel').textContent = 'Your transfer' + (state.rid ? ' · ' + state.rid + ' · txn 701' : '');
  el('app').textContent = state.app;
  setWire('wireYou', state.wireYou);
  setWire('wireDb', state.wireDb);

  const down = state.offline;
  el('db').classList.toggle('down', down);
  el('dbState').textContent = down ? (state.rec ? 'recovering' : 'offline') : 'online';

  // Tables: what a new query sees, plus 701's own pending view while it's open.
  const page = state.ram.page;
  el('tblAccounts').innerHTML = down || !page
    ? '<tr><td colspan="3">Offline. No query can run until recovery finishes.</td></tr>'
    : ['you', 'jenny'].map((acct, i) => {
        const seen = visible(page, acct);
        const mine = latest(page, acct);
        const pend = active() && mine !== seen ? '<tr class="pend"><td>' + (i + 1) + '</td><td>' + names[acct] + '</td><td class="amt">' + money(mine) + '<small>uncommitted · only txn 701 sees it</small></td></tr>' : '';
        return '<tr><td>' + (i + 1) + '</td><td>' + names[acct] + '</td><td class="amt">' + money(seen) + '</td></tr>' + pend;
      }).join('');
  el('total').textContent = down || !page ? '—' : money(visible(page, 'you') + visible(page, 'jenny')) + ' ✓';
  const ins = state.wal.find(r => r.type === 'Heap / INSERT');
  el('tblTransfers').innerHTML = down
    ? '<tr><td colspan="3">Offline</td></tr>'
    : ins && isCommitted(XID)
      ? '<tr><td>' + state.rid + '</td><td>You → Jenny</td><td>$80</td></tr>'
      : ins && active()
        ? '<tr class="pend"><td>' + state.rid + '<small>uncommitted</small></td><td>You → Jenny</td><td>$80</td></tr>'
        : '<tr><td colspan="3">No rows yet.</td></tr>';
  el('locks').innerHTML = active() ? 'Row locks: <b>' + ['you', 'jenny'].filter(a => page[a].some(v => v.xmin === XID)).map(a => names[a]).join(' and ') + '</b> held by txn 701 until COMMIT or ROLLBACK.' : '';

  el('ram').classList.toggle('wiped', !state.ram.alive);
  el('ramRows').innerHTML = versionsHtml(state.ram.page);
  el('diskRows').innerHTML = versionsHtml(state.disk.page);
  el('pageLsn').textContent = lsn(state.disk.pageLsn);
  const chip = r => '<span>' + r.type.split(' / ')[1] + ' · ' + r.xid + '</span>';
  el('ramWal').innerHTML = state.wal.filter(r => !r.flushed).map(chip).join('') || '<em>Empty</em>';
  el('diskWal').innerHTML = state.wal.filter(r => r.flushed).map(chip).join('') || '<em>Empty</em>';
  el('walRows').innerHTML = state.wal.length
    ? state.wal.map(r => '<tr><td>' + lsn(r.lsn) + '</td><td>' + r.xid + '</td><td>' + r.type + (r.desc ? ' · ' + r.desc : '') + '</td><td>' +
        (r.flushed ? '<span class="badge d">Disk</span>' : '<span class="badge r">RAM</span>') + '</td></tr>').join('')
    : '<tr><td colspan="4">No records yet.</td></tr>';
  el('walNote').textContent = walNote();

  // Side actions while the transaction is open: flush the WAL, then (write-ahead rule) the page.
  const open = ['debited', 'credited'].includes(state.phase) && !down;
  const unflushed = state.wal.some(r => !r.flushed);
  el('flush').hidden = !open || !unflushed;
  el('writePage').hidden = !open || unflushed || state.disk.pageLsn === state.ram.pageLsn;
  el('loseReply').hidden = state.phase !== 'commit-ram';

  el('recovery').hidden = !state.rec;
  el('recovery').querySelectorAll('li').forEach((li, i) => {
    li.className = i + 1 < state.rec ? 'done' : i + 1 === state.rec ? 'now' : '';
  });
  el('power').textContent = down ? 'Restart database' : 'Crash database';
  el('power').classList.toggle('restore', down);
  el('power').disabled = state.phase === 'ready' || !!state.rec;

  highlightChanges('#bal, #msg, #app, #tblAccounts tr, #tblTransfers tr, #total, #ramRows li, #diskRows li, #ramWal span, #diskWal span, #walRows tr, #pageLsn, #locks');
}

function setWire(id, wire) {
  const node = el(id);
  for (const [part, text] of [['down', wire.req], ['up', wire.reply]]) {
    const span = node.querySelector('.' + part);
    span.textContent = text || '';
    span.className = part + (text ? (wire.lost && (part === 'up' || wire.both) ? ' lost' : ' live') : '');
  }
}

function act(fn) {
  history.push(clone(state));
  fn();
  draw();
}

el('next').onclick = () => {
  if (steps[state.phase]) act(steps[state.phase]);
};
el('back').onclick = () => { if (history.length) { state = history.pop(); draw(); } };
el('flush').onclick = () => act(flushWal);
el('writePage').onclick = () => act(writePage);
el('loseReply').onclick = () => act(() => finishCommit(true));
el('power').onclick = power;
el('reset').onclick = reset;
document.addEventListener('keydown', e => {
  if (e.key === 'ArrowRight' && !e.metaKey && !e.ctrlKey && !el('next').disabled) el('next').click();
});
reset();
