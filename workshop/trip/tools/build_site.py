#!/usr/bin/env python3
"""Generate the four lesson pages from the SQL files; run from any directory."""
import html
import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parents[3]
TRIP = ROOT / "workshop" / "trip"
OUT = ROOT / "dist"
LESSONS = sorted((TRIP / "exercises").glob("[0-9][0-9]_*.sql"))
LESSON_URL = {p.stem[:2]: "/" + p.stem.replace("_", "-") + "/" for p in LESSONS}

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
    for l in lines:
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
            code.append(l)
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
        pm, hm = PART.match(l), HEADER.match(l)
        if pm:
            if cur:
                body.append(render_step(*cur))
                cur = None
            body.append('<h2 class="part">{}</h2>'.format(inline(pm.group(1))))
            part_intro = []
            j = i + 1
            while j < len(lines) and not (HEADER.match(lines[j]) or PART.match(lines[j])):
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
                             .replace('(https://acid-trip-pgsql.vercel.app/01-all-or-nothing/)',
                                      '(/01-all-or-nothing/)'))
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
    nav = "".join('<li{}><a href="{}"><span class="n">{}</span>{}</a></li>'.format(
        ' class="on"' if active == p.stem[:2] else "", LESSON_URL[p.stem[:2]],
        p.stem[:2], html.escape(parse_exercise(p)["name"])) for p in LESSONS)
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
    for path in LESSONS:
        ex = parse_exercise(path)
        num = path.stem[:2]
        content = ('<p class="kicker">Lesson {}</p><h1>{}</h1><div class="intro">{}</div>'
                   '{}').format(num, html.escape(ex["name"]), render_intro(ex["intro"]),
                                ex["body"])
        target = OUT / path.stem.replace("_", "-")
        target.mkdir(parents=True, exist_ok=True)
        (target / "index.html").write_text(page(ex["name"], content, num), encoding="utf-8")
    readme = (ROOT / 'README.md').read_text(encoding='utf-8')
    overview = render_markdown(readme)
    overview = overview.replace('<h1>ACID Trip</h1>', '<h1 class="home-title">ACID Trip<img src="/favicon.svg" alt="" width="40" height="40"></h1>', 1)
    (OUT / "index.html").write_text(page("Lessons", overview), encoding="utf-8")
    docker_docs = OUT / 'docker'
    docker_docs.mkdir(exist_ok=True)
    (docker_docs / 'index.html').write_text(
        page('The Docker command', render_markdown((ROOT / 'docs' / 'docker.md').read_text(encoding='utf-8'))),
        encoding='utf-8')
    print("Built {} lessons in {}".format(len(LESSONS), OUT))

if __name__ == "__main__":
    main()
