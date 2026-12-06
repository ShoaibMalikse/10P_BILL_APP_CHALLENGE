"""record_demo.py - record the demo video on the live app (Playwright + installed Chrome;
frames come from the Chrome DevTools screencast, assembled by the system ffmpeg),
then cut it to <= 3 minutes with ffmpeg and add step captions.

Usage (repo root):
  pip install playwright==1.65.3          # uses the installed Chrome (channel="chrome")
  python source/scripts/record_demo.py [app_home_url]
Output: demo/demo.mp4 (and tmp/demo/raw.mp4, tmp/demo/marks.json, downloaded CSVs)

Shows, as the participant guide asks: starting (opening) the app, uploading a bill with the
image visible, the Level 1 details, answers to questions about the same bill, and
generating level1.csv / level2.csv for the 10 test bills on the Batch to CSV page.
The single-bill part uses a TRAINING bill; the batch part feeds the test bills to the app
exactly as a user would (the app reads them; nothing is hand-entered).
"""
import base64, glob, json, os, re, shutil, subprocess, sys, time

from playwright.sync_api import sync_playwright

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
ARGS = [a for a in sys.argv[1:] if not a.startswith('--')]
URL = ARGS[0] if ARGS else 'http://p1clntirfan.staritcloud.com:81/ords/r/billclg/utility-bill-decoder/home'
WORK = os.path.join(REPO, 'tmp', 'demo')
OUT = os.path.join(REPO, 'demo', 'demo.mp4')
TRAIN_BILL = os.path.join(REPO, 'data', 'train', 'bills', 'KESC_0008.png')
TEST_BILLS = sorted(glob.glob(os.path.join(REPO, 'data', 'test', 'bills', '*.*')))
TPL1 = os.path.join(REPO, 'data', 'test', 'csv', 'level1.csv')
TPL2 = os.path.join(REPO, 'data', 'test', 'csv', 'level2.csv')
W, H = 1280, 720
FONT = 'C\\:/Windows/Fonts/segoeui.ttf'

marks = []
t0 = None


def mark(name):
    marks.append((name, round(time.time() - t0, 2)))
    print('%7.1fs  %s' % (marks[-1][1], name), flush=True)


def smooth_scroll(page, total, steps=12, pause=0.25):
    for _ in range(steps):
        page.mouse.wheel(0, total / steps)
        page.wait_for_timeout(1000 * (pause))


def ask(page, question):
    page.click('#bd-ask-input')
    page.keyboard.type(question, delay=35)
    page.wait_for_timeout(1000 * (0.6))
    page.click('[data-bd-ask-send]')
    page.wait_for_timeout(1000 * (1.0))
    page.wait_for_function("() => !document.querySelector('[data-bd-ask-send]').disabled", timeout=120000)


def record():
    global t0
    shutil.rmtree(WORK, ignore_errors=True)
    os.makedirs(WORK)
    with sync_playwright() as p:
        browser = p.chromium.launch(channel='chrome', headless=True)
        ctx = browser.new_context(viewport={'width': W, 'height': H}, accept_downloads=True)
        page = ctx.new_page()
        frames = []
        cdp = ctx.new_cdp_session(page)

        def on_frame(ev):
            path = os.path.join(WORK, 'f%06d.jpg' % len(frames))
            with open(path, 'wb') as f:
                f.write(base64.b64decode(ev['data']))
            frames.append((ev['metadata']['timestamp'], path))
            cdp.send('Page.screencastFrameAck', {'sessionId': ev['sessionId']})

        cdp.on('Page.screencastFrame', on_frame)
        cdp.send('Page.startScreencast', {'format': 'jpeg', 'quality': 85, 'maxWidth': W, 'maxHeight': H})
        t0 = time.time()

        # 1. start: open the app (no login)
        page.goto(URL, wait_until='networkidle')
        mark('start')
        page.wait_for_timeout(1000 * (5))

        # 2. upload a bill; the image preview and progress stepper show while it is read
        mark('upload')
        page.set_input_files('[data-bd-file]', TRAIN_BILL)
        page.wait_for_timeout(500)
        # the preview image and progress stepper appear below the drop zone: bring them into view
        page.evaluate("document.querySelector('[data-bd-stepper]').scrollIntoView({behavior: 'smooth', block: 'center'})")
        page.wait_for_timeout(1000 * (4))
        mark('reading')
        page.wait_for_url(re.compile(r'/bill\?'), timeout=300000)
        page.wait_for_load_state('networkidle')
        mark('detail')

        # 3. Level 1 details: image, summary tiles, readings, charges, taxes, JSON
        page.wait_for_timeout(1000 * (4))
        smooth_scroll(page, 700)
        page.wait_for_timeout(1000 * (3))
        smooth_scroll(page, 900)
        page.wait_for_timeout(1000 * (3))
        smooth_scroll(page, 1100)
        page.wait_for_timeout(1000 * (3))
        smooth_scroll(page, 1400, steps=16)
        page.wait_for_timeout(1000 * (3))
        mark('detail_end')

        # 4. ask questions about the same bill
        page.evaluate('window.scrollTo(0, 0)')
        page.click('text=Ask about this bill')
        page.wait_for_load_state('networkidle')
        mark('ask')
        page.wait_for_timeout(1000 * (2))
        ask(page, 'How much tax am I paying on this bill?')
        mark('answer1')
        page.wait_for_timeout(1000 * (5))
        ask(page, 'Which month in the history had the highest units?')
        mark('answer2')
        page.wait_for_timeout(1000 * (6))

        if '--no-batch' in sys.argv:   # keep an earlier batch recording (tmp/demo_batch)
            mark('end')
        else:
            batch(page)
        cdp.send('Page.stopScreencast')
        ctx.close()
        browser.close()
        finish(frames)


def batch(page):
    if True:
        # 5. batch: the 10 test bills + the two template CSVs -> level1.csv / level2.csv
        # the menu link carries the session (a bare page URL lands on Home)
        href = page.evaluate(r"[...document.querySelectorAll('a')].map(a => a.href).find(h => /\/batch\?/.test(h))")
        page.goto(href, wait_until='networkidle')
        mark('batch')
        page.wait_for_timeout(1000 * (3))
        page.set_input_files('[data-bd-batch-files]', TEST_BILLS)
        page.wait_for_timeout(1000 * (2))
        page.set_input_files('[data-bd-tpl1]', TPL1)
        page.set_input_files('[data-bd-tpl2]', TPL2)
        page.wait_for_timeout(1000 * (3))
        page.click('[data-bd-batch-start]')
        mark('batch_running')
        page.wait_for_selector('[data-bd-batch-downloads]:not([hidden])', timeout=1500000)
        mark('batch_done')
        page.wait_for_timeout(1000 * (3))
        page.locator('[data-bd-batch-validation]').scroll_into_view_if_needed()
        page.wait_for_timeout(1000 * (4))
        for lvl in ('1', '2'):
            with page.expect_download() as d:
                page.click('[data-bd-download="%s"]' % lvl)
            d.value.save_as(os.path.join(WORK, d.value.suggested_filename))
            page.wait_for_timeout(1000 * (2))
        page.wait_for_timeout(1000 * (4))
        mark('end')


def finish(frames):
    # frames arrive only when the page changes: give each one its on-screen duration
    lst = os.path.join(WORK, 'frames.txt')
    def entry(path, dur=None):
        line = "file '%s'\n" % path.replace(os.sep, '/')
        return line + ('duration %.3f\n' % dur if dur is not None else '')

    with open(lst, 'w') as f:
        f.write(entry(frames[0][1], max(0.04, frames[0][0] - t0)))   # lead-in until the first frame
        for i, (ts, path) in enumerate(frames):
            nxt = frames[i + 1][0] if i + 1 < len(frames) else ts + 1
            f.write(entry(path, max(0.04, nxt - ts)))
        f.write(entry(frames[-1][1]))
    subprocess.run(['ffmpeg', '-y', '-loglevel', 'error', '-f', 'concat', '-safe', '0', '-i', lst,
                    '-vf', 'scale=%d:%d:force_original_aspect_ratio=decrease,pad=%d:%d:(ow-iw)/2:(oh-ih)/2,fps=25' % (W, H, W, H),
                    '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-crf', '18', os.path.join(WORK, 'raw.mp4')], check=True)
    with open(os.path.join(WORK, 'marks.json'), 'w') as f:
        json.dump(marks, f, indent=1)


def edit():
    m = dict(json.load(open(os.path.join(WORK, 'marks.json'))))
    raw = os.path.join(WORK, 'raw.mp4')
    braw, bm = raw, m
    if 'batch' not in m:   # recorded with --no-batch: batch footage from the earlier recording
        bdir = os.path.join(REPO, 'tmp', 'demo_batch')
        braw, bm = os.path.join(bdir, 'raw.mp4'), dict(json.load(open(os.path.join(bdir, 'marks.json'))))
    # (start, end, target seconds or None for real time, caption)
    segs = [
        (raw, max(0, m['start'] - 0.5), m['start'] + 5, None, '1  Start: open the live app - Oracle APEX + ORDS, no login'),
        (raw, m['upload'], m['reading'], None, '2  Upload a bill: the image shows while it uploads'),
        (raw, m['reading'], m['detail'], 8, '2  Gemini reads the bill, PL/SQL checks it (sped up)'),
        (raw, m['detail'], m['detail_end'], None, '3  Level 1 details: amounts, dates, readings, charges, taxes, JSON'),
        (raw, m['ask'], m['answer1'], 12, '4  Ask about the same bill (wait sped up)'),
        (raw, m['answer1'], m['answer2'], 12, '4  Every number is calculated in PL/SQL from the bill'),
        (raw, m['answer2'], m['answer2'] + 6, None, '4  Answers use only what the bill shows'),
        (braw, bm['batch'], bm['batch_running'], None, '5  Batch: the 10 test bills + the two template CSVs'),
        (braw, bm['batch_running'], bm['batch_done'], 12, '5  Processing 10 bills (sped up)'),
        (braw, bm['batch_done'], bm['end'], None, '5  Validated level1.csv + level2.csv downloaded'),
    ]
    parts, n = [], 0
    for src, a, b, target, cap in segs:
        dur = b - a
        speed = max(1.0, dur / target) if target else 1.0
        cap = cap.replace(':', '\\:').replace("'", '')
        vf = ('trim=start=%.2f:end=%.2f,setpts=(PTS-STARTPTS)/%.4f,fps=25,'
              "drawbox=x=0:y=ih-56:w=iw:h=56:color=black@0.72:t=fill,"
              "drawtext=fontfile='%s':text='%s':fontcolor=white:fontsize=26:x=24:y=h-42") % (a, b, speed, FONT, cap)
        out = os.path.join(WORK, 'seg%02d.mp4' % n)
        subprocess.run(['ffmpeg', '-y', '-loglevel', 'error', '-i', src, '-vf', vf,
                        '-an', '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-crf', '22', out], check=True)
        parts.append(out)
        n += 1
    lst = os.path.join(WORK, 'list.txt')
    with open(lst, 'w') as f:
        f.writelines("file '%s'\n" % p.replace('\\', '/') for p in parts)
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    subprocess.run(['ffmpeg', '-y', '-loglevel', 'error', '-f', 'concat', '-safe', '0', '-i', lst,
                    '-c', 'copy', '-movflags', '+faststart', OUT], check=True)
    dur = float(subprocess.run(['ffprobe', '-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', OUT],
                               capture_output=True, text=True).stdout)
    print('demo: %s  %.1f s  %.1f MB' % (OUT, dur, os.path.getsize(OUT) / 1e6))


if __name__ == '__main__':
    if '--edit-only' not in sys.argv:
        record()
    edit()
