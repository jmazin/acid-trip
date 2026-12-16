#!/usr/bin/env python3
"""Generate grouped lesson pages from the SQL files; run from any directory."""
import html
import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parents[3]
TRIP = ROOT / "workshop" / "trip"
OUT = ROOT / "dist"
LESSONS = sorted((TRIP / "exercises").glob("[0-9][0-9]_*.sql"))

# Keep the original entry URLs while splitting exercises into
# shorter, independently navigable lessons. Each tuple is (URL, title, parts).
COURSE = [
    ("All or nothing", "01", [
        ("/lessons/one-statement-two-rows/", "One statement, two rows", (1,)),
        ("/lessons/wrap-it-up/", "Wrap it up", (2, 3)),
        ("/lessons/that-was-a-mistake/", "That was a mistake", (4,)),
        ("/lessons/make-sure-it-counts/", "Make sure it counts", (5,)),
    ]),
    ("Isolation and concurrency", "02", [
        ("/lessons/whos-watching/", "Who's watching?", (1,)),
        ("/lessons/double-dipping/", "Double dipping", (2, 3)),
        ("/lessons/playing-with-limits/", "Playing with limits", (4,)),
        ("/lessons/a-repeat-performance/", "A repeat performance", (5,)),
    ]),
    ("Recovery", "03", [
        ("/lessons/commit-and-crash/", "Commit and crash", (1, 2)),
        ("/lessons/commitment-issues/", "Commitment issues", (3,)),
    ]),
    ("Row versions", "04", [("/lessons/seeing-double/", "Seeing double", None)]),
]

# Redirect older published lesson URLs to their current names.
LEGACY_URLS = {
    '/01-all-or-nothing/': '/lessons/one-statement-two-rows/',
    '/01-all-or-nothing/transfers/': '/lessons/wrap-it-up/',
    '/01-all-or-nothing/errors/': '/lessons/that-was-a-mistake/',
    '/lessons/know-when-to-pull-out/': '/lessons/that-was-a-mistake/',
    '/lessons/when-to-pull-out/': '/lessons/that-was-a-mistake/',
    '/lessons/mistakes-happen/': '/lessons/that-was-a-mistake/',
    '/01-all-or-nothing/you-are-the-app/': '/lessons/make-sure-it-counts/',
    '/02-lost-updates/': '/lessons/whos-watching/',
    '/02-lost-updates/lost-updates/': '/lessons/double-dipping/',
    '/02-lost-updates/daily-limit/': '/lessons/playing-with-limits/',
    '/02-lost-updates/repeatable-read/': '/lessons/a-repeat-performance/',
    '/03-wal/': '/lessons/commit-and-crash/',
    '/03-wal/before-commit/': '/lessons/commitment-issues/',
    '/04-mvcc/': '/lessons/seeing-double/',
}

# Split exercise files produce several lessons, each with its own recap.
TAKEAWAYS = {
    "/lessons/one-statement-two-rows/": [
        "By default, a single statement runs as its own **atomic transaction**: all its changes happen together or none do.",
    ],
    "/lessons/wrap-it-up/": [
        "By default, each statement runs in its own transaction.",
        "`BEGIN` and `COMMIT` group the transfer's statements into one transaction.",
    ],
    "/lessons/that-was-a-mistake/": [
        "An error aborts the transaction. If you try to `COMMIT` it, PostgreSQL reports `ROLLBACK` and discards its changes. Applications normally issue `ROLLBACK` after an error.",
    ],
    "/lessons/make-sure-it-counts/": [
        "`UPDATE 0` isn't an error, so the application must check the result and decide whether to roll back.",
    ],
    "/lessons/whos-watching/": [
        "Under Read Committed, a later `SELECT` can see changes committed after an earlier read, even in the same transaction.",
    ],
    "/lessons/double-dipping/": [
        "A saved calculation can become stale and overwrite another transaction's update.",
        "Calculating from the current balance inside the `UPDATE` avoids that lost update here.",
    ],
    "/lessons/playing-with-limits/": [
        "Concurrent checks can both approve withdrawals that together exceed the daily limit.",
        "Locking the same account row before each check makes the withdrawals take turns.",
    ],
    "/lessons/a-repeat-performance/": [
        "Repeatable Read gives queries in a transaction a consistent snapshot while other transactions can commit changes.",
        "A conflicting update may be rejected; the application must roll back and retry the transaction.",
    ],
    "/lessons/commit-and-crash/": [
        "With the default durability settings, `COMMIT` waits for its WAL record to be flushed; the table page can be written later.",
        "After a crash, PostgreSQL replays WAL as needed. A committed withdrawal survives recovery.",
    ],
    "/lessons/commitment-issues/": [
        "A change can reach the WAL before it commits, but it isn't visible after recovery without a `COMMIT` record.",
    ],
}

def link_target(href):
    if href.startswith(("http://", "https://", "#")) or (href.startswith("/") and not href.startswith("//")):
        return href
    return None

def inline(text):
    out, pos = [], 0
    for m in re.finditer(r"`([^`]+)`", text):
        out.append(("t", text[pos:m.start()]))
        out.append(("c", m.group(1)))
        pos = m.end()
    out.append(("t", text[pos:]))
    res = []
    for kind, chunk in out:
        if kind == "c":
            res.append("<code>{}</code>".format(html.escape(chunk)))
            continue
        chunk = html.escape(chunk, quote=False)
        chunk = chunk.replace("\\*", "&#42;")

        def lnk(m):
            target = link_target(html.unescape(m.group(2)))
            label = m.group(1)
            if target is None:
                return label
            ext = ' target="_blank" rel="noopener"' if target.startswith("http") else ""
            return '<a href="{}"{}>{}</a>'.format(html.escape(target), ext, label)

        chunk = re.sub(r"\[([^\]]+)\]\(([^)]+)\)", lnk, chunk)
        chunk = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", chunk)
        chunk = re.sub(r"(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?![\w*])", r"<em>\1</em>", chunk)
        res.append(chunk)
    # links whose label contained code: the code split them; join and retry
    joined = "".join(res)
    joined = re.sub(r"\*\*(<code>.*?</code>)\*\*", r"<strong>\1</strong>", joined)
    joined = re.sub(r"\[(<code>[^<]*</code>)\]\(([^)]+)\)",
                    lambda m: ('<a href="{}">{}</a>'.format(link_target(m.group(2)), m.group(1))
                               if link_target(m.group(2)) else m.group(1)), joined)
    return joined


KEYWORDS = set("""SELECT FROM WHERE AND OR NOT UPDATE SET INSERT INTO VALUES DELETE BEGIN COMMIT
ROLLBACK RETURNING FOR SHARE KEY NOWAIT ISOLATION LEVEL READ COMMITTED UNCOMMITTED REPEATABLE
SERIALIZABLE SHOW ORDER BY GROUP AS ON CONFLICT DO NOTHING ALTER TABLE ADD COLUMN DROP CREATE
SCHEMA IF EXISTS CASCADE PRIMARY REFERENCES NULL DEFAULT CHECK VACUUM VERBOSE ANALYZE CHECKPOINT
LOCAL RESET SYSTEM DECLARE CONSTANT LOOP WHILE END CASE WHEN THEN ELSE IS IN WITH LIMIT""".split())


def highlight_line(line):
    if line.lstrip().startswith("\\") or re.match(r"^\s*:\w+\s*$", line):
        cm = line.find("--")
        code, comment = (line, "") if cm < 0 else (line[:cm], line[cm:])
        res = '<span class="m">{}</span>'.format(html.escape(code))
        return res + ('<span class="x">{}</span>'.format(html.escape(comment)) if comment else "")
    out, i, n = [], 0, len(line)
    while i < n:
        ch = line[i]
        if line.startswith("--", i):
            out.append('<span class="x">{}</span>'.format(html.escape(line[i:])))
            break
        if ch == "'":
            j = line.find("'", i + 1)
            j = n if j < 0 else j + 1
            out.append('<span class="s">{}</span>'.format(html.escape(line[i:j])))
            i = j
            continue
        if line.startswith("$$", i):
            out.append('<span class="s">$$</span>')
            i += 2
            continue
        m = re.match(r"[A-Za-z_]+", line[i:])
        if m:
            word = m.group(0)
            if word in KEYWORDS:
                out.append('<span class="k">{}</span>'.format(word))
            else:
                out.append(html.escape(word))
            i += len(word)
            continue
        m = re.match(r":'?\w+'?", line[i:])
        if m and (i == 0 or not line[i - 1].isalnum()) and not line.startswith("::", i) and (i == 0 or line[i - 1] != ":"):
            out.append('<span class="m">{}</span>'.format(html.escape(m.group(0))))
            i += len(m.group(0))
            continue
        out.append(html.escape(ch))
        i += 1
    return "".join(out)


def highlight(code):
    return "\n".join(highlight_line(l) for l in code.split("\n"))


HEADER = re.compile(r"^-- \[(A|B|Observer|Shell|SQL|psql)\](.*)$")
PART = re.compile(r"^-- (Part .*?|What to take away)\s*-*$")
SUBSECTION = re.compile(r"^-- Section · (.*?)\s*-*$")
OUTPUT_HINT = re.compile(r"^(ERROR|DETAIL|HINT|INFO|B:|A:|→|e\.g\.|\(0,|lp |tuples:|waits |database |redo |invalid |checkpoint |status |Heap |Time:|[A-Z][a-z]+ *\| )")


def comment_text(line):
    return re.sub(r"^--( |$)", "", line)


def render_comments(group):
    texts = [comment_text(l) for l in group]
    if texts and texts[0].startswith("PREDICT:"):
        body = " ".join(t.strip() for t in texts)[len("PREDICT:"):].strip()
        body = body[:1].upper() + body[1:]
        return '<div class="predict"><b>Predict</b><p>{}</p></div>'.format(inline(body))
    if texts and texts[0].startswith("* "):
        items = []
        for text in texts:
            if text.startswith("* "):
                items.append(text[2:])
            elif items:
                items[-1] += " " + text.strip()
        return '<ul class="takeaways">{}</ul>'.format(''.join('<li>{}</li>'.format(inline(item)) for item in items))
    if (any(OUTPUT_HINT.match(t.strip()) for t in texts)
            or any(t.startswith("  ") for t in texts)
            or any(re.match(r'^-+\+-+', t.strip()) for t in texts)):
        return '<pre class="out">{}</pre>'.format(html.escape("\n".join(texts)))
    return '<p class="note">{}</p>'.format(inline(" ".join(t.strip() for t in texts)))


def platform_group(content):
    return ('<div class="platform-group"><div class="platform-switch" role="group" '
            'aria-label="Choose your operating system" hidden>'
            '<span>Operating system</span><button type="button" data-select-platform="macos" '
            'aria-pressed="false">macOS</button><button type="button" '
            'data-select-platform="windows" aria-pressed="false">Windows</button></div>'
            + content + '</div>')


def render_step(who, title, lines):
    while lines and not lines[-1].strip():
        lines.pop()
    blocks, code, comments = [], [], []

    def flush_code():
        if code:
            raw = "\n".join(code).strip("\n")
            shown = html.escape(raw) if who == "Shell" else highlight(raw)
            blocks.append('<div class="sql"><button class="copy" type="button">Copy</button>'
                          '<pre class="code">{}</pre><textarea hidden>{}</textarea></div>'
                          .format(shown, html.escape(raw)))
            code.clear()

    def flush_comments():
        if comments:
            # split a run of comments at PREDICT so it gets its own box
            run = []
            for l in comments + [None]:
                if l is None or comment_text(l).startswith("PREDICT:"):
                    if run:
                        blocks.append(render_comments(run))
                    run = [] if l is None else [l]
                else:
                    run.append(l)
            comments.clear()

    shell = who == "Shell"
    for line_index, l in enumerate(lines):
        if shell:
            m = re.match(r"^--\s+\$ (.*)$", l)
            if m:
                flush_comments()
                code.append(m.group(1))
                continue
        if l.lstrip().startswith("--"):
            flush_code()
            comments.append(l.strip())
        elif l.strip():
            flush_comments()
            # SQL following a psql meta-command must start on a new line.
            # Keep it in a separate copy block in case a terminal joins pasted
            # lines. Another meta-command, such as \echo, is safe to follow.
            meta = not shell and l.lstrip().startswith("\\")
            previous_is_gset = bool(code and re.search(r"\\gset\s*$", code[-1]))
            previous_is_set = bool(code and re.match(r"^\s*\\set(?:\s|$)", code[-1]))
            current_is_set = bool(re.match(r"^\s*\\set(?:\s|$)", l))
            next_is_echo = (line_index + 1 < len(lines)
                            and bool(re.match(r"^\s*\\echo(?:\s|$)", lines[line_index + 1])))
            next_is_set = (line_index + 1 < len(lines)
                           and bool(re.match(r"^\s*\\set(?:\s|$)", lines[line_index + 1])))
            if meta and not previous_is_gset and not (previous_is_set and current_is_set):
                flush_code()
            code.append(l)
            hold_for_echo = bool(re.search(r"\\gset\s*$", l)) and next_is_echo
            hold_for_set = current_is_set and next_is_set
            if not shell and not hold_for_echo and not hold_for_set and (meta or re.search(r"\\g(?:set)?(?:\s|$)", l)
                                                    or re.match(r"^\s*:\w+(?:\s*--.*)?\s*$", l)):
                flush_code()
        else:
            flush_code()
            flush_comments()
    flush_code()
    flush_comments()
    blocks_html = "\n".join(blocks)
    if shell:
        blocks_html = blocks_html.replace('class="sql"', 'class="sql shell"')
    wait = "⏳" in title
    title = title.replace("⏳", "").strip()
    label = '' if who in ('SQL', 'psql') else '<span class="term">{}</span>'.format(who)
    wait_label = '<span class="wait">⏳ blocks</span>' if wait else ''
    who_html = '<div class="who">{}{}</div>'.format(label, wait_label) if label or wait_label else ''
    platform = None
    if shell and title.startswith("macOS"):
        platform = "macos"
    elif shell and title.startswith("Windows"):
        platform = "windows"
    platform_attr = ' data-platform="{}"'.format(platform) if platform else ''
    title_html = inline(title)
    if platform and ': ' in title:
        prefix, rest = title.split(': ', 1)
        title_html = '<span class="platform-title">{}: </span>{}'.format(inline(prefix), inline(rest[:1].upper() + rest[1:]))
    return ('<section class="step t-{0}"{4}>{1}<h3>{2}</h3>{3}</section>'
            .format(who.lower(), who_html, title_html, blocks_html, platform_attr))


def parse_exercise(path):
    lines = path.read_text(encoding="utf-8").split("\n")
    title = comment_text(lines[1]).strip()
    _, _, name = title.partition(" · ")
    num = path.stem[:2]
    meta = {}
    head = " ".join(comment_text(l).strip() for l in lines[2:7])
    m = re.search(r"Terminals: (.*?)\.\s+Time: (.*?)\.\s+Level: (.*?)\.(?:\s|$)", head)
    if m:
        meta = {"terminals": m.group(1), "time": m.group(2), "level": m.group(3)}
    # intro: comment lines after the meta line, until the first Part/step
    intro, i = [], 4
    while i < len(lines) and not (PART.match(lines[i]) or HEADER.match(lines[i])):
        if lines[i].startswith(("-- Terminals:", "-- Time:", "-- Shape of every step")):
            i += 1
            continue
        intro.append(lines[i])
        i += 1
    if intro and "Time:" in (intro[0] if intro else ""):
        intro = intro[1:]
    body, cur, part_intro = [], None, None
    while i < len(lines):
        l = lines[i]
        pm, sm, hm = PART.match(l), SUBSECTION.match(l), HEADER.match(l)
        if pm or sm:
            if cur:
                body.append(render_step(*cur))
                cur = None
            body.append('<h2 class="{}">{}</h2>'.format(
                'part' if pm else 'part subsection', inline((pm or sm).group(1))))
            part_intro = []
            j = i + 1
            while j < len(lines) and not (HEADER.match(lines[j]) or PART.match(lines[j]) or SUBSECTION.match(lines[j])):
                line = lines[j].strip()
                if not line or line == '--':
                    if part_intro:
                        body.append(render_comments(part_intro))
                        part_intro = []
                else:
                    part_intro.append(line)
                j += 1
            if part_intro:
                body.append(render_comments(part_intro))
            i = j
            continue
        if hm:
            if cur:
                body.append(render_step(*cur))
            cur = (hm.group(1), hm.group(2), [])
        elif cur is not None:
            cur[2].append(l)
        i += 1
    if cur:
        body.append(render_step(*cur))
    grouped, index = [], 0
    while index < len(body):
        if 'data-platform=' not in body[index]:
            grouped.append(body[index])
            index += 1
            continue
        run = []
        while index < len(body) and 'data-platform=' in body[index]:
            run.append(body[index])
            index += 1
        grouped.append(platform_group("\n".join(run)))
    return {"num": num.replace("Exercise ", "").strip(), "name": name.strip(),
            "meta": meta, "intro": intro, "body": "\n".join(grouped)}


def render_intro(lines):
    """The exercise's opening comment: paragraphs, with indented lines kept as a block."""
    out, para, pre = [], [], []
    texts = [comment_text(l) if l.startswith("--") else l for l in lines]

    def fp():
        if para:
            out.append("<p>{}</p>".format(inline(" ".join(para))))
            para.clear()

    def fpre():
        if pre:
            out.append('<pre class="out">{}</pre>'.format(html.escape("\n".join(pre))))
            pre.clear()

    for t in texts:
        if not t.strip():
            fp()
            fpre()
        elif t.startswith("  "):
            fp()
            pre.append(t)
        else:
            fpre()
            para.append(t.strip())
    fp()
    fpre()
    return "\n".join(out)


def render_markdown(text):
    """Render the small Markdown subset used by the workshop's README files."""
    lines = text.splitlines()
    out, paragraph, items = [], [], []
    i = 0

    def flush():
        if paragraph:
            out.append('<p>{}</p>'.format(inline(' '.join(paragraph))))
            paragraph.clear()
        if items:
            out.append('<ol>{}</ol>'.format(''.join('<li>{}</li>'.format(inline(item)) for item in items)))
            items.clear()

    while i < len(lines):
        line = lines[i]
        if line.startswith('```'):
            flush()
            i += 1
            code = []
            while i < len(lines) and not lines[i].startswith('```'):
                code.append(lines[i])
                i += 1
            raw = '\n'.join(code)
            out.append('<div class="sql"><button class="copy" type="button">Copy</button>'
                       '<pre class="code">{0}</pre><textarea hidden>{0}</textarea></div>'.format(html.escape(raw)))
        elif not line.strip():
            flush()
        elif re.match(r'^#{1,3} ', line):
            flush()
            level = len(line) - len(line.lstrip('#'))
            out.append('<h{0}>{1}</h{0}>'.format(level, inline(line[level:].strip())))
        elif re.match(r'^\d+\. ', line):
            if paragraph:
                flush()
            items.append(re.sub(r'^\d+\. ', '', line))
        else:
            if items:
                flush()
            paragraph.append(line.strip()
                             .replace('(docs/docker.md)', '(/docker/)')
                             .replace('(https://acid-trip-pgsql.vercel.app/lessons/one-statement-two-rows/)',
                                      '(/lessons/one-statement-two-rows/)'))
        i += 1
    flush()
    result = '\n'.join(out)
    platform_pair = re.compile(
        r'<p>macOS:</p>\s*(<div class="sql">.*?</div>)\s*'
        r'<p>Windows \(PowerShell\):</p>\s*(<div class="sql">.*?</div>)', re.DOTALL)
    result = platform_pair.sub(lambda m: platform_group(
        '<div data-platform="macos"><p>macOS:</p>' + m.group(1) + '</div>'
        '<div data-platform="windows"><p>Windows (PowerShell):</p>' + m.group(2) + '</div>'), result)
    return result




def page(title, content, active=None):
    nav = "".join(
        '<li class="lesson-group"><span class="lesson-group-title">{}</span>'
        '<ol class="lessons">{}</ol></li>'.format(
            html.escape(group), "".join(
                '<li{}><a href="{}"><span class="n">{}.{}</span>{}</a></li>'.format(
                    ' class="on"' if active == url else "", url, group_num, index,
                    html.escape(name))
                for index, (url, name, _) in enumerate(items, 1)))
        for group_num, (group, _, items) in enumerate(COURSE, 1))
    return """<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>{title} · ACID Trip</title><link rel="icon" type="image/svg+xml" href="/favicon.svg"><link rel="stylesheet" href="/trip.css"></head>
<body><header><nav aria-label="Navigation"><a class="brand" href="/">ACID Trip<img src="/favicon.svg" alt="" width="26" height="26"></a>
<details class="lessons-mobile"><summary aria-label="Navigation menu"><span class="menu-icon" aria-hidden="true">☰</span></summary>
<div class="mobile-menu"><a class="nav-link" href="/">Lessons</a><ol class="lessons">{nav}</ol><a class="nav-link" href="/transfer/">Transfer simulation</a></div></details>
</nav></header>
<div class="wrap"><aside aria-label="Lessons">
<a class="nav-link" href="/">Lessons</a><ol class="lessons">{nav}</ol>
<a class="nav-link" href="/transfer/">Transfer simulation</a>
</aside>
<main>{content}</main></div><script src="/trip.js"></script></body></html>""".format(
        title=html.escape(title), nav=nav, content=content)


def main():
    if len(LESSONS) != 4:
        raise SystemExit("Expected exactly four exercise SQL files")
    OUT.mkdir(parents=True, exist_ok=True)
    parsed = {p.stem[:2]: parse_exercise(p) for p in LESSONS}
    flat = [(group, source, group_num, lesson_num, item)
            for group_num, (group, source, items) in enumerate(COURSE, 1)
            for lesson_num, item in enumerate(items, 1)]
    for index, (group, source, group_num, lesson_num, (url, title, parts)) in enumerate(flat):
        ex = parsed[source]
        if parts is None:
            body = ex["body"]
            intro = render_intro(ex["intro"])
        else:
            chunks = re.split(r'(?=<h2 class="part">)', ex["body"])
            numbered = {}
            for chunk in chunks[1:]:
                match = re.match(r'<h2 class="part">Part (\d+) · (.*?)</h2>', chunk)
                if match:
                    # The page title and the section heading need not repeat.
                    heading = '' if len(parts) == 1 else '<h2 class="part">{}</h2>'.format(match.group(2))
                    numbered[int(match.group(1))] = heading + chunk[match.end():]
            body = (chunks[0] if parts[0] == 1 else '') + ''.join(numbered[n] for n in parts)
            intro = render_intro(ex["intro"]) if parts[0] == 1 else ''
            if source == '02' and parts[0] != 1:
                intro = ('<p>Use sessions A and B. See '
                         '<a href="/lessons/whos-watching/">Who\'s watching?</a> '
                         'for connection instructions.</p>')
            if url == '/lessons/commitment-issues/':
                intro = ('<p>Use sessions A and B. After the previous crash, reconnect both '
                         'sessions using the instructions in <a href="/lessons/whos-watching/">'
                         'Who\'s watching?</a> This lesson resets the bank before starting.</p>')
        content = ('<p class="kicker">{} · Lesson {}.{}</p><h1>{}</h1>'
                   '<div class="intro">{}</div>{}').format(
                       html.escape(group), group_num, lesson_num, html.escape(title), intro, body)
        if url in TAKEAWAYS:
            content += '<h2 class="part">What to take away</h2><ul class="takeaways">{}</ul>'.format(
                ''.join('<li>{}</li>'.format(inline(item)) for item in TAKEAWAYS[url]))
        prev = flat[index - 1][4] if index else None
        nxt = flat[index + 1][4] if index + 1 < len(flat) else None
        content += '<nav class="pn" aria-label="Lesson navigation">{}{}</nav>'.format(
            '<a href="{}">← {}</a>'.format(prev[0], html.escape(prev[1])) if prev else '<span></span>',
            '<a href="{}">{} →</a>'.format(nxt[0], html.escape(nxt[1])) if nxt else '')
        target = OUT / url.strip('/')
        target.mkdir(parents=True, exist_ok=True)
        (target / "index.html").write_text(page(title, content, url), encoding="utf-8")
    for old_url, new_url in LEGACY_URLS.items():
        target = OUT / old_url.strip('/')
        target.mkdir(parents=True, exist_ok=True)
        (target / 'index.html').write_text(
            '<!doctype html><html lang="en"><head><meta charset="utf-8">'
            '<meta name="viewport" content="width=device-width,initial-scale=1">'
            '<meta http-equiv="refresh" content="0; url={0}">'
            '<link rel="canonical" href="{0}"><title>Lesson moved</title></head>'
            '<body><p>This lesson has moved. <a href="{0}">Open the lesson</a>.'
            '</p></body></html>'.format(html.escape(new_url, quote=True)), encoding='utf-8')
    readme = (ROOT / 'README.md').read_text(encoding='utf-8')
    overview = render_markdown(readme)
    overview = overview.replace('<h1>ACID Trip</h1>', '<h1 class="home-title">ACID Trip<img src="/favicon.svg" alt="" width="40" height="40"></h1>', 1)
    (OUT / "index.html").write_text(page("Lessons", overview), encoding="utf-8")
    docker_docs = OUT / 'docker'
    docker_docs.mkdir(exist_ok=True)
    (docker_docs / 'index.html').write_text(
        page('The Docker command', render_markdown((ROOT / 'docs' / 'docker.md').read_text(encoding='utf-8'))),
        encoding='utf-8')
    print("Built {} lessons in {}".format(len(flat), OUT))

if __name__ == "__main__":
    main()
