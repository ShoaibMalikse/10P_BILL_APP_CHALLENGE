"""render_transcripts.py - turn the Claude Code JSONL transcripts into readable Markdown.

Usage (repo root):  python source/scripts/render_transcripts.py
Reads   source/docs/ai-trajectory/transcripts/**/*.jsonl  (already redacted)
Writes  source/docs/ai-trajectory/transcripts/md/*.md      (one file per session)

Kept: every user prompt, every assistant reply, and a one-line summary of each tool call.
Dropped: hidden reasoning blocks, tool outputs, images, and app bookkeeping records.
"""
import glob, json, os, re

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
SRC = os.path.join(REPO, 'source', 'docs', 'ai-trajectory', 'transcripts')
OUT = os.path.join(SRC, 'md')

REMINDER = re.compile(r'<system-reminder>.*?</system-reminder>', re.S)
TAGGED = re.compile(r'<(command-name|command-message|command-args|local-command-stdout|task-notification)>(.*?)</\1>', re.S)


def one_line(s, n=160):
    s = ' '.join(str(s).split())
    return s if len(s) <= n else s[:n - 1] + '…'


def tool_summary(b):
    name, i = b.get('name', '?'), b.get('input') or {}
    rel = lambda p: os.path.relpath(p, REPO).replace(os.sep, '/') if p and os.path.isabs(p) and p.lower().startswith(REPO.lower()) else p
    if name in ('Bash', 'PowerShell'):
        d = i.get('description') or ''
        return '%s: %s — `%s`' % (name, d, one_line(i.get('command', '').splitlines()[0] if i.get('command') else '', 120).replace('`', "'"))
    if name in ('Read', 'Write', 'Edit', 'NotebookEdit'):
        return '%s `%s`' % (name, rel(i.get('file_path') or i.get('notebook_path')))
    if name in ('Grep', 'Glob'):
        return '%s `%s`%s' % (name, one_line(i.get('pattern', ''), 80), (' in `%s`' % rel(i['path'])) if i.get('path') else '')
    if name == 'Agent':
        return 'Agent (%s): %s' % (i.get('subagent_type', 'general'), i.get('description', ''))
    if name == 'SendMessage':
        return 'SendMessage to `%s`' % i.get('to', '')
    if name == 'mcp__ccd_turn__update_plan':
        if 'items' in i:
            return 'Task list: ' + '; '.join(x.get('content', '') for x in i['items'])
        return None   # progress ticks only
    if name == 'mcp__ccd_turn__wrap_up':
        return 'Wrap-up: ' + one_line(i.get('recap', ''), 300)
    short = name.replace('mcp__Claude_Browser__', 'Browser.').replace('mcp__', '')
    args = {k: v for k, v in i.items() if k not in ('action_summary',)}
    return '%s %s' % (short, one_line(json.dumps(args, ensure_ascii=False), 140))


def user_text(content):
    if isinstance(content, str):
        parts, imgs = [content], 0
    else:
        parts = [b.get('text', '') for b in content if b.get('type') == 'text']
        imgs = sum(1 for b in content if b.get('type') == 'image')
    t = REMINDER.sub('', '\n'.join(parts))
    t = TAGGED.sub(lambda m: ('`%s`' % m.group(2).strip()) if m.group(1) in ('command-name', 'command-args') else
                   ('_(background task notification)_' if m.group(1) == 'task-notification' else ''), t).strip()
    if imgs:
        t += ('\n\n' if t else '') + '_(%d screenshot%s attached)_' % (imgs, 's' if imgs > 1 else '')
    return t


def render(path, title):
    out, tools = [], []

    def flush():
        if tools:
            out.append('\n'.join('- ' + t for t in tools) + '\n')
            tools.clear()

    for line in open(path, encoding='utf-8'):
        o = json.loads(line)
        t, m = o.get('type'), o.get('message') or {}
        if t == 'user' and not o.get('isMeta'):
            c = m.get('content')
            if isinstance(c, list) and all(b.get('type') == 'tool_result' for b in c):
                continue
            if o.get('isCompactSummary'):
                flush()
                out.append('> _Context limit reached: the earlier conversation was summarised and the session continued._\n')
                continue
            txt = user_text(c)
            if txt:
                flush()
                ts = (o.get('timestamp') or '')[:16].replace('T', ' ')
                out.append('### User · %s UTC\n\n%s\n' % (ts, txt))
        elif t == 'assistant':
            for b in m.get('content') or []:
                if b.get('type') == 'text' and b.get('text', '').strip():
                    flush()
                    out.append('**Claude:** ' + b['text'].strip() + '\n')
                elif b.get('type') == 'tool_use':
                    s = tool_summary(b)
                    if s:
                        tools.append(s)
    flush()
    head = ('# %s\n\n_Rendered from `%s` by `source/scripts/render_transcripts.py`. '
            'Shows every user prompt and assistant reply, with each tool call cut to one line. '
            'Hidden reasoning, tool outputs and images are left out; the JSONL file is the complete record. '
            'Secrets were replaced with `<password>`, `<user-email>` and `<ords-client-id>`._\n\n'
            % (title, os.path.relpath(path, SRC).replace(os.sep, '/')))
    return head + '\n'.join(out)


def first_prompt(path):
    for line in open(path, encoding='utf-8'):
        o = json.loads(line)
        if o.get('type') == 'user':
            return user_text((o.get('message') or {}).get('content') or '')
    return ''


def main():
    os.makedirs(OUT, exist_ok=True)
    rows = []
    main_p = os.path.join(SRC, 'main-session.jsonl')
    with open(os.path.join(OUT, '00-main-session.md'), 'w', encoding='utf-8', newline='\n') as f:
        f.write(render(main_p, 'Main session (orchestrator)'))
    rows.append(('00-main-session.md', 'Orchestrator: every prompt from the developer, plan, reviews, commits'))
    for n, p in enumerate(sorted(glob.glob(os.path.join(SRC, 'subagents', '*.jsonl'),), key=os.path.getmtime), 1):
        brief = one_line(first_prompt(p), 110)
        name = '%02d-%s.md' % (n, os.path.basename(p)[:-6])
        with open(os.path.join(OUT, name), 'w', encoding='utf-8', newline='\n') as f:
            f.write(render(p, 'Sub-agent %s' % os.path.basename(p)[:-6]))
        rows.append((name, 'Worker brief: ' + brief.replace('|', '/')))
    with open(os.path.join(OUT, 'README.md'), 'w', encoding='utf-8', newline='\n') as f:
        f.write('# Readable transcripts\n\nStart with `00-main-session.md`: it holds every prompt the developer typed, in order. '
                'The other files are the specialist workers the main session started; each begins with its brief.\n\n'
                '| File | Contents |\n|---|---|\n')
        f.writelines('| [%s](%s) | %s |\n' % (a, a, b) for a, b in rows)
    print('\n'.join('%-40s %7.0f KB' % (a, os.path.getsize(os.path.join(OUT, a)) / 1024) for a, _ in rows))


if __name__ == '__main__':
    main()
