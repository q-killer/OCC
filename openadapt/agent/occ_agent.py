"""
occ_agent.py - Open Cruise Control's agent: does what the person asks, on this PC, one checked step at a time.

  soul.md (next to this file) says who it is and how it works; edit it freely. The actions it can take, and the
  safety rules, are here in code, so editing soul.md can't break them.
  Hands: PowerShell and Python (run here, output streamed to the log), files, the kit's ready-made tasks (ask.ps1),
  recorded tasks (macros, replayed exactly; it only steps in where one fails), and the screen through ../hands.ps1:
  Windows' own UI Automation, mouse and keys, screenshots and OCR. Nothing extra installed. Private pipe, no network.
  Safety (code, not the model): things that can't be undone (delete, send, install, admin, security changes...)
  wait for the person's yes; never types passwords; Stop on the page, Esc, or the mouse in the top-left corner.
  Everything goes to <run>/events.jsonl, which the page shows live; screenshots are saved per look.

  python occ_agent.py --task "..." [--ui console|page] [--run-dir DIR] [--tasks tasks.json] [--model M]
                      [--learned DIR] [--after DIR] [--approve cant_undo|changes|never] [--max-steps 30]
  python occ_agent.py --macro <journey dir> [--params JSON]   replay a recorded task; take over only where a step fails
  python occ_agent.py --draft-macro DIR       describe a fresh recording (DIR/macro.json -> DIR/draft.json)
  python occ_agent.py --save-run DIR          save a finished run as a reusable task (journeys/learned-*)
  python occ_agent.py --search-runs "words"   find earlier runs by what was asked, commands, files or errors
Exit: 0 done, 1 gave up or failed, 2 stopped, 3 can't start.
"""
import argparse, asyncio, base64, datetime, hashlib, json, os, queue, re, shutil, subprocess, sys, threading, time, traceback, urllib.request, uuid

HERE = os.path.dirname(os.path.abspath(__file__))
OA = os.path.dirname(HERE)                                   # openadapt\
LOGS = os.path.join(OA, 'logs', 'agent')
NOTES = os.path.join(LOGS, 'notes.jsonl')
JOURNEYS = os.path.join(OA, 'journeys')
# gemma4:12b first: in the Dec 2026 test runs qwen3-vl:8b ignored "think off" and spent its whole answer thinking on
# most first steps (40-70 s lost each time), while gemma4:12b answered every step in 3-18 s and also reads the screen.
PREFER = ['gemma4:12b', 'qwen3-vl:8b-instruct', 'qwen3-vl:8b', 'qwen3-vl:4b-instruct', 'qwen3-vl:4b', 'gemma4:e4b', 'qwen3-vl:2b-instruct', 'qwen3-vl:2b']
# With no graphics card for models (under 2 GB of its memory), these instead, best first: a 12B model on a processor
# takes minutes a step (seen 2026-12-18, RTX pulled: gemma4:12b on 6 cores). Same list as llm.ps1 FkCpuAgentModels.
CPU_PREFER = ['gemma4:e4b', 'qwen3-vl:4b-instruct', 'qwen3-vl:4b', 'qwen3.5:4b', 'bonsai-2:4b', 'qwen3-vl:2b-instruct', 'qwen3-vl:2b', 'lfm3:1.7b']
# Models that think at length before every answer even when asked not to (seen 2026-12-21 on a laptop with no
# graphics card: qwen3-vl:4b took 160-483 s a step and once spent all 3000 tokens thinking). Their -instruct twin
# (same size, same Ollama page) answers straight away, so it is used whenever it is installed; without it, the
# thinking is closed for them before they start (an empty think block at the start of their answer).
THINKS = re.compile(r'^qwen3-vl:(?!.*instruct)', re.I)
CLOSED_THINK = '<think>\n\n</think>\n\n'


def instruct_twin(name):
    """qwen3-vl:4b -> qwen3-vl:4b-instruct (and :latest dropped); '' for a model that has no such twin."""
    base = name[:-7] if name.endswith(':latest') else name
    if not THINKS.match(base): return ''
    return base.replace('-thinking', '') + '-instruct'
SMALL_BYTES = 6.5e9          # a model file up to this size runs at a usable pace on a processor
# Buttons a wizard or a long list is pressed through many times on purpose: not "going round in circles".
# A script that pops up a File Explorer window (explorer.exe, Start-Process explorer, start .): new
# windows pile up. open_app with the folder's path reuses one (hands.ps1 Use-ExplorerWindow).
WAITS_ON_GUI = re.compile(r'Start-Process\b(?=[^\n;|]*\.(?:exe|msi)\b)(?=[^\n;|]*-Wait\b)', re.I)
SILENT_SWITCH = re.compile(r'(?:^|[\s\'"])(?:/S|/quiet|/silent|/verysilent|/qn|/passive|--silent|-silent|/s\b)(?=$|[\s\'",])', re.I)
OPENS_EXPLORER = re.compile(r'(?<![\w.-])explorer(\.exe)?["\']?\s+(/[a-z,=]+\s*)*["\']?([a-z]:\\|\.\\?\s*$|\.["\';]|\$|%|shell:|::)'
                            r'|start-process\s+(-filepath\s+)?["\']?explorer\b|subprocess\.\w+\(\s*\[?\s*["\']explorer'
                            r'|(^|[;&|\n]\s*)start\s+\.\s*($|[;&|\n])', re.I | re.M)
STEP_THROUGH = re.compile(r'^\s*(next|back|previous|continue|ok|yes|no|cancel|close|skip|more|show more|load more|'
                          r'page down|page up|scroll (up|down)|line (up|down)|[<>\u203a\u2039\u00bb\u00ab]+|'
                          r'(view )?(next|previous|prev) (image|photo|picture|slide)|view (image|photo|picture) \d+)\s*[>.\u2026]*\s*$', re.I)
# A click that shows another photo (Facebook Marketplace: "View next image", "View photo 3"; 2026-12-13)
PHOTO_STEP = re.compile(r'\b(next|previous|prev)\b.*\b(image|photo|picture|slide)\b|\b(image|photo|picture) \d+\b', re.I)
REMOTE = re.compile(r'citrix|remote desktop|desktop viewer|vmware|virtualbox|hyper-v|parallels|\brdp\b|vnc|mstsc|wfica', re.I)
# Copy and paste through the clipboard: what Citrix and many remote desktops block (asked 2026-12-21).
CLIP_KEYS = re.compile(r'^\s*(ctrl|control)\s*\+\s*(c|v|x|insert)\s*$|^\s*shift\s*\+\s*(insert|delete)\s*$', re.I)
CLIP_CMD = re.compile(r'\b(set|get)-clipboard\b|\bclip(\.exe)?\b|clipboard\]::|\bpyperclip\b|win32clipboard', re.I)


def inside_path(path, unc=''):
    """Where a folder on this PC is seen from inside a Citrix session: a share stays as it is; a mapped drive becomes
    its share; a disk of this PC goes through Citrix's client drive mapping (\\\\Client\\D$\\...). Same rule as
    platform.ps1 Get-InsidePath."""
    p = (path or '').strip()
    if not p: return ''
    if p.startswith('\\\\'): return p
    m = re.match(r'^([A-Za-z]):\\?(.*)$', p)
    if not m: return p
    if unc: return (unc.rstrip('\\') + '\\' + m.group(2)).rstrip('\\')
    return ('\\\\Client\\' + m.group(1).upper() + '$\\' + m.group(2)).rstrip('\\')


def portable_apps(roots=None):
    """Portable apps the agent can start: <kit drive>\\PortableApps\\*\\App\\AppInfo\\appinfo.ini (the PortableApps.com
    Format: [Details] Name and Category, [Control] Start, relative to the app's folder), plus every .exe in the folders
    settings.json "portable_apps" lists. Same rule as platform.ps1 Get-PortableApps. -> [{name, category, exe}]"""
    import configparser
    out = []
    if roots is None:
        drive = os.path.splitdrive(os.path.abspath(OA))[0]
        roots = [os.path.join(drive + os.sep, 'PortableApps')] if drive else []
        try:
            with open(os.path.join(OA, 'settings.json'), encoding='utf-8-sig') as f: extra = (json.load(f) or {}).get('portable_apps') or []
        except Exception: extra = []
        extra = [str(x) for x in extra if isinstance(x, str)]
    else:
        roots, extra = list(roots), []
    for root in roots:
        if not os.path.isdir(root): continue
        for app in sorted(os.listdir(root)):
            ini = os.path.join(root, app, 'App', 'AppInfo', 'appinfo.ini')
            if not os.path.isfile(ini): continue
            cp = configparser.ConfigParser(interpolation=None, strict=False)
            try:
                with open(ini, encoding='utf-8-sig', errors='replace') as f: cp.read_file(f)
            except Exception: continue
            start = cp.get('Control', 'Start', fallback='').strip()
            if not start: continue
            out.append({'name': cp.get('Details', 'Name', fallback=app).strip() or app,
                        'category': cp.get('Details', 'Category', fallback='Utilities').strip() or 'Utilities',
                        'exe': os.path.join(root, app, start)})
    for folder in extra:
        if not os.path.isdir(folder): continue
        for fn in sorted(os.listdir(folder)):
            if fn.lower().endswith('.exe'):
                out.append({'name': os.path.splitext(fn)[0], 'category': 'Tools', 'exe': os.path.join(folder, fn)})
    return out


def citrix_settings(path=None):
    """settings.json "citrix": mode auto (when a Citrix or remote window is in front) | on | off, and the shared
    folder (here, and as seen inside the session)."""
    path = path or os.path.join(OA, 'settings.json')
    try:
        with open(path, encoding='utf-8-sig') as f: c = (json.load(f) or {}).get('citrix') or {}
    except Exception: c = {}
    mode = c.get('mode') if c.get('mode') in ('auto', 'on', 'off') else 'auto'
    shared = str(c.get('shared') or '').strip()
    return {'mode': mode, 'shared': shared, 'inside': str(c.get('inside') or '').strip() or inside_path(shared)}
RISKY = re.compile(r'\b(send|delete|remove|erase|wipe|format|uninstall|install|buy|purchase|pay|checkout|order|submit|transfer|book|reserve|'
                   r'sign ?out|log ?out|shut ?down|restart|reboot|overwrite|replace all|discard|empty|permanent\w*|reset|publish|'
                   r'post|share|approve|reject|accept|agree)\b', re.I)
ONE_TIME = re.compile(r'one-time|verification code|security code|\b(2fa|mfa|otp|pin|cvv|cvc)\b|authenticat|card ?number|expiration|expiry', re.I)
BROWSER_PM = re.compile(r'^\s*(browser|password manager|google password manager|chrome|edge)\s*$', re.I)   # sign_in via the browser's own manager
# "Sign in with Google" and friends, and programs that sign in through the browser (Git Credential Manager, VS Code).
SSO_BUTTON = re.compile(r'^\s*(sign ?in|log ?in|sign ?up|continue|connect)\s+(with|using|via|through)\s+(your |a |the )?'
                        r'(google|microsoft|apple|github|facebook|browser|web browser)\b', re.I)
SSO_HOSTS = {'google': {'accounts.google.com'},
             'microsoft': {'login.microsoftonline.com', 'login.live.com', 'login.microsoft.com', 'account.live.com'},
             'apple': {'appleid.apple.com', 'idmsa.apple.com', 'account.apple.com'},
             'github': {'github.com'},
             'facebook': {'www.facebook.com', 'facebook.com', 'm.facebook.com'}}
SSO_PROVIDER = re.compile(r'^\s*(google|microsoft|apple|github|facebook|browser handoff|web browser|account)\s*$', re.I)
CONSENT = re.compile(r'^\s*(allow|authori[sz]e( \S+)?|grant|accept|agree|continue|confirm|yes,? (continue|allow)|approve)\b', re.I)
ACCESS_ASK = re.compile(r'\baccess\b|permission|wants to|would like to|see, edit|see and|manage your|read your|on your behalf|scopes?\b', re.I)
BLOCKED = re.compile(r"sign(?:ed)? ?(?:in|out)|log(?:ged)? ?(?:in|out)|captcha|blocked|refus|error|denied|not available|"
                     r"can't (?:reach|open|load)|cannot (?:reach|open|load)|offline|no (?:more )?results|nothing (?:more|else)", re.I)
BROWSERS = {'chrome', 'msedge', 'firefox', 'brave', 'opera', 'vivaldi', 'iexplore', 'arc'}
SECRET = re.compile(r'password|passcode|passphrase|\bpin\b|secret|one-time code|\b2fa\b|\bmfa\b|card ?number|\bcvv\b|\bcvc\b|security code|expiration', re.I)
RISKY_KEYS = re.compile(r'^(delete|del|shift\+delete|shift\+del|alt\+f4|ctrl\+shift\+delete)$', re.I)
WIN = os.name == 'nt'
# for the agent's own commands: where the kit and its Python are ($env:OCC_KIT\tools\office.ps1, fetch.ps1, put.ps1 ...)
os.environ.setdefault('OCC_KIT', os.path.dirname(OA))
os.environ.setdefault('OCC_PY', sys.executable)
# small tools installed on demand (tools\get.ps1, Scoop, per user): reachable even if this process started before they were
_shims = os.path.join(os.environ.get('SCOOP') or os.path.join(os.path.expanduser('~'), 'scoop'), 'shims')
if WIN and os.path.isdir(_shims) and _shims.lower() not in os.environ.get('PATH', '').lower():
    os.environ['PATH'] = _shims + os.pathsep + os.environ.get('PATH', '')

for s in (sys.stdout, sys.stderr):
    try: s.reconfigure(errors='replace', line_buffering=True)
    except Exception: pass


def now(): return datetime.datetime.now().isoformat(timespec='seconds')


# ---- the log the page shows, and how the person answers ------------------------------------------------------------
class IO:
    """Every event goes to events.jsonl (the page polls it) and, in a console, to the screen. Answers come from
    inbox.jsonl (written by the page) or from the keyboard. A file named 'stop' in the run folder stops the run."""
    COLORS = {'think': '\033[90m', 'act': '\033[96m', 'ok': '\033[92m', 'done': '\033[92m', 'fail': '\033[91m',
              'error': '\033[91m', 'gave_up': '\033[91m', 'stopped': '\033[91m', 'ask': '\033[93m', 'approve': '\033[93m',
              'output': '\033[37m', 'say': '\033[95m', 'look': '\033[96m', 'note': '\033[93m'}

    def __init__(self, ui, run_dir, voice=False):
        self.ui, self.dir = ui, run_dir
        self.voice = Voice() if voice and ui == 'console' and WIN else None
        self.n = 0; self.lock = threading.Lock()
        self.events = os.path.join(run_dir, 'events.jsonl')
        self.inbox = os.path.join(run_dir, 'inbox.jsonl'); self.inbox_pos = 0
        self.says = []
        self.watch = StopWatch()
        threading.Thread(target=self._heartbeat, daemon=True).start()
        if os.path.exists(self.events):
            with open(self.events, encoding='utf-8') as f: self.n = sum(1 for _ in f)

    def _heartbeat(self):
        """'heartbeat' is touched every 3 s while this process lives: the page can tell a waiting run from a dead one,
        even after the page's own window was restarted."""
        hb = os.path.join(self.dir, 'heartbeat')
        while True:
            try:
                with open(hb, 'w') as f: f.write(now())
            except Exception: pass
            time.sleep(3)

    def emit(self, kind, text='', **kw):
        with self.lock:
            self.n += 1
            rec = {'n': self.n, 't': now(), 'kind': kind, 'text': str(text)}
            rec.update(kw)
            line = json.dumps(rec, ensure_ascii=False) + '\n'
            for i in range(40):   # a reader may hold the file for a moment (Windows): wait for it, don't crash the run
                try:
                    with open(self.events, 'a', encoding='utf-8') as f: f.write(line)
                    break
                except PermissionError:
                    if i == 39: raise
                    time.sleep(0.05)
        if self.ui == 'console' and kind not in ('start', 'end'):
            c = self.COLORS.get(kind, '')
            body = str(text) if kind != 'output' else '\n'.join('      ' + l for l in str(text).splitlines()[-25:])
            if kw.get('secs') is not None: body += f'  ({kw["secs"]:.0f} s' + (f', {kw["tok_s"]:.0f} tokens/s' if kw.get('tok_s') else '') + ')'
            print(f'{c}  {rec["t"][11:]} {kind:<7} {body}\033[0m' if c else f'  {kind}: {body}', flush=True)
            if self.voice and kind in ('ask', 'approve', 'done', 'gave_up', 'stopped'): self.voice.say(spoken(kind, text))
        self.write_now(kind, str(text), kw)
        return rec

    # now.json: what the run is doing this moment, in one small file the tray watches (asked 2026-12-22: a live tray).
    # state = working | waiting (a question or an OK) | done | problem; step counts the steps taken, total is known
    # for a playbook; label is the step in plain words; started is when the run began.
    NOW_STATE = {'ask': 'waiting', 'approve': 'waiting', 'done': 'done', 'end': 'done', 'gave_up': 'problem', 'stopped': 'done'}

    def write_now(self, kind, text, kw):
        now_ = getattr(self, 'now', None)
        if now_ is None:
            now_ = self.now = {'step': 0, 'total': 0, 'label': 'starting', 'state': 'working', 'started': now(), 'request': ''}
        if kind == 'start': now_['request'] = text[:200]
        if kind == 'act': now_['step'] += 1; now_['label'] = text[:160]
        if kind in ('ask', 'approve'): now_['label'] = text[:160]
        if kind == 'think' and now_['state'] == 'waiting': now_['label'] = 'working out the next step'
        if kind == 'end':
            if kw.get('outcome') not in ('done', 'stopped'): now_['state'] = 'problem'
            else: now_['state'] = 'done'
            now_['label'] = text[:160]
        else:
            now_['state'] = self.NOW_STATE.get(kind, 'working' if now_['state'] not in ('done', 'problem') else now_['state'])
        if kw.get('total'): now_['total'] = int(kw['total'])
        now_['t'] = now()
        try:
            tmp = os.path.join(self.dir, 'now.json.tmp')
            with open(tmp, 'w', encoding='utf-8') as f: json.dump(now_, f, ensure_ascii=False)
            os.replace(tmp, os.path.join(self.dir, 'now.json'))
        except Exception: pass

    def _read_inbox(self):
        try:
            with open(self.inbox, encoding='utf-8') as f:
                f.seek(self.inbox_pos); data = f.read(); self.inbox_pos = f.tell()
        except FileNotFoundError:
            return []
        out = []
        for line in data.splitlines():
            try: out.append(json.loads(line))
            except Exception: pass
        return out

    def take_says(self):
        """Corrections typed while it works ('tell it something')."""
        if self.ui == 'page':
            for m in self._read_inbox():
                if m.get('id') == 'say' and str(m.get('text', '')).strip(): self.says.append(str(m['text']).strip())
        out, self.says = self.says, []
        return out

    def stopped(self):
        return self.watch.stopped or os.path.exists(os.path.join(self.dir, 'stop'))

    def ask(self, kind, text, choices=(), timeout=1800, **kw):
        """kind 'ask' (a question) or 'approve' (yes / no / always / an instruction). None = no answer."""
        qid = uuid.uuid4().hex[:10]
        self.emit(kind, text, id=qid, choices=list(choices), **kw)
        if self.ui == 'console':
            if not (sys.stdin and sys.stdin.isatty()) and os.environ.get('OCC_AGENT_INTERACTIVE') != '1': return None
            bring_console_forward()
            for i, c in enumerate(choices, 1): print(f'\033[93m      {i}. {c}\033[0m')
            if kind == 'approve': print('\033[90m      Enter or y = do it   n = don\'t   a = always in this run   or type what to do instead\033[0m')
            heard = self.voice.answer(kind, choices) if self.voice else None
            if heard is not None:
                print(f'\033[95m    (heard: {heard})\033[0m'); ans = heard
            else:
                try: ans = input('    > ').strip()
                except EOFError: return None
        else:
            t0, ans = time.time(), None
            while ans is None:
                if self.stopped() or time.time() - t0 > timeout: return None
                for m in self._read_inbox():
                    if m.get('id') == qid and ans is None: ans = str(m.get('text', '')).strip()   # the first answer counts; repeats are ignored
                    elif m.get('id') == 'say' and str(m.get('text', '')).strip(): self.says.append(str(m['text']).strip())
                if ans is None: time.sleep(0.4)
        if choices and ans.isdigit() and 1 <= int(ans) <= len(choices): ans = choices[int(ans) - 1]
        self.emit('answer', ans, id=qid)
        return ans


class Voice:
    """Speaking and listening through openadapt\\voice.ps1 (Windows' own System.Speech: offline, nothing downloaded).
    Speech is queued so lines don't talk over each other, and it finishes before listening starts, so it never hears
    itself. Answers to questions with choices only count as one of those exact phrases, heard with confidence; a
    yes to something that can't be undone has to be the whole "yes do it". Anything unclear goes to the keyboard."""
    def __init__(self):
        self.q = queue.Queue()
        self.ps = os.path.join(OA, 'voice.ps1')
        threading.Thread(target=self._speaker, daemon=True).start()

    def _run(self, args, text='', timeout=60):
        env = dict(os.environ, OCC_VOICE_TEXT=text)
        try:
            r = subprocess.run([powershell_exe(), '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', self.ps] + args,
                               capture_output=True, text=True, timeout=timeout, env=env, creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
            return r.stdout
        except Exception:
            return ''

    def _speaker(self):
        while True:
            t = self.q.get()
            try: self._run(['-Mode', 'say'], t, timeout=120)
            finally: self.q.task_done()

    def say(self, text):
        if text: self.q.put(text)

    def answer(self, kind, choices, secs=8):
        self.q.join()                                              # let it finish talking first
        if kind == 'approve': phrases = {'yes do it': 'Yes, do it', 'no': 'No', 'always in this run': 'Always, in this run'}
        else: phrases = {k: c for c in choices for k in [phrase_key(c)] if k}
        args = ['-Mode', 'listen', '-Seconds', str(secs)]
        if phrases: args += ['-Choices', '|'.join(phrases)]
        print('\033[95m      (listening... if it doesn\'t catch it, type the answer)\033[0m', flush=True)
        try: got = json.loads((self._run(args, timeout=secs * 3 + 15) or '{}').strip().splitlines()[-1])
        except Exception: return None
        text, conf = str(got.get('text') or '').strip(), float(got.get('confidence') or 0)
        if not text: return None
        if phrases:
            key = phrase_key(text)
            return phrases[key] if key in phrases and conf >= 0.8 else None
        return text if conf >= 0.6 else None


def phrase_key(s): return ' '.join(re.sub(r'[^\w ]', ' ', str(s)).lower().split())


def spoken(kind, text):
    """What to read out: the question or the answer, without paths, links and long output."""
    t = re.sub(r'https?://\S+', 'a link', str(text))
    t = re.sub(r'[A-Za-z]:\\\S+', 'a file', t)
    t = re.sub(r'\s+', ' ', t).strip()
    lead = {'approve': 'May I ', 'gave_up': 'I could not finish. ', 'stopped': 'Stopped. '}.get(kind, '')
    if kind == 'approve': t = t[0].lower() + t[1:] if t else t; t = lead + t.rstrip('.?') + '?'
    else: t = lead + t
    return t[:400]


def bring_console_forward():
    if not WIN: return
    try:
        import ctypes
        k, u = ctypes.windll.kernel32, ctypes.windll.user32
        h = k.GetConsoleWindow()
        if h:
            fg = u.GetForegroundWindow()
            t1 = u.GetWindowThreadProcessId(fg, None); t2 = k.GetCurrentThreadId()
            u.AttachThreadInput(t1, t2, True); u.ShowWindow(h, 9); u.SetForegroundWindow(h); u.AttachThreadInput(t1, t2, False)
    except Exception:
        pass


# ---- the graphics card --------------------------------------------------------------------------------------------
def gpu_kind(name):
    """A graphics adapter's name -> 'card' (memory of its own), 'built-in' (shares the RAM; Ollama leaves it out by
    default, so models run on the processor) or 'none'. Same rule as platform.ps1 Get-GpuKind."""
    n = (name or '').strip()
    if not n or re.search(r'basic display|basic render|remote display|indirect display|virtual|hyper-v|vmware|parsec|citrix', n, re.I): return 'none'
    if re.search(r'nvidia|geforce|quadro|tesla|rtx|radeon\s*(\(tm\)\s*)?(rx|pro|vii)|firepro|arc(\(tm\))?\s*[ab]\d', n, re.I): return 'card'
    if re.search(r'intel|uhd|iris|radeon|vega|adreno|apple|mali', n, re.I): return 'built-in'
    return 'card'


def nvidia_gb(run=None):
    """NVIDIA graphics memory in GB from nvidia-smi, or 0. Never raises: seen 2026-12-18, with the card pulled the
    driver's nvidia-smi was still there and printed an error instead of a number, which stopped model selection."""
    exe = shutil.which('nvidia-smi')
    if not exe: return 0.0
    run = run or subprocess.run
    try: out = run([exe, '--query-gpu=memory.total', '--format=csv,noheader,nounits'], capture_output=True, text=True,
                   timeout=15, creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
    except Exception: return 0.0
    if getattr(out, 'returncode', 1) != 0: return 0.0
    mb = [float(x) for x in re.findall(r'^\s*(\d+(?:\.\d+)?)\s*$', out.stdout or '', re.M)]
    return round(sum(mb) / 1024, 1)


def vram_gb():
    """Graphics memory models can use: OCC_VRAM_GB (set by hand), else FK_VRAM_GB (platform.ps1 Get-VramGB, set by
    the page, the console and the phone), else nvidia-smi. Under 2 = no graphics card: small models, more time."""
    for k in ('OCC_VRAM_GB', 'FK_VRAM_GB'):
        v = (os.environ.get(k) or '').strip()
        if re.fullmatch(r'\d+(\.\d+)?', v): return float(v)
    return nvidia_gb()


# ---- the model -----------------------------------------------------------------------------------------------------
def _http(url, body=None, timeout=900):
    req = urllib.request.Request(url, data=None if body is None else json.dumps(body).encode(),
                                 headers={'Content-Type': 'application/json'})
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))     # 127.0.0.1: never through a proxy
    with opener.open(req, timeout=timeout) as r:
        return json.loads(r.read().decode('utf-8'))


def parse_reply(text):
    """The model's JSON, or None. A reply cut off inside "thinking" (the last field, so everything the agent acts on
    is complete) is closed and used; a reply cut off anywhere else is never guessed at (it could be half a command)."""
    text = (text or '').strip()
    if not text: return None
    i = text.find('{')
    if i < 0: return None
    body = text[i:]
    try:
        v = json.loads(body); return v if isinstance(v, dict) else None
    except Exception: pass
    for tail in ('"}', '}', '\"}'):
        try: v = json.loads(body + tail)
        except Exception: continue
        if isinstance(v, dict) and list(v)[-1:] == ['thinking'] and v.get('action') in ACTION_NAMES: return v
    return None


def tok_rate(out):
    """How fast the model wrote its answer, in tokens a second, from Ollama's own counters (eval_count over
    eval_duration, in nanoseconds), or None. Shown with each step so a slow model or a PC under load is easy to see."""
    try:
        n, ns = int(out.get('eval_count') or 0), int(out.get('eval_duration') or 0)
        return round(n / (ns / 1e9), 1) if n > 0 and ns > 0 else None
    except Exception: return None


def small_model(name, sizes):
    """Runs at a usable pace on a processor: one of CPU_PREFER, or a file up to SMALL_BYTES."""
    base = name[:-7] if name.endswith(':latest') else name
    size = sizes.get(name) or sizes.get(base) or sizes.get(base + ':latest') or 0
    return base in CPU_PREFER or (0 < size <= SMALL_BYTES)


def pick_model(names, wanted='', gpu=0.0, sizes=None, planner=''):
    """(model, note) for this PC. With a graphics card: the one asked for, else PREFER's first installed. With none
    (gpu under 2): CPU_PREFER's first installed instead, and a big model asked for (settings.json) is swapped for it,
    since on a processor it takes minutes a step. The note says so in plain words ('' = nothing to say)."""
    sizes = sizes or {}
    has = lambda m: m in names or m + ':latest' in names
    cpu = gpu < 2
    if wanted and instruct_twin(wanted) and has(instruct_twin(wanted)):
        twin = instruct_twin(wanted)
        return twin, (f'Using {twin}, the version of {wanted} that answers without thinking at length first '
                      f'(the same model otherwise); your setting stays {wanted}.')
    small = next((m for m in CPU_PREFER if has(m)), None)
    if wanted:
        if not cpu or small_model(wanted, sizes): return wanted, ''
        if small: return small, (f'No graphics card for models on this PC, so {wanted} (your setting) would run on the processor '
                                 f'and take minutes a step. Using {small} for this run instead; {wanted} is used again '
                                 'once a graphics card is back.')
        return wanted, (f'No graphics card for models on this PC: {wanted} runs on the processor, so each step is slow. '
                        f'A small model ({CPU_PREFER[0]} or {CPU_PREFER[1]}) would be much faster: Setup > Model downloads one.')
    order = (CPU_PREFER + [m for m in PREFER if small_model(m, sizes)] + PREFER) if cpu else PREFER
    name = next((m for m in order if has(m)), None) or (planner if planner and has(planner) else None) or \
           next((t for t in sorted(names) if 'embed' not in t and not t.endswith(':latest')), None) or \
           next((t for t in sorted(names) if 'embed' not in t), None)
    if not name: return None, ''
    if instruct_twin(name) and has(instruct_twin(name)): name = instruct_twin(name)
    if cpu and THINKS.match(name):
        return name, (f'No graphics card for models on this PC, and {name} thinks at length before each answer, which takes '
                      f'minutes on a processor. OCC closes its thinking for it; {instruct_twin(name)} (the same size, '
                      'answers straight away) would be faster: Settings > This computer > A model that sees the screen > Add it.')
    if cpu and not small_model(name, sizes):
        return name, (f'No graphics card for models on this PC: {name} runs on the processor, so each step is slow. '
                      f'A small model ({CPU_PREFER[0]} or {CPU_PREFER[1]}) would be much faster: Setup > Model downloads one.')
    return name, ('No graphics card for models on this PC, so the model runs on the processor: '
                  f'using {name}, a small one, and allowing more time a step.' if cpu else '')


class Model:
    def __init__(self, url, wanted='', ctx=16384, gpu=None, quiet=False):
        self.url, self.ctx = url.rstrip('/'), ctx
        self.last = {}
        self.gpu = vram_gb() if gpu is None else gpu
        self.timeout = 900 if self.gpu >= 2 else 2400          # a processor is several times slower than a card
        try: models = _http(self.url + '/api/tags', timeout=10).get('models', [])
        except Exception as e: raise SystemExit(f"The model engine (Ollama) isn't answering at {self.url} ({e}). Start Open Cruise Control, or Setup > Model engine.")
        tags = [m['name'] for m in models]
        self.sizes = {m['name']: m.get('size') or 0 for m in models}
        names = set(tags) | {t[:-7] for t in tags if t.endswith(':latest')}
        if wanted and wanted not in names: raise SystemExit(f'The model {wanted} (settings.json agent.model) is not installed: ollama pull {wanted}')
        self.name, self.note = pick_model(names, wanted, self.gpu, self.sizes, os.environ.get('FK_MODEL', ''))
        if quiet: self.note = ''
        if not self.name: raise SystemExit('No model is installed. Setup > Model downloads one that fits this PC.')
        self.installed = [t for t in tags if 'embed' not in t]
        try: caps = _http(self.url + '/api/show', {'model': self.name}, timeout=30).get('capabilities', [])
        except Exception: caps = []
        self.vision, self.thinking = 'vision' in caps, 'thinking' in caps

    def json(self, system, user, schema, image=None, tokens=1500):
        msg = {'role': 'user', 'content': user}
        self.bad = []                                          # raw replies that failed, kept for the run's log
        if image is not None and self.vision: msg['images'] = [base64.b64encode(image).decode()]
        why = ''
        for attempt in (1, 2):                                 # the second try gets twice the room
            msgs = [{'role': 'system', 'content': system}, msg]
            if THINKS.match(self.name): msgs.append({'role': 'assistant', 'content': CLOSED_THINK})   # answer, don't think
            body = {'model': self.name, 'stream': False, 'format': schema, 'keep_alive': '20m',
                    'messages': msgs,
                    'options': {'temperature': 0.2 if attempt == 1 else 0.4, 'num_ctx': self.ctx, 'num_predict': tokens * attempt}}
            if self.thinking: body['think'] = False
            t0 = time.time()
            out = _http(self.url + '/api/chat', body, timeout=getattr(self, 'timeout', 900))
            m = out.get('message') or {}
            self.last = {'secs': round(time.time() - t0, 1), 'prompt_tokens': out.get('prompt_eval_count'),
                         'answer_tokens': out.get('eval_count'), 'stop': out.get('done_reason'), 'attempt': attempt,
                         'tok_s': tok_rate(out)}
            # Some models put the answer in "thinking" even when asked not to think: read both.
            for cand in (m.get('content'), m.get('thinking')):
                got = parse_reply(cand)
                if got is not None: return got
            got_text = (m.get('content') or m.get('thinking') or '').strip()
            self.bad.append({'attempt': attempt, 'stop': out.get('done_reason'), 'eval_count': out.get('eval_count'),
                             'content': (m.get('content') or '')[-4000:], 'thinking': (m.get('thinking') or '')[-4000:]})
            if not (m.get('content') or '').strip() and (m.get('thinking') or '').strip():
                # It spent its whole answer thinking (and the schema never applied). If "think off" wasn't sent because
                # the engine didn't list the capability, send it now; if it was sent and ignored, more room only buys a
                # longer ramble, so stop here and let the run switch to another model.
                if not self.thinking:
                    self.thinking = True; why = 'it only "thought" and never answered'; continue
                self.rambles = True
                raise RuntimeError(f'it only "thought" and never answered, even with thinking turned off '
                                   f'({out.get("eval_count")} tokens in {self.last["secs"]:.0f} s, model {self.name})')
            if out.get('done_reason') == 'length':
                why = f'it hit its length limit ({out.get("eval_count")} tokens) before finishing'
            elif not got_text:
                why = 'it answered nothing'
            else:
                why = f'it answered in the wrong shape: {got_text[:160]!r}'
        raise RuntimeError(f'{why} (in {self.last["secs"]:.0f} s, {self.last.get("prompt_tokens") or "?"} tokens of prompt, model {self.name})')


def placement(ps, name):
    """Where Ollama has the model loaded, from /api/ps: 'gpu', 'cpu', 'split' (part on each) or '' (not loaded)."""
    for m in (ps or {}).get('models', []) or []:
        if name in (m.get('name'), m.get('model')) or (m.get('name') or '').replace(':latest', '') == name:
            size, vr = int(m.get('size') or 0), int(m.get('size_vram') or 0)
            if vr <= 0: return 'cpu'
            return 'gpu' if size and vr >= size * 0.95 else 'split'
    return ''


class NoModel:
    """No model engine: recorded tasks still replay; the agent just can't take over a failed step."""
    def __init__(self, why): self.name, self.vision, self.installed, self.last, self.why, self.url, self.ctx, self.note, self.gpu = '(no model)', False, [], {}, why, '', 0, '', 0
    def json(self, *a, **k): raise RuntimeError(self.why)


SCREEN_ACTIONS = ('look', 'click', 'double_click', 'right_click', 'type', 'key', 'scroll', 'open_app', 'switch_to', 'sign_in', 'check_photos')
ACTION_NAMES = ['shell', 'python', 'write_file', 'append_file', 'use_task', 'look', 'click', 'double_click', 'right_click', 'type', 'key',
                'scroll', 'open_app', 'switch_to', 'wait', 'sign_in', 'check_photos', 'past_runs', 'ask_user', 'remember', 'done', 'give_up']
# What the agent acts on comes first and "thinking" last, capped: a model that rambles runs out of room in its
# thoughts, after everything that matters (parse_reply then still uses it), never in the middle of a command.
DECIDE = {'type': 'object', 'required': ['action', 'text', 'target', 'path', 'task', 'params', 'choices', 'enter', 'risk', 'thinking'],
          'properties': {
              'action': {'type': 'string', 'enum': ACTION_NAMES},
              'text': {'type': 'string'},
              'target': {'type': 'integer'},
              'path': {'type': 'string'},
              'task': {'type': 'string'},
              'params': {'type': 'array', 'items': {'type': 'object', 'required': ['name', 'value'],
                                                    'properties': {'name': {'type': 'string'}, 'value': {'type': 'string'}}}},
              'choices': {'type': 'array', 'items': {'type': 'string'}},
              'enter': {'type': 'boolean'},
              'risk': {'type': 'string', 'enum': ['none', 'changes_something', 'cannot_undo']},
              'thinking': {'type': 'string', 'maxLength': 300}}}

ACTIONS = """# Your tools: answer with exactly ONE action per step (unused fields: "" / 0 / [] / false)
  shell        text = PowerShell to run on this PC (Windows PowerShell 5.1). Output comes back to you.
  python       text = a Python 3.12 script to run (saved to a work folder; print what you need to see).
  write_file   path = where (relative = the run's work folder), text = the whole content.
  append_file  path = a file, text = lines to add at its end (the rest stays as it is). For results gathered one at a
               time, add each when you have it instead of rewriting the file from memory. Write {page} where the
               link of the web page in front goes: the kit puts in its exact address (no long links to copy).
  use_task     task = a ready-made task's id (list below), params = [{name, value}] for its settings. Recorded
               tasks replay exactly; if one stops at a step, you get the screen and finish that part yourself.
  look         see the front window now: a numbered list of its buttons, fields and text (and a picture with the
               numbers on it, if you can see images). text = "read" also reads the text off the screen (Citrix, RDP).
  click / double_click / right_click   target = a number from the latest look.
  type         text = what to type; target = the field's number (0 = where the cursor is); enter = press Enter after.
  key          text = keys, e.g. "ctrl+s", "win+r", "enter", "esc", "alt+tab".
  scroll       target = number (0 = where the mouse is); text = "down" or "up".
  open_app     text = the program's name as in the Start menu (or a file, folder or web address to open).
  switch_to    text = (part of) an open window's title, from the look's list of open windows.
  wait         text = seconds (1-60).
  sign_in      text = a saved sign-in's name (SAVED SIGN-INS, when there are any); target = its user-name or password
               box; enter = press Enter after. The kit fills it in (you never see the password), and only on the site
               or program it was saved for. One-time codes and card details: ask_user.
               On a sign-in page in Chrome or Edge with no saved sign-in for it: text = "browser", target = the
               user-name box. The person picks their saved login in the browser's password manager and it fills the
               boxes; then you click the Sign in button. Never type a password yourself.
               "Sign in with Google" (Microsoft, Apple, GitHub, Facebook) or, in a program, "Sign in with your
               browser": text = "google" (etc., or "web browser"), target = that button. The person says yes, the
               kit checks the page that opens is really that provider's, then you pick the account; Allow on a
               permissions page is asked again. Prefer this to a password when the page offers it.
  check_photos text = one question to ask about each photo of the listing or product page in front, e.g. "Are the
               front seats visible? If so, leather or cloth?". The kit clicks through the page's photos (up to 12),
               shows you each one on its own, and gives back what each photo showed. Use it instead of clicking
               photos yourself; cite its photo numbers, and if no photo showed it, say "can't tell".
  past_runs    text = a few words to find in earlier runs on this PC (what was asked, commands, files, errors; add
               "failed" for runs that didn't finish). Gives back the closest runs: when, how each ended, its answer,
               the matching lines and its log folder. Use it when the person mentions something done before, or to
               reuse what worked last time. Only reads.
  ask_user     text = one short question; choices = 2-5 likely answers, or []. Only when you cannot go on without the
               person: a detail only they know, a real choice between outcomes they would care about, or something
               only they can do (a code, a sign-in). Not to ask leave for the obvious next step toward the request,
               and never for looking, checking, reading or searching: just do it. Steps that change or delete
               something are put to the person by the kit anyway (that is what risk is for), so don't ask first.
  remember     text = a fact worth keeping for next time (where something is, what the person prefers).
  done         text = the final answer for the person, with the real details you found.
  give_up      text = what stopped you and what the person could do.
risk: "none" = only looks; "changes_something" = changes that can be put back; "cannot_undo" = delete, send,
install, buy, format, accounts, security settings, admin. Mark it honestly: the person approves "cannot_undo" steps.
After a screen action you are shown the screen again. "thinking" comes last: one short sentence, why this step."""


# ---- the screen: ..\hands.ps1 -Serve, a private pipe of JSON lines --------------------------------------------------
class Hands:
    """Windows' own UI Automation, SendInput, screenshots and OCR, in one Windows PowerShell process started on demand."""
    def __init__(self, errlog):
        self.errlog, self.p, self.n, self.q = errlog, None, 0, queue.Queue()

    def start(self):
        cmd = json.loads(os.environ['OCC_HANDS']) if os.environ.get('OCC_HANDS') else \
              [powershell_exe(), '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', os.path.join(OA, 'hands.ps1'), '-Serve']
        if not WIN and not os.environ.get('OCC_HANDS'):
            raise RuntimeError('seeing and using the screen works on Windows only. Commands, scripts and tasks still work.')
        self.p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.errlog,
                                  creationflags=0x08000000 if WIN else 0)
        threading.Thread(target=self._reader, daemon=True).start()
        first = self._next(90)
        if not (first or {}).get('ready'): raise RuntimeError("the screen helper (hands.ps1) didn't start; see hands.log in the run folder")

    def _reader(self):
        for raw in iter(self.p.stdout.readline, b''):
            line = raw.decode('utf-8', errors='replace').strip()
            if line.startswith('{'):
                try: self.q.put(json.loads(line))
                except Exception: pass
        self.q.put(None)

    def _next(self, timeout):
        try: return self.q.get(timeout=timeout)
        except queue.Empty: return None

    def call(self, cmd, timeout=60, **args):
        self.n += 1
        self.p.stdin.write((json.dumps({'id': self.n, 'cmd': cmd, 'args': args}) + '\n').encode('utf-8')); self.p.stdin.flush()
        t0 = time.time()
        while time.time() - t0 < timeout:
            r = self._next(timeout - (time.time() - t0))
            if r is None: raise RuntimeError('the screen helper stopped (see hands.log in the run folder)')
            if r.get('id') == self.n:
                if not r.get('ok'): raise RuntimeError(r.get('error') or f'{cmd} failed')
                return r.get('result')
        raise RuntimeError(f'the screen helper took longer than {timeout}s to {cmd}')

    def close(self):
        if not self.p: return
        try: self.p.stdin.close(); self.p.wait(3)
        except Exception:
            try: self.p.kill()
            except Exception: pass


def macro_steps_text(macro, failed=0, params=None):
    """A recorded macro's steps in plain words, for the person and the model (failed = the step it stopped at)."""
    out = []
    for i, st in enumerate(macro.get('steps') or [], 1):
        t = st.get('target') or {}
        what = ' '.join(x for x in (t.get('type', ''), f'"{t["name"]}"' if t.get('name') else '', f'next to "{t["anchor"]["name"]}"' if (t.get('anchor') or {}).get('name') else '',
                                    f'in "{(t.get("window") or {}).get("title", "")}"' if (t.get('window') or {}).get('title') else '') if x)
        do = st.get('do')
        line = {'click': f'click {what}', 'type': f'type "{st.get("text", "")[:80]}" into {what}', 'type_secret': f'(you type a password into {what})',
                'key': f'press {st.get("keys")}', 'wait_for': f'wait for {what}', 'wait_gone': f'wait until {what} is gone',
                'open': f'open {st.get("name")}', 'for_each': f'for each row of {st.get("list")}:', 'end': '(end of the repeated steps)',
                'wait': f'wait {st.get("secs")}s'}.get(do, do)
        for k, v in (params or {}).items(): line = line.replace('{' + k + '}', str(v))
        if st.get('note'): line += f'  -- {st["note"]}'
        mark = '  <-- STOPPED HERE' if i == failed else ('  (done)' if failed and i < failed else '')
        out.append(f'  {i}. {line}{mark}')
    return '\n'.join(out)


# ---- what runs without asking in "changes" mode ----------------------------------------------------------------------
SAFE_CMDLETS = {c.lower() for c in '''Get-ChildItem Get-Item Get-ItemProperty Get-Content Get-Process Get-Service Get-Date
  Get-Volume Get-PSDrive Get-Disk Get-Partition Get-CimInstance Get-WmiObject Get-ComputerInfo Get-NetAdapter Get-NetIPAddress
  Get-NetIPConfiguration Get-DnsClientServerAddress Get-HotFix Get-Printer Get-LocalUser Get-WinEvent Get-StartApps Get-Command
  Get-Location Get-Culture Get-TimeZone Get-Uptime Get-FileHash Get-Acl Get-AppxPackage Get-Package Get-ScheduledTask
  Test-Path Test-Connection Test-NetConnection Resolve-DnsName Resolve-Path Split-Path Join-Path
  Select-Object Select-String Measure-Object Sort-Object Group-Object Where-Object Format-Table Format-List Format-Wide
  Compare-Object ConvertTo-Json ConvertTo-Csv ConvertFrom-Json ConvertFrom-Csv Out-String Write-Output'''.split()}
SAFE_ALIASES = {'dir', 'ls', 'gci', 'gi', 'gp', 'cat', 'gc', 'type', 'ps', 'gps', 'gsv', 'select', 'sort', 'where', '?',
                'ft', 'fl', 'fw', 'measure', 'group', 'sls', 'echo', 'pwd', 'gl', 'gcim', 'gwmi', 'hostname', 'whoami',
                'ipconfig', 'systeminfo', 'tasklist', 'nslookup', 'ping', 'tracert', 'driverquery', 'ver', 'where.exe',
                'rg', 'fd', 'jq', 'dust', 'tldr'}                     # tools\get.ps1 tools that only read (see TOOL_WRITES)
# ...except with the flags that make them run other programs or write: rg --pre, fd -x/-X, tldr --update/--clear-cache
TOOL_WRITES = re.compile(r'\b(rg|fd|tldr)\b[^|;]*\s(--pre\b|--pre-glob\b|-x\b|-X\b|--exec\b|--exec-batch\b|-u\b|--update\b|--clear-cache\b|--seed-config\b)', re.I)
SAFE_METHODS = {'tostring', 'toupper', 'tolower', 'trim', 'substring', 'split', 'contains', 'startswith', 'endswith',
                'replace', 'padleft', 'padright', 'round', 'tolocaltime', 'getfilename'}


PS_VERBS = set("""add approve assert backup block build checkpoint clear close compare complete compress confirm connect
  convert convertfrom convertto copy debug deny deploy disable disconnect dismount edit enable enter exit expand export find
  foreach format get grant group hide import initialize install invoke join limit lock measure merge mount move new open
  optimize out ping pop protect publish push read receive redo register remove rename repair request reset resize resolve
  restart restore resume revoke save search select send set show skip sort split start step stop submit suspend switch
  sync tee test trace unblock undo uninstall unlock unprotect unpublish unregister update use wait watch where write""".split())


# The kit's own document readers count as read-only when called exactly like this: one call, every argument a plain
# word, a '...' string or a "..." string without $ (nothing PowerShell would run: no $(...), (...), {...}, ;, |, >),
# and no option that writes (--out, --csv, --force).
KIT_CALL = re.compile(r"""^\s*&\s*(?:"\$env:OCC_KIT[\\/]tools[\\/](office|ocr-image)\.ps1"|\$env:OCC_KIT[\\/]tools[\\/](office|ocr-image)\.ps1)"""
                      r"""((?:\s+(?:'[^']*'|"[^"$`]*"|[^\s'"$`();{}&|<>@,]+))*)\s*$""", re.I)
KIT_TOKEN = re.compile(r"""'[^']*'|"[^"]*"|\S+""")


def kit_read(c):
    m = KIT_CALL.match(c)
    if not m: return False
    args = [t.strip('\'"').lower() for t in KIT_TOKEN.findall(m.group(3))]
    if (m.group(1) or m.group(2)).lower() == 'ocr-image': return True
    return bool(args) and args[0] in ('text', 'info', 'find', 'value', 'tables', 'fields', 'compare', 'help') and \
        not any(a in ('--out', '--csv', '--force') for a in args)


def read_only(cmd):
    """True only if every command in it just reads. Anything unknown counts as NOT read-only, so it is shown to you."""
    c = cmd.strip()
    if not c: return False
    if kit_read(c): return True
    if TOOL_WRITES.search(c): return False
    # a program named by path (.\x.exe, ..\x, C:\x, \\server\x) or starting with a digit (7z) is never assumed to only read
    if re.search(r'(?:^|[|;{(])\s*(?:\.{1,2}[\\/]|[A-Za-z]:[\\/]|[\\/]|\d+[A-Za-z_])', c): return False
    if re.search(r'[>`]|&&|\|\||\biex\b|(^|[\s;|({])&', c, re.I): return False        # redirection, call operator, escapes
    for m in re.finditer(r'(\[[\w.]+\])?\s*::\s*\w+', c):                                  # .NET static calls: only [math]
        if not (m.group(1) or '').lower() == '[math]': return False
    if re.search(r'\[(system\.)?(io|diagnostics|net|reflection|runtime|environment|activator|appdomain)\b', c, re.I): return False
    for m in re.finditer(r'\.(\w+)\(', c):                                                  # methods: only harmless text ones
        if m.group(1).lower() not in SAFE_METHODS: return False
    for m in re.finditer(r'\b([A-Za-z]+)-([A-Za-z]+)\b', c):                                 # every Verb-Noun anywhere, script blocks too
        if m.group(1).lower() in PS_VERBS and m.group(0).lower() not in SAFE_CMDLETS: return False
    for m in re.finditer(r'(?:^|[|;{(])\s*([A-Za-z][\w.?-]*)\b(?!\s*=)', c):              # what starts each command (not @{key=...})
        w = m.group(1).lower()
        if w in ('if', 'else', 'elseif', 'foreach', 'true', 'false', 'null', 'not', 'and', 'or'): continue
        if '-' in w:
            if w not in SAFE_CMDLETS: return False
        elif w not in SAFE_ALIASES: return False
    return not re.search(r'\b(rm|del|erase|rd|rmdir|ri|mv|move|cp|copy|ren|kill|spps|sc|ni|md|mkdir|shutdown|format|reg|'
                         r'net|takeown|icacls|cipher|diskpart|bcdedit|schtasks|wmic|curl|wget|iwr|irm)\b(?!-)', c, re.I)



class StopWatch:
    def __init__(self):
        self.stopped = False; self.quiet_until = 0; self.why = ''
        if os.name == 'nt': threading.Thread(target=self._run, daemon=True).start()

    def _run(self):
        import ctypes
        from ctypes import wintypes
        class MONITORINFO(ctypes.Structure):
            _fields_ = [('cbSize', wintypes.DWORD), ('rcMonitor', wintypes.RECT), ('rcWork', wintypes.RECT), ('dwFlags', wintypes.DWORD)]
        u = ctypes.windll.user32; pt = wintypes.POINT(); mi = MONITORINFO(); mi.cbSize = ctypes.sizeof(MONITORINFO)
        u.MonitorFromPoint.restype = wintypes.HANDLE; u.MonitorFromPoint.argtypes = [wintypes.POINT, wintypes.DWORD]
        u.GetMonitorInfoW.argtypes = [wintypes.HANDLE, ctypes.POINTER(MONITORINFO)]
        while not self.stopped:
            if time.time() > self.quiet_until:
                if u.GetAsyncKeyState(0x1B) & 0x8000:                               # Esc = emergency stop. Only Esc is ever read.
                    self.why = 'Esc was pressed'; self.stopped = True
                # The mouse in the top-left corner of the screen it is on. Not "x <= 2 and y <= 2": with a second monitor
                # left of or above the main one, all of its top edge has negative x and small y (stopped runs, 2026-12-08).
                elif u.GetCursorPos(ctypes.byref(pt)):
                    m = u.MonitorFromPoint(pt, 2)                                   # MONITOR_DEFAULTTONEAREST
                    if m and u.GetMonitorInfoW(m, ctypes.byref(mi)):
                        r = mi.rcMonitor
                        if 0 <= pt.x - r.left <= 2 and 0 <= pt.y - r.top <= 2:
                            self.why = 'the mouse went to the top-left corner of a screen'; self.stopped = True
            time.sleep(0.08)




# ---- what can't be undone -----------------------------------------------------------------------------------------
CANT_UNDO_PS = [
    (r'\bremove-\w+|\b(rm|del|erase|rd|rmdir|ri)\b(?!-)|\.delete\(|clear-recyclebin|clear-content|clear-disk|\bcleanmgr\b', 'it deletes something'),
    (r'format-volume|\bformat\s+[a-z]:|diskpart|initialize-disk|new-partition|set-disk|resize-partition|\bvssadmin\b|\bwbadmin\b', 'it changes disks or partitions'),
    # Install-Module/-Package/...: a cmdlet, so not right after "-", "\", "/" or "." ("playnite-install-result.txt" is a file name)
    (r'(?<![\w\-\\/.])(un)?install-\w+|\bwinget\s+(install|uninstall|upgrade|remove)|\bchoco\s+(install|uninstall|upgrade)|\bmsiexec\b|\.msi\b|remove-appxpackage|\bscoop\s+(install|uninstall)', 'it installs or uninstalls software'),
    (r'stop-computer|restart-computer|\bshutdown\b|\blogoff\b', 'it shuts down, restarts or signs out'),
    (r'send-mailmessage|invoke-(webrequest|restmethod)[^|;]*-method\s+(post|put|delete|patch)|\bcurl\b[^|;]*\s-(x|d|-data)\b', 'it sends something'),
    (r'set-executionpolicy|set-mppreference|add-mppreference|netsh\s+advfirewall|set-netfirewall|disable-netfirewall|new-netfirewallrule|'
     r'bcdedit|\bmanage-bde\b|disable-bitlocker|\bcipher\s+/w|takeown|icacls[^|;]*/(grant|deny|remove|reset|setowner)|set-acl|\buac\b|enablelua', 'it changes security settings'),
    (r'\bnet\s+(user|localgroup|accounts)\b|new-localuser|set-localuser|add-localgroupmember|disable-localuser|set-aduser|new-aduser', 'it changes accounts'),
    (r'-verb\s+runas|\brunas\b|start-process[^|;]*-verb', 'it runs something as administrator'),
    (r'\breg(\.exe)?\s+(delete|add|import)|set-itemproperty\s+[^|;]*hklm|new-itemproperty\s+[^|;]*hklm', 'it changes the machine registry'),
    (r'stop-process|\btaskkill\b|\bkill\b|stop-service|disable-scheduledtask|unregister-scheduledtask|set-service[^|;]*disabled', 'it stops programs or services (unsaved work can be lost)'),
    (r'disable-netadapter|set-netipaddress|remove-netipaddress|set-dnsclientserveraddress|netsh\s+interface|route\s+(delete|add|change)', 'it changes network settings (this PC could lose its connection)'),
    (r'set-content|out-file(?![^|;]*-append)|(?<![>2])>(?!>)|copy-item[^|;]*-force|move-item[^|;]*-force|\[io\.file\]::write', 'it can overwrite a file'),
]
CANT_UNDO_PY = [
    (r'os\.(remove|unlink|rmdir|removedirs)|shutil\.rmtree|\.unlink\(|\.rmdir\(|send2trash', 'it deletes files'),
    (r'subprocess|os\.system|os\.popen|ctypes', 'it runs other programs'),
    (r'requests\.(post|put|delete|patch)|urlopen\([^)]*data=|smtplib|\.sendmail\(|send_message', 'it sends something'),
    (r'winreg\.(SetValue|DeleteKey|DeleteValue|CreateKey)', 'it changes the registry'),
]


# Steps that affect everyone on the computer, not just the task. A restart, shutdown or sign-out closes everyone's
# open work, so these always wait for a yes -- even in auto mode, and even when the run already has blanket approval.
KICKS_EVERYONE = re.compile(r'stop-computer|restart-computer|\bshutdown\b|\blogoff\b', re.I)

# Contained, reversible repair of a device, driver, service or network adapter. When the owner has said "do whatever
# is necessary" (--repair-ok), these run without a prompt: uninstalling/reinstalling a driver, resetting a device,
# restarting a service or adapter -- the steps a repair is made of, all put-back-able and scoped to the one device.
CONTAINED_REPAIR = re.compile(r'\bpnputil\b|(enable|disable|get|restart|remove)-pnpdevice|\bdevcon\b|update-?driver|'
                              r'(restart|start)-service|set-service\b[^|;]*-startuptype\s+(automatic|manual)|'
                              r'(enable|disable|restart|get)-netadapter', re.I)
# ...but even under "do whatever is necessary" these still wait for a yes: deleting data (not a device), formatting a
# disk, sending, paying, security settings, accounts, and installing/removing apps. (Device removal above is allowed;
# this matches remove-item / remove-appxpackage, not remove-pnpdevice.)
STILL_ASK_IN_REPAIR = re.compile(
    r'\b(rm|del|erase|rd|rmdir|ri)\b(?!-)|remove-item|clear-recyclebin|clear-content|clear-disk|'
    r'format-volume|\bformat\s+[a-z]:|diskpart|initialize-disk|new-partition|set-disk|resize-partition|vssadmin|wbadmin|'
    r'send-mailmessage|invoke-(webrequest|restmethod)[^|;]*-method\s+(post|put|delete|patch)|'
    r'set-executionpolicy|set-mppreference|add-mppreference|advfirewall|set-netfirewall|disable-netfirewall|new-netfirewallrule|'
    r'bcdedit|manage-bde|disable-bitlocker|takeown|icacls[^|;]*/(grant|deny|remove|reset|setowner)|set-acl|enablelua|'
    r'\bnet\s+(user|localgroup|accounts)\b|new-localuser|set-localuser|add-localgroupmember|disable-localuser|'
    r'remove-appxpackage|\bwinget\s+(install|uninstall|upgrade)|\bchoco\s+(install|uninstall)|msiexec|\.msi\b|\bscoop\s+(install|uninstall)',
    re.I)


WIN_PATH = re.compile(r'[A-Za-z]:\\(?:[^\\/:*?"<>|\r\n\'`;,()]+\\)*[^\\/:*?"<>|\r\n\'`;,()\s]+\.\w{1,5}')

# The drive-wipe: a recursive/forced delete whose target is a whole drive or a top-level system folder. Broken Windows
# path quoting causes it (a trailing "\" right before a closing quote escapes the quote, so "C:\x\" reads as the drive
# root), and it has really deleted whole drives in the wild. Refused outright -- not just asked -- because someone
# reviewing the line can't see the collapse coming, and a recursive delete bypasses the Recycle Bin.
DANGEROUS_DELETE = re.compile(
    r'remove-item[^|;]*-recurse|(?<![\w-])(rm|del|rd|rmdir)\b[^|;]*(\s/s\b|\s-r\b|\s-rf\b|\s-fr\b|\s-recurse\b)'
    r'|\brmdir\s+/s|\brd\s+/s|format-volume|\bformat\s+[a-z]:|shutil\.rmtree|os\.removedirs|clear-disk', re.I)
PROTECTED_ROOT = re.compile(
    r'(?<![\w\\/])[A-Za-z]:\\?(?=["\s]|$)'                                          # a drive root alone:  C:  or  C:\
    r'|[A-Za-z]:\\(windows|winnt|program files( \(x86\))?|programdata|users)\\?(?=["\s]|$)'   # a top-level system folder
    r'|%systemdrive%|%systemroot%|%windir%|%programfiles(\(x86\))?%|%programdata%|%userprofile%(?![\\\w])'
    r'|\$env:systemdrive|\$env:systemroot|\$env:windir|\$env:programfiles|\$env:programdata|\$env:userprofile(?![\w])', re.I)


def catastrophic_delete(act, text):
    """'' if fine; otherwise why a recursive/forced delete must be refused outright (it could wipe a drive or Windows)."""
    if act not in ('shell', 'python') or not DANGEROUS_DELETE.search(text): return ''
    if re.search(r'\\+"', text):
        return ('a quoted path ends in a backslash right before the quote, which Windows can read as the drive root -- '
                'this delete could wipe far more than the folder. Write the path without the trailing backslash.')
    if PROTECTED_ROOT.search(text):
        return ('its target looks like a whole drive or a system folder (a drive root, Windows, Program Files, '
                'ProgramData or Users) -- deleting there can wreck the machine. Name the exact subfolder instead.')
    return ''


def cmd_stem(text):
    """The leading tool of a shell/python step, lowercased, so 'expand x.cab d', 'expand -f x.cab' and 'expand -f:x'
    all read as 'expand' -- for spotting the same thing retried with only its arguments changed."""
    m = re.match(r'\s*[&.]?\s*[\'"]?([A-Za-z0-9_.:\\/-]+)', text or '')
    if not m: return ''
    tok = m.group(1).lower().replace('\\', '/')
    return (os.path.basename(tok).split('.')[0] or tok).strip()


_TIDY_INVISIBLE = {'\u00a0': ' ', '\u200b': '', '\u200c': '', '\u200d': '', '\ufeff': ''}
_TIDY_QUOTES = {'\u2018': "'", '\u2019': "'", '\u201c': '"', '\u201d': '"', '\u2013': '-', '\u2014': '-'}


def tidy_cmd(s):
    """Fix what a copy-paste or a model slips into a shell line: curly quotes (which PowerShell and cmd reject, and
    which can also break path quoting) become straight, and zero-width / non-breaking characters are stripped."""
    for a, b in {**_TIDY_INVISIBLE, **_TIDY_QUOTES}.items(): s = s.replace(a, b)
    return s


def tidy_code(s):
    """Strip only the invisible characters from code: a zero-width or non-breaking space breaks Python too, but its
    quotes and dashes may be real string content, so leave those alone."""
    for a, b in _TIDY_INVISIBLE.items(): s = s.replace(a, b)
    return s


def held_paths(act, text, path=''):
    """The file paths a refused step would have changed, lower-case, so a later step can't reach them another way."""
    found = {path.lower()} if path else set()
    if act in ('shell', 'python'): found |= {m.group(0).lower() for m in WIN_PATH.finditer(text.replace('\\\\', '\\'))}
    return {f for f in found if len(f) > 6}


def cant_undo(kind, text):
    rules = CANT_UNDO_PS if kind == 'shell' else CANT_UNDO_PY
    for rx, why in rules:
        if re.search(rx, text, re.I): return why
    return ''


# ---- running commands, scripts, tasks -----------------------------------------------------------------------------
PS_PREFIX = ("$ProgressPreference='SilentlyContinue'; $ErrorActionPreference='Continue'; try { [Console]::OutputEncoding=[Text.Encoding]::UTF8 } catch {}\n"
             "$__e = $Error.Count; $global:LASTEXITCODE = 0\n"
             # "python" in a command means the kit's Python (it has openpyxl, python-docx, pypdf...), not whatever is on PATH
             "if ($env:OCC_PY) { function python { & $env:OCC_PY @args }; function py { & $env:OCC_PY @args } }\n"
             "try { & {\n")
PS_SUFFIX = ("\n} 2>&1 | ForEach-Object { if ($_ -is [System.Management.Automation.ErrorRecord] -and $_.FullyQualifiedErrorId -like 'NativeCommandError*') "
             "{ $_.Exception.Message } else { $_ } } | Out-String -Stream -Width 220 } catch { \"ERROR: $($_.Exception.Message)\"; exit 1 }\n"
             # a program's own messages on stderr (uv, git, 7z...) are not failures: its exit code decides
             "if ($LASTEXITCODE) { exit $LASTEXITCODE }\n"
             "if (@($Error | Select-Object -First ($Error.Count - $__e) | Where-Object { $_.FullyQualifiedErrorId -notlike 'NativeCommandError*' }).Count) { exit 1 }")


def powershell_exe():
    if WIN: return os.path.join(os.environ.get('SystemRoot', r'C:\Windows'), r'System32\WindowsPowerShell\v1.0\powershell.exe')
    return 'pwsh'


# How long one shell or Python step may run. 15 minutes by default; long downloads or builds can set OCC_STEP_SECS
# (for example 3600) before starting the agent.
STEP_SECS = max(60, int(os.environ.get('OCC_STEP_SECS') or 900))


def restart_pending():
    """Why Windows is waiting to restart (Windows Update, servicing, files to replace), or '' if it isn't."""
    if not WIN: return ''
    import winreg
    why = []
    for sub, name in ((r'SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired', 'Windows Update'),
                      (r'SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending', 'Windows servicing')):
        try: winreg.CloseKey(winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, sub)); why.append(name)
        except OSError: pass
    try:
        with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, r'SYSTEM\CurrentControlSet\Control\Session Manager') as k:
            if winreg.QueryValueEx(k, 'PendingFileRenameOperations')[0]: why.append('files to replace at restart')
    except OSError: pass
    return ', '.join(why)


def run_process(argv, io, cwd, timeout=None, label=''):
    """Run, stream the output into the log every second or so, stop on Stop. -> (exit code, full output)."""
    timeout = timeout or STEP_SECS
    flags = 0x08000000 if WIN else 0                       # CREATE_NO_WINDOW: no console windows flashing up
    p = subprocess.Popen(argv, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                         creationflags=flags)
    lines, sent = [], 0
    def reader():
        for raw in iter(p.stdout.readline, b''):
            lines.append(raw.decode('utf-8', errors='replace').rstrip('\r\n'))
    th = threading.Thread(target=reader, daemon=True); th.start()
    t0, last = time.time(), time.time()
    while p.poll() is None:
        time.sleep(0.25)
        if io.stopped() or time.time() - t0 > timeout:
            if WIN: subprocess.run(['taskkill', '/T', '/F', '/PID', str(p.pid)], capture_output=True, creationflags=flags)   # and what it started
            else: p.kill()
            th.join(2)
            lines.append('(stopped by you)' if io.stopped() else f'(stopped: took longer than {timeout}s; a longer step needs OCC_STEP_SECS set before the run)')
            break
        if len(lines) > sent and time.time() - last > 1.2:
            io.emit('output', '\n'.join(lines[sent:])[-4000:], live=True); sent = len(lines); last = time.time()
    th.join(5)
    code = p.returncode if p.returncode is not None else -1
    if len(lines) > sent: io.emit('output', '\n'.join(lines[sent:])[-4000:], live=True)
    return code, '\n'.join(lines)


def stream_process(argv, io, cwd, on_line, timeout=3600):
    """Run and hand each output line to on_line as it comes; on Stop, write <run>/stop (the program stops itself), then end it."""
    flags = 0x08000000 if WIN else 0
    p = subprocess.Popen(argv, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, creationflags=flags)
    q = queue.Queue()
    def reader():
        for raw in iter(p.stdout.readline, b''): q.put(raw.decode('utf-8', errors='replace').rstrip('\r\n'))
        q.put(None)
    threading.Thread(target=reader, daemon=True).start()
    t0, asked = time.time(), 0
    while True:
        try: line = q.get(timeout=0.25)
        except queue.Empty: line = ''
        if line is None: break
        if line: on_line(line)
        if (io.stopped() or time.time() - t0 > timeout) and not asked:
            asked = time.time()
            try:
                with open(os.path.join(io.dir, 'stop'), 'w') as f: f.write('stop')
            except Exception: pass
        if asked and time.time() - asked > 5 and p.poll() is None:
            if WIN: subprocess.run(['taskkill', '/T', '/F', '/PID', str(p.pid)], capture_output=True, creationflags=flags)
            else: p.kill()
    p.wait(10)
    return p.returncode if p.returncode is not None else -1


def run_shell(cmd, io, work, step=0):
    # The command goes into a plain, readable script file in this run's folder (stepNN.ps1) and runs with -File, the
    # same way as run_python. Deliberately NOT -EncodedCommand: base64-encoded PowerShell is what malware uses, so
    # antivirus and IT monitoring flag it, and nobody can read afterwards what ran. The file stays as the record.
    f = os.path.join(work, f'step{step:02d}.ps1')
    with open(f, 'w', encoding='utf-8-sig') as h: h.write(PS_PREFIX + tidy_cmd(cmd) + PS_SUFFIX)   # BOM: Windows PowerShell 5.1 reads UTF-8
    return run_process([powershell_exe(), '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', f], io, work)


def run_python(code, io, work, step):
    f = os.path.join(work, f'step{step:02d}.py')
    with open(f, 'w', encoding='utf-8') as h: h.write(tidy_code(code))
    return run_process([sys.executable, '-X', 'utf8', f], io, work)


JUNK = re.compile(r'^[\W_]*$')        # "), {" and the like: what a small model sometimes emits for an empty value

def clean_params(task, given):
    """A task's settings from the model, checked against the task's own patterns before running it (seen 2026-12-09:
    "), {" for max_price ended a Marketplace search). Junk in an optional setting becomes blank; a bad required one, or
    a value that doesn't fit, goes back to the model. Returns (params, '') or ({}, message)."""
    spec = {p['name']: p for p in task.get('params') or []}
    params, bad = {}, []
    for x in given or []:
        if not isinstance(x, dict) or not x.get('name'): continue
        name, value = str(x['name']).strip(), str(x.get('value', '')).strip()
        if spec and name not in spec: continue                  # a setting the task doesn't have
        p = spec.get(name, {})
        if JUNK.match(value): value = ''
        pat = p.get('pattern') or ''
        if value and pat:
            try: fits = re.fullmatch(pat.strip('^$'), value) is not None
            except re.error: fits = True
            if not fits:
                if p.get('required'): bad.append(f'{name} = "{value}" does not fit: {p.get("description", "")} (pattern {pat})')
                else: value = ''
        params[name] = value
    for name, p in spec.items():
        if p.get('required') and not p.get('default') and not params.get(name):
            bad.append(f'{name} is needed: {p.get("description", "")}')
    if bad: return {}, 'NOT run: ' + '; '.join(bad) + '. Leave optional settings out rather than guessing.'
    return params, ''


def run_task(task, params, io, work):
    vals = os.path.join(work, f'values-{task["id"]}.json')
    with open(vals, 'w', encoding='utf-8') as h: json.dump(params, h)
    return run_process([powershell_exe(), '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File',
                        os.path.join(OA, 'ask.ps1'), '-Journey', task['id'], '-Values', vals, '-Approve', 'none'], io, work, timeout=3600)


# ---- the agent ------------------------------------------------------------------------------------------------------
class Agent:
    def __init__(self, a, model, io, run_dir):
        self.a, self.m, self.io, self.dir = a, model, io, run_dir
        self.t_start = time.time()           # result files the request names must be written after this
        self.work = os.path.join(run_dir, 'work'); os.makedirs(self.work, exist_ok=True)
        self.log = []                      # what happened, for the prompt: {'n', 'do', 'result'}
        self.qa, self.steps, self.notes_added = [], [], []
        self.allowed = set(); self.max_risk = 'none'
        self.held, self.unanswered = set(), 0          # paths a refused or unanswered step would have changed
        self.els, self.last_png, self.look_n = [], None, 0
        self.hands = None; self.errlog = None
        # Screen control needs Windows and hands.ps1; OCC_NO_SCREEN=1 switches it off. Without it the model is never
        # offered the screen actions (seen 2026-12-21: a run spent its first 8 minutes on open_app it couldn't use).
        self.no_screen = not (WIN and os.path.exists(os.path.join(OA, 'hands.ps1'))) or os.environ.get('OCC_NO_SCREEN') == '1'
        self.citrix = citrix_settings()
        self.macro = None; self.macro_note = ''
        if getattr(a, 'macro', ''):
            with open(os.path.join(a.macro, 'journey.json'), encoding='utf-8-sig') as f: self.macro_j = json.load(f)
            with open(os.path.join(a.macro, 'macro.json'), encoding='utf-8-sig') as f: self.macro = json.load(f)
        self.tasks = []
        self.wrote = set()          # files this run created: rewriting them is not overwriting someone's file
        self.seen = []              # what the tools returned in this run
        self.pressed = set()        # (window, button) of send/pay/submit buttons already pressed: never twice
        self.clicked = {}           # (window, control name) -> steps it was clicked at: catches going round in circles
        self.nameless = {}          # window -> steps that clicked a control with no name there (a guess each time)
        self.urls, self.opened, self.short_refused = [], set(), 0   # page addresses seen; links clicked; early finishes turned back
        self.looked_up = False      # did it look anything up online (then every price it passes on must be one it read)
        self._stuck, self._last_sig, self._last_url = 0, None, ''    # no-progress detector (ask for help instead of thrashing)
        self._fail_stem, self._fail_n = None, 0                      # same command tool failing with only its arguments changed
        self.unchecked, self.check_asked = {}, False   # files written with write_file/append_file and not opened since (lower-case path -> path)
        if a.tasks:
            try:
                with open(a.tasks, encoding='utf-8-sig') as f: self.tasks = json.load(f)
            except Exception as e: io.emit('fail', f"Couldn't read the task list: {e}")
        self.learned = None
        if a.learned:
            with open(os.path.join(a.learned, 'journey.json'), encoding='utf-8-sig') as f: self.learned = json.load(f).get('learned') or {}
            self.allowed |= set(self.learned.get('approved') or [])
        # A playbook: a shipped one (--playbook), or the one saved with a learned task when it has no settings to fill in.
        self.playbook = load_playbook(getattr(a, 'playbook', '') or '') or (load_playbook(a.learned) if a.learned and not
                                                                          (self.learned or {}).get('has_params') else None)
        self.similar = [] if self.learned else similar_learned(a.task)
        self.before = None
        if a.after:
            try:
                with open(os.path.join(a.after, 'state.json'), encoding='utf-8') as f: self.before = json.load(f)
            except Exception: pass
        try:
            with open(os.path.join(HERE, 'soul.md'), encoding='utf-8-sig') as f: self.soul = f.read().strip()
        except Exception:
            self.soul = 'You operate this Windows PC for the person and finish what they ask, one careful step at a time.'

    # -- the prompt
    def remote_front(self):
        """Is copy and paste likely blocked right now: Citrix mode on, or (auto) a Citrix or remote window in front."""
        cx = getattr(self, 'citrix', None) or {'mode': 'off'}
        if cx['mode'] == 'off': return False
        if cx['mode'] == 'on': return True
        return bool(REMOTE.search(f'{getattr(self, "front_title", "") or ""} {getattr(self, "front_app", "") or ""}'))

    def clipboard_refused(self, act, text):
        """The step uses the clipboard with a Citrix or remote window: refused, with the shared folder to use instead."""
        if not self.remote_front(): return ''
        if not ((act == 'key' and CLIP_KEYS.match(text or '')) or (act in ('shell', 'python') and CLIP_CMD.search(text or ''))): return ''
        cx = self.citrix
        self.io.emit('fail', 'refused: copy and paste with a Citrix or remote window (often blocked)')
        if cx.get('shared'):
            return (f'NOT done: copy and paste is blocked or unreliable with this Citrix or remote window. Move it through the shared '
                    f'folder instead: write_file to {cx["shared"]}\\<name> here and open {cx["inside"]}\\<name> inside the session '
                    f'(or the other way round: save it inside to {cx["inside"]}\\<name>, then read {cx["shared"]}\\<name> here). '
                    'Short text can simply be typed.')
        return ('NOT done: copy and paste is blocked or unreliable with this Citrix or remote window, and no shared folder is set. '
                'Type short text instead; for longer text or a file, ask_user (a shared folder can be chosen under Settings > '
                'Citrix and remote desktops).')

    def decide_schema(self):
        """DECIDE, without the screen actions where screen control isn't available (the model can't even pick them)."""
        if not getattr(self, 'no_screen', False): return DECIDE
        d = json.loads(json.dumps(DECIDE))
        d['properties']['action']['enum'] = [x for x in ACTION_NAMES if x not in SCREEN_ACTIONS]
        return d

    def system(self):
        cat = ''
        if self.tasks:
            rows = []
            for t in self.tasks:
                ps = ', '.join(f'{p["name"]}{"*" if p.get("required") and not p.get("default") else ""}' for p in t.get('params') or [])
                rows.append(f'  {t["id"]}: {t.get("summary") or t.get("title")}' + (f'  [{ps}]' if ps else '') +
                            ('  (cannot be undone)' if t.get('risk') == 'irreversible' else ''))
            cat = '\n# Ready-made tasks (use_task; * = needed)\n' + '\n'.join(rows)
        plat = 'Windows' if WIN else sys.platform
        apps = getattr(self, 'portable', None)
        if apps is None: apps = self.portable = portable_apps()
        if apps:
            cat += ('\n\n# Portable apps on this drive (start one with shell: Start-Process -FilePath \'<path>\'; never search the web for these)\n'
                    + '\n'.join(f'  {x["name"]} ({x["category"]}): {x["exe"]}' for x in apps[:40]))
        cx = getattr(self, 'citrix', None) or {'mode': 'off'}
        if cx['mode'] != 'off':
            here, there = cx.get('shared'), cx.get('inside')
            cat += ('\n\n# Citrix and remote desktops' + (' (this computer works through one)' if cx['mode'] == 'on' else '') +
                    '\n  Copy and paste is often blocked between this PC and a Citrix or remote-desktop window, so never use the '
                    'clipboard with one (no ctrl+c, ctrl+v, ctrl+x, Set-Clipboard, Get-Clipboard or clip). Short text: type it. ' +
                    (f'Longer text or files go through the shared folder: write_file to {here}\\<name> here, then inside the '
                     f'session open {there}\\<name>. To bring something out, save it inside the session to {there}\\<name>, '
                     f'then read {here}\\<name> here.' if here else
                     'For longer text or files there is no shared folder yet: ask_user, and say it can be chosen under '
                     'Settings > Citrix and remote desktops.'))
        if getattr(self, 'no_screen', False):
            cat += ('\n\n# No screen control on this computer\n  look, click, double_click, right_click, type, key, scroll, open_app, '
                    'switch_to, sign_in and check_photos are not available here. Use commands, scripts and the ready-made tasks.')
        return f'{self.soul}\n\n{ACTIONS}\n{cat}\n\n# This computer\n  {plat}, user {os.environ.get("USERNAME") or os.environ.get("USER", "?")}, ' \
               f'{now()}, work folder {self.work}'

    def prompt(self):
        parts = [f'REQUEST: {self.a.task}']
        if re.search(r"\b(price|prices|cheap|cheapest|deal|deals|buy|shop|shopping|cost|how much|where.{0,10}buy)\b", self.a.task or "", re.I):
            parts.append("COMPARING PRICES: search the open web / shopping results across well-known retailers first "
                         "(Amazon, Walmart, Best Buy, Target, Home Depot, Lowe's, Tractor Supply, eBay, or the maker's own site); "
                         "use Facebook Marketplace only if they asked for used or local listings. Name the retailer next to each price. "
                         "Be skeptical of unfamiliar price-comparison or aggregator sites you do not recognise - they can be stale or scams, "
                         "so never label one verified. If the lowest price is from an unknown site or looks too good, flag it unverified - check the seller, "
                         "and recommend the best price from a retailer you recognise.")
        if self.before:
            parts.append(f'EARLIER IN THIS CONVERSATION: they asked "{self.before.get("task", "")}" and you answered: '
                         f'{str(self.before.get("answer", ""))[:1500]}')
        if self.learned:
            parts.append('YOU HAVE DONE THIS BEFORE. What worked (follow it unless things look different):\n' +
                         '\n'.join(f'  {i}. {s}' for i, s in enumerate(self.learned.get('recipe') or [], 1)) +
                         ''.join(f'\n  Last time they answered (may not apply; today\'s request wins): {q["q"]} -> {q["a"]}'
                                 for q in self.learned.get('answers') or []))
        for j in self.similar:
            parts.append(f'SOMETHING SIMILAR YOU DID BEFORE ("{j.get("title")}", from: "{j["learned"].get("request", "")}"). What worked:\n' +
                         '\n'.join(f'  {i}. {s}' for i, s in enumerate(j['learned'].get('recipe') or [], 1)))
        if self.macro and self.macro_note:
            j = self.macro_j
            parts.append(f'A RECORDED TASK WAS REPLAYING: "{j.get("title")}". {j.get("description", "")}\n' +
                         (('CAVEATS (from the person who recorded it):\n' + '\n'.join(f'  - {c}' for c in j.get('caveats') or []) + '\n') if j.get('caveats') else '') +
                         f'{self.macro_note}\nFinish the job from the step it stopped at: look at the screen, do that step your own way, then '
                         'the steps after it (use the same values). Say done when the whole task is finished.')
        if getattr(self, 'logins', None):
            parts.append('SAVED SIGN-INS (fill them in with sign_in; never type a password yourself):\n' + '\n'.join(
                f'  {l["name"]}: for {", ".join(l.get("where") or [])}' + (f' (user {l["user"]})' if l.get('user') else '') for l in self.logins))
        notes = load_notes(self.a.task)
        if notes: parts.append('NOTES FROM EARLIER RUNS:\n' + '\n'.join(f'  - {n}' for n in notes))
        if self.log:
            lines, recent = [], self.log[-14:]
            for i, e in enumerate(recent):
                r = e['result']
                keep = 5000 if i >= len(recent) - 2 else 700
                if e.get('screen') and e['screen'] != self.look_n: r = re.sub(r'SCREEN NOW:.*', '(screen list replaced by a newer look)', r, flags=re.S)
                kept = SAVED_OUT.search(r) if len(r) > keep else None      # where the whole output is, even once cut short
                lines.append(f'{e["n"]}. {e["do"]}\n   -> {r[:keep]}' + (' ...(cut)' if len(r) > keep else '') +
                             (f' (whole output: {kept.group(1)})' if kept and kept.group(1) not in r[:keep] else ''))
            if len(self.log) > 14: parts.append(self.checkpoint(self.log[:-14]))
            parts.append('WHAT YOU HAVE DONE' + (' LATELY' if len(self.log) > 14 else '') + ':\n' + '\n'.join(lines))
        else:
            parts.append('Nothing done yet.')
        parts.append('Your next single action?')
        return '\n\n'.join(parts)

    def checkpoint(self, older, keep=30):
        """The steps that no longer fit in the prompt, kept as a short record instead of dropped: what the person said
        (always, word for word: a correction made at step 3 still counts at step 40), the files this run wrote, and
        one line per earlier step. Built from the log itself, with no model call, so it can't make anything up."""
        out = ['WHERE THINGS STAND (the steps before the last 14, in short):']
        said = [q for q in self.qa if str(q.get('a', '')).strip()]
        if said:
            out.append('  What the person told you (still counts):')
            out += [f'    - {"(they added) " if q.get("q") == "(correction)" else str(q.get("q"))[:100] + " -> "}{str(q["a"])[:240]}'
                    for q in said[-12:]]
        files = []
        for st in self.steps:
            f = st.get('path')
            if st.get('action') in ('write_file', 'append_file') and f and f not in files: files.append(f)
        if files: out.append('  Files this run wrote: ' + '; '.join(files[-10:]))
        rows = []
        for e in older:
            if e.get('do') == 'THE PERSON SAYS': continue           # listed above, in full
            r = str(e.get('result') or '').strip()
            rl = [l.strip() for l in r.splitlines() if l.strip()]
            first = 'screen looked at' if r.startswith('SCREEN NOW') else (rl[0] if rl else '')
            if re.fullmatch(r'exit -?\d+', first) and len(rl) > 1: first += ': ' + rl[1]   # "exit 0" alone says little
            rows.append(f'    {e.get("n")}. {str(e.get("do"))[:100]} -> {first[:120]}')
        if len(rows) > keep: rows = [f'    ({len(rows) - keep} steps before these)'] + rows[-keep:]
        if rows: out.append('  Earlier steps:\n' + '\n'.join(rows))
        return '\n'.join(out)

    async def check_placement(self):
        """After the first answer: ask Ollama where the model really runs. On the processor, though a graphics card was
        expected (a card pulled, a driver gone), say so, and switch to a small installed model for the rest of the run
        when this one is big. Once a run."""
        self.placed = True
        if isinstance(self.m, NoModel) or not getattr(self.m, 'url', ''): return
        try: where = placement(await asyncio.to_thread(_http, self.m.url + '/api/ps', None, 10), self.m.name)
        except Exception: return
        self.where = where
        if where != 'cpu' or getattr(self.m, 'gpu', 0) < 2: return     # expected (the start said so) or on a card
        rate = self.m.last.get('tok_s')
        if not small_model(self.m.name, getattr(self.m, 'sizes', {})):
            alt = next((c for c in CPU_PREFER if c in self.m.installed or c + ':latest' in self.m.installed), None)
            if alt:
                try: new = Model(self.m.url, alt, min(self.m.ctx, 8192), gpu=0, quiet=True)
                except SystemExit: new = None
                if new:
                    self.io.emit('note', f'{self.m.name} is running on the processor, not a graphics card'
                                 + (f' ({rate} tokens/s)' if rate else '') + f', so each step is slow. Switching to {alt} for the rest of this run.')
                    self.m = new; return
        self.io.emit('note', f'{self.m.name} is running on the processor, not a graphics card' + (f' ({rate} tokens/s)' if rate else '')
                     + ', so each step takes longer.')

    def fallback(self):
        """Another installed model to try when this one keeps failing: the planner's model first, then the preferred list."""
        tried = getattr(self, 'tried', set()); tried.add(self.m.name); self.tried = tried
        cpu = getattr(self.m, 'gpu', 2) < 2
        order = (CPU_PREFER + [os.environ.get('FK_MODEL', '')] + PREFER if cpu else [os.environ.get('FK_MODEL', '')] + PREFER + ['lfm3:1.7b']) + self.m.installed
        for name in order:
            if name and name not in tried and (name in self.m.installed or name + ':latest' in self.m.installed):
                try:
                    alt = Model(self.m.url, name, self.m.ctx, gpu=getattr(self.m, 'gpu', None), quiet=True); tried.add(name); return alt
                except SystemExit:
                    continue
        return None

    # -- the screen
    async def ensure_hands(self):
        if self.hands: return
        self.errlog = open(os.path.join(self.dir, 'hands.log'), 'a', encoding='utf-8')
        h = Hands(self.errlog)
        try: await asyncio.to_thread(h.start)
        except Exception:
            h.close(); raise
        self.hands = h
        try: self.logins = (await asyncio.to_thread(h.call, 'logins', 30) or {}).get('logins') or []   # names and places, no passwords
        except Exception: self.logins = []
        if WIN: await asyncio.to_thread(self.pointer_check); self.restart_check()

    def restart_check(self):
        """Windows waiting to restart (updates): say so at the start, since a restart stops this run (and nothing of
        OCC runs again until someone signs in). Same keys as openadapt/status.ps1; reading them needs no admin."""
        why = restart_pending()
        if why: self.io.emit('note', f'Windows is waiting to restart ({why}). If it restarts now, this run stops and is marked '
                                     'interrupted; it can be run again after signing in.')

    def pointer_check(self):
        # Mouse trails put ghost pointers in every screenshot; the model then reads the screen wrong. Turn them off.
        try:
            r = subprocess.run(['powershell', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File',
                                os.path.join(os.environ['OCC_KIT'], 'tools', 'pointer-check.ps1'), '-Fix', '-Json'],
                               capture_output=True, text=True, timeout=30, creationflags=0x08000000)   # no console window
            j = json.loads((r.stdout or '').strip().splitlines()[-1])
            if j.get('changed'): self.io.emit('note', j.get('message', 'Mouse trails were turned off.'))
        except Exception as e:
            self.io.emit('note', f'Could not check mouse trails ({e}); if they are on, screen reading may misplace the pointer.')

    async def hcall(self, cmd, timeout=60, **args):
        try: await self.ensure_hands()
        except Exception:
            self.no_screen = True                     # it won't start: stop offering the screen for the rest of the run
            raise
        return await asyncio.to_thread(self.hands.call, cmd, timeout, **args)

    async def look(self, read=False):
        self.look_n += 1
        shot = f'look{self.look_n:02d}.jpg'
        shot_path = os.path.join(self.dir, shot)
        r = await self.hcall('look', 120, read=bool(read), shot=shot_path, marks=bool(self.m.vision))
        win = r.get('window') or {}

        def _build(resp, w):
            out = []
            for e in resp.get('elements') or []:
                meta = ' '.join(x for x in ('password field' if e.get('password') else '', 'greyed out' if e.get('enabled') is False else '',
                                            'read off the screen' if e.get('type') == 'ScreenText' else '') if x)
                out.append({'x': int(e['x'] + e['w'] / 2), 'y': int(e['y'] + e['h'] / 2), 'ctrl': e.get('type', ''), 'name': e.get('name') or '',
                            'window': (w.get('title') or ''), 'group': '', 'meta': meta})
            return out

        els = _build(r, win)
        # Vision fallback: UIA saw almost nothing on a page/desktop where that means the content is invisible to it.
        # Read the screen with OCR automatically (what the model used to have to ask for by hand), so the Amtrak class
        # of custom web widget is actionable without a hand-made skill per site.
        self.vision_read = False
        if self._needs_vision(read, len(els), win):
            r2 = await self.hcall('look', 120, read=True, shot=shot_path, marks=bool(self.m.vision))
            els2 = _build(r2, r2.get('window') or win)
            if len(els2) > len(els):                    # the OCR pass found more to act on: use it
                r, win, els, self.vision_read = r2, (r2.get('window') or win), els2, True
        self.els = els
        if (win.get('process') or '').lower() in BROWSERS:
            self.looked_up = True                              # reading a web page: prices and links must be ones it saw
            try:
                site = await self.hcall('browser_site', 20)
                u = (site.get('url') or '').strip()
                if u: self.front_url = u
                if u and u not in self.urls: self.urls.append(u)
                if u and getattr(self, 'pending_link', None):           # the page the link just clicked opened
                    self.name_page = getattr(self, 'name_page', {}); self.name_page[self.pending_link] = self.link_key(u)
                    self.pending_link = None
                if u:                                          # prices shown on this page, so a result row that links
                    pp = getattr(self, 'page_prices', {}); self.page_prices = pp   # to it may carry them (unread_prices)
                    pp.setdefault(self.link_key(u), set()).update(
                        self.price_key(m) for e in els for m in self.PRICE.finditer(e['name']))
            except Exception: pass
        # How many menu items this window shows when no menu is dropped down (the fewest seen): more than that = a menu is open.
        title, menus = win.get('title', ''), sum(1 for e in els if e['ctrl'] == 'MenuItem')
        base = getattr(self, 'menu_base', {}); self.menu_base = base
        base[title] = min(base.get(title, menus), menus)
        self.menu_open, self.front_title = menus > base[title], title
        self.front_app = win.get('process', '')
        if getattr(self, 'owning', False): self.own_titles = getattr(self, 'own_titles', set()) | {title}
        try:
            with open(os.path.join(self.dir, shot), 'rb') as f: self.last_png = f.read()
        except Exception: self.last_png, shot = None, ''
        note = r.get('note') or ''
        if self.vision_read:
            note = (note + '; ' if note else '') + 'read with OCR (the app showed little to UI Automation)'
        self.io.emit('look', f'{len(els)} things in "{win.get("title", "?")[:60]}"' + (f' ({note})' if note else ''), image=shot)
        rows = [f'[{i}] {e["ctrl"]} "{e["name"][:80]}"' + (f'  [{e["meta"]}]' if e['meta'] else '') for i, e in enumerate(els, 1)]
        others = [t for t in r.get('windows') or [] if t and t != win.get('title')]
        hint = ''
        if REMOTE.search(f'{win.get("title", "")} {win.get("process", "")}') and not read:
            hint = '\n(this is a remote or virtual desktop: its insides are a picture. Use look with text "read" to get its text.)'
        if win.get('admin'):
            hint += ('\n(this window runs as administrator: Windows blocks OCC\'s clicks and keys in it. Don\'t keep trying. '
                     'Tell the person: close it and start it normally, or run this task in admin mode (tools\\admin-task.bat).)')
        return (f'SCREEN NOW:\nfront window: "{win.get("title", "")}" ({win.get("process", "")})\n'
                f'other open windows: {"; ".join(others[:25])[:900] or "(none)"}{hint}\n' +
                ('\n'.join(rows) if rows else '(nothing listed: try look with text "read", or keys)'))

    async def settle(self, longer=False):
        """Go on as soon as the screen has changed and stopped changing, instead of fixed pauses."""
        try: await self.hcall('settle', 20, max=8.0 if longer else 3.0, quiet=2.5 if longer else 0.8)
        except Exception: await asyncio.sleep(1.0)

    # -- recorded tasks
    async def replay(self, macro_dir, params, start=1):
        """Run a recorded macro with hands.ps1 -RunMacro; every step shows in the log. -> (exit code, failed step, error)."""
        ps = os.path.join(self.work, 'macro-params.json')
        with open(ps, 'w', encoding='utf-8') as f: json.dump(params or {}, f)
        stop = os.path.join(self.dir, 'stop')
        cmd = json.loads(os.environ['OCC_HANDS']) if os.environ.get('OCC_HANDS') else \
              [powershell_exe(), '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', os.path.join(OA, 'hands.ps1')]
        cmd = cmd[:-1] if cmd[-1] == '-Serve' else cmd
        argv = cmd + ['-RunMacro', os.path.join(macro_dir, 'macro.json'), '-Params', ps, '-From', str(start), '-StopFile', stop]
        failed, err, code = 0, '', 0
        def on_line(line):
            nonlocal failed, err
            try: e = json.loads(line)
            except Exception: return
            st = e.get('status')
            if st in ('ok', 'healed'):
                self.io.emit('ok', f'step {e.get("step")}: {e.get("did", "")}' + (f' (found by {e["how"]})' if st == 'healed' else ''))
            elif st == 'fail':
                failed, err = int(e.get('step') or 0), e.get('error', '')
                self.io.emit('fail', f'step {failed} stopped: {err}')
            elif st == 'needs_you':
                failed, err = int(e.get('step') or 0), e.get('did', '')
            elif st == 'saved':
                self.io.emit('ok', e.get('did', ''))
        code = await asyncio.to_thread(stream_process, argv, self.io, self.work, on_line)
        return code, failed, err

    # -- asking
    def always_ask(self, act, text):
        """A reason this step must wait for a yes no matter the mode or any blanket approval ('' = it needn't). A
        restart, shutdown or sign-out closes everyone's open work on the computer, so it is never auto-approved: the
        person has to say yes each time (or do it themselves). This is also why the agent can't quietly 'restart' and
        then claim it did -- the real command stops here for a yes."""
        if act in ('shell', 'python') and KICKS_EVERYONE.search(text):
            return "it restarts, shuts down or signs out the computer, which closes everyone else's open work too"
        return ''

    def approve(self, what, why, key, hard=False):
        # hard = never auto-approved: a blanket "Always" or auto mode does not skip it, and it is not offered "Always".
        if not hard and (key in self.allowed or self.a.approve == 'never'): return 'yes', ''
        choices = ['Yes, do it', 'No'] if hard else ['Yes, do it', 'No', 'Always, in this run']
        ans = self.io.ask('approve', what, choices, why=why)
        if ans is None: return 'no', 'nobody answered'
        low = ans.lower()
        if low in ('', 'y', 'yes', 'yes, do it'): return 'yes', ''
        if not hard and low in ('a', 'always', 'always, in this run'): self.allowed.add(key); return 'yes', ''
        if low in ('n', 'no'): return 'no', 'the person said no'
        return 'instead', ans

    def needs_ok(self, act, text, risk, el, task, path=''):
        """Why this step must wait for a yes ('' = it can just run). Decided here, not by the model."""
        if self.a.approve == 'never': return ''
        # "Do whatever is necessary" (--repair-ok): contained, reversible device/driver/service/adapter repair runs
        # without a prompt. Restart (always_ask, handled before this) and the dangerous set (delete data, format,
        # send, pay, security, accounts, install/remove apps) still wait for a yes.
        if getattr(self.a, 'repair_ok', False) and act in ('shell', 'python') and CONTAINED_REPAIR.search(text) \
                and not KICKS_EVERYONE.search(text) and not STILL_ASK_IN_REPAIR.search(text):
            return ''
        changes = self.a.approve == 'changes'
        win = str((el or {}).get('window', '') or getattr(self, 'front_title', ''))
        if act in ('click', 'double_click', 'key', 'type') and re.search(r'confirm save|replace|overwrite', win, re.I):
            return f'"{win[:40]}" is asking to replace a file that already exists'
        if risk == 'cannot_undo' and act in ('click', 'double_click') and el \
                and re.fullmatch(r'\s*(save|save as|save as\.\.\.|ok|open|cancel)\s*', el.get('name', ''), re.I):
            risk = 'changes_something'                         # saving a document is undoable; replacing one is asked above
        if risk == 'cannot_undo' and act == 'shell' and re.fullmatch(
                r'\s*(new-item\s+(-itemtype\s+directory\s+|-path\s+\S+\s+|-force\s+)*(-path\s+)?\S+(\s+-itemtype\s+directory)?(\s+-force)?'
                r'|(mkdir|md)\s+\S+)\s*(\|\s*out-null)?\s*', text.replace('"', '').replace("'", ''), re.I) \
                and re.search(r'directory|mkdir|\bmd\b', text, re.I):
            risk = 'changes_something'                         # making a folder loses nothing
        if risk == 'cannot_undo': return 'the agent says this cannot be undone'
        if act in ('shell', 'python'):
            why = cant_undo(act, text)
            if why == 'it can overwrite a file':
                # Writing a brand-new file loses nothing. Only when every file it names is spelled out and none exists yet.
                named = held_paths(act, text)
                there = [f for f in named if os.path.isfile(f) and os.path.abspath(f).lower() not in self.wrote]   # its own files are its to redo
                if named and not there:
                    rules = CANT_UNDO_PS if act == 'shell' else CANT_UNDO_PY      # anything else in it still counts
                    why = next((w for rx, w in rules if w != 'it can overwrite a file' and re.search(rx, text, re.I)), '')
                elif there:                                    # say which file, so the agent can check whether it is already done
                    why = f'it overwrites {there[0]}, which already exists'
            if why: return why
            if changes and not (act == 'shell' and read_only(text)): return 'it may change something'
        if act == 'use_task' and task and (task.get('risk') == 'irreversible' or (changes and task.get('risk') != 'read')):
            return f'"{task.get("title", task["id"])}" ' + ('cannot be undone' if task.get('risk') == 'irreversible' else 'changes something')
        if act == 'append_file':
            p = self.path(path)
            if os.path.exists(p) and not os.path.abspath(p).startswith(os.path.abspath(self.work)) \
                    and os.path.abspath(p).lower() not in self.wrote: return f'it adds to {p}, which this run did not make'
        if act == 'write_file':
            p = self.path(path)
            if os.path.exists(p) and not os.path.abspath(p).startswith(os.path.abspath(self.work)) \
                    and os.path.abspath(p).lower() not in self.wrote: return 'it overwrites an existing file'
        closing = (act in ('click', 'double_click') and el and re.match(r'\s*close\b', el.get('name', ''), re.I)) or \
                  (act == 'key' and re.fullmatch(r'\s*(alt\+f4|ctrl\+w|ctrl\+f4)\s*', text, re.I))
        if closing and win and win not in getattr(self, 'own_titles', set()):
            return f'"{win[:40]}" is not a window this run opened; closing it can lose someone\'s work'
        if act in ('click', 'double_click') and el and re.match(r'\s*close\b', el.get('name', ''), re.I) \
                and str(el.get('window', '')).lstrip().startswith('*'):
            return f'"{str(el.get("window", ""))[:40]}" has unsaved changes; closing it can lose someone\'s work'
        if act in ('click', 'double_click', 'type') and el and RISKY.search(f'{el["name"]} {el["group"]}'):
            return f'"{el["name"][:40]}" looks like it sends, deletes, installs or confirms something'
        if act == 'key' and RISKY_KEYS.match(text.strip()): return f'{text} can delete or close things'
        if changes and act in ('click', 'double_click', 'type', 'key') and risk == 'changes_something': return 'it changes something'
        return ''

    def touches_held(self, act, text, path=''):
        """A held path this step would reach ('' = none). Reading it is fine; only steps that can change things count."""
        if not self.held or act not in ('shell', 'python', 'write_file', 'append_file', 'use_task', 'type'): return ''
        if act == 'shell' and read_only(text): return ''
        hay = (text + ' ' + (self.path(path) if path else '')).lower().replace('/', '\\').replace('\\\\', '\\')
        hit = next((h for h in sorted(self.held) if h in hay), '')
        if hit: return hit
        # the same file reached by name alone (a script's own variables, a Save As box): long-enough names only
        return next((h for h in sorted(self.held) if len(os.path.basename(h)) >= 8
                     and re.search(r'(?<![\w.-])' + re.escape(os.path.basename(h)) + r'(?![\w.-])', hay)), '')

    def path(self, p):
        p = os.path.expandvars(os.path.expanduser(p.strip().strip('"')))
        return p if os.path.isabs(p) else os.path.join(self.work, p)

    # -- no-progress detector: notice fast when a step isn't getting anywhere, so the run can ask for help instead of
    #    thrashing until the step budget runs out (what happened on Amtrak's booking form: 21 steps clicking a page
    #    title that was the only control its screen reader could see on a page built as a custom web widget).
    def _screen_sig(self):
        """A cheap fingerprint of what's on screen now: the front window, its address, and its control names."""
        names = tuple(sorted((e.get('name') or '')[:40] for e in (self.els or []))[:80])
        return (getattr(self, 'front_title', '') or '', getattr(self, 'front_url', '') or '', names)

    # Below this many UI-Automation elements, a browser page or remote/virtual desktop is one UIA can't really see
    # (a custom web widget, a streamed desktop) -- read it with OCR instead of needing a hand-made skill per site.
    VISION_FLOOR = 8

    def _needs_vision(self, read, n_els, win):
        """Should look() fall back to reading the screen with OCR? Only when UIA gave almost nothing AND we're
        somewhere that thinness means 'the content is invisible to UIA' -- a browser or a remote/virtual desktop --
        not an ordinary small dialog, an admin window (blocked anyway), or a look that already read the screen."""
        win = win or {}
        if read or n_els >= self.VISION_FLOOR or win.get('admin'):
            return False
        app, title = (win.get('process') or ''), (win.get('title') or '')
        return app.lower() in BROWSERS or bool(REMOTE.search(f'{title} {app}'))

    SCREEN_ACTS = {'click', 'double_click', 'right_click', 'type', 'key', 'scroll', 'switch_to', 'open_app', 'sign_in'}
    PROGRESS_ACTS = {'use_task', 'write_file', 'append_file', 'remember', 'read', 'past_runs'}

    def note_progress(self, act, res):
        """Update the stuck counter from one finished step. Returns True once it has stalled (>= 5 steps with no
        progress) and the run should stop and ask for help. Patient where loading is the cause: a wait, an app or
        page opening, or a browser page that just changed address counts as neither progress nor a stall, so a slow
        load is given time instead of being mistaken for being stuck."""
        produced = isinstance(res, str) and 'SCREEN NOW' in res
        refused = isinstance(res, str) and res.lstrip().startswith('NOT ')
        sig = self._screen_sig() if produced else None
        prev = self._last_sig
        url = getattr(self, 'front_url', '') or ''
        navigated = bool(url) and url != self._last_url
        loading = act in ('wait', 'open_app', 'switch_to') or navigated      # a load is in flight: be patient
        if produced:
            self._last_sig = sig
        self._last_url = url
        if loading:
            pass                                                              # neither helped nor stalled
        elif refused or (act in self.SCREEN_ACTS and produced and sig == prev):
            self._stuck += 1                                                  # a screen action changed nothing, or was refused
        elif (produced and sig != prev) or act in self.PROGRESS_ACTS:
            self._stuck = 0                                                   # the screen moved, or a tool returned something
        return self._stuck >= 5

    def note_fail(self, act, text, res):
        """Catch the same command tool failing over and over with only its arguments changed -- the exact-repeat guard
        misses it because each try differs (seen 2026-12-17: 'expand' five ways, none right). Returns 'nudge' the 3rd
        such failure (tell it to change tool/approach), 'ask' from the 5th, else None. A success resets it."""
        if act not in ('shell', 'python'):
            return None                                    # a screen step etc.: leave the counter as it is
        r = (res or '').lstrip()
        failed = r.startswith(('NOT ', 'FAILED')) or (r.startswith('exit ') and r[5:6].isdigit() and r.split()[1] != '0')
        stem = cmd_stem(text)
        if not failed or not stem:
            self._fail_stem, self._fail_n = None, 0
            return None
        self._fail_n = self._fail_n + 1 if stem == self._fail_stem else 1
        self._fail_stem = stem
        if self._fail_n >= 5: return 'ask'
        if self._fail_n == 3: return 'nudge'
        return None

    # -- the loop
    async def run(self):
        io = self.io
        io.emit('start', self.a.task, model=self.m.name, vision=self.m.vision, approve=self.a.approve,
                learned=bool(self.learned), tasks=len(self.tasks), admin=os.environ.get('OCC_ADMIN') == '1')
        if getattr(self.m, 'note', ''): io.emit('note', self.m.note)
        if io.ui == 'console':
            print(f'\033[90m  Using {self.m.name}{" (can see the screen)" if self.m.vision else ""}, {len(self.tasks)} ready-made tasks. '
                  f'Esc or the mouse in the top-left corner stops it.\033[0m', flush=True)
        budget, n, last_key, repeats, errors = self.a.max_steps, 0, None, 0, 0
        if self.macro:
            r = await self.replay_first()
            if r: return r
        elif getattr(self, 'playbook', None):
            r = await self.run_playbook()
            if r: return r
            if self.log: n = len(self.log)
        elif not self.learned and not self.before:
            r = await self.run_direct()
            if r: return r
            if self.log: n = len(self.log)
        while True:
            if io.stopped(): return self.finish('stopped', 'Stopped by you.')
            for s in io.take_says():
                io.emit('say', s); self.log.append({'n': n, 'do': 'THE PERSON SAYS', 'result': s}); self.qa.append({'q': '(correction)', 'a': s})
            if n >= budget:
                ans = io.ask('ask', f'{n} steps so far and not finished. Keep going?', ['Keep going', 'Stop here'])
                if not ans or not ans.lower().startswith('keep'): return self.finish('gave_up', f'Not finished after {n} steps.')
                budget += self.a.max_steps
            n += 1
            img = self.last_png if (self.m.vision and self.last_png and self.log and self.log[-1].get('screen') == self.look_n) else None
            try:
                # The model can take minutes (a big screenshot, a slow PC): wait for it in a thread, so Stop works meanwhile.
                # A daemon thread, so a stopped run exits at once instead of waiting out the model's answer.
                box, sysm, prm = {}, self.system(), self.prompt()
                def think():
                    try: box['r'] = self.m.json(sysm, prm, self.decide_schema(), image=img)
                    except Exception as e: box['e'] = e
                th = threading.Thread(target=think, daemon=True); th.start()
                while th.is_alive():
                    if io.stopped(): return self.finish('stopped', 'Stopped by you (while the model was thinking).')
                    await asyncio.sleep(0.5)
                if 'e' in box: raise box['e']
                dec = box['r']
                errors = 0
            except Exception as e:
                errors += 1
                io.emit('error', f'The model failed: {e}', model=self.m.name)
                try:                                           # keep what it actually said, to see why it failed
                    with open(os.path.join(self.dir, f'model-fail-{n:02d}-{errors}.json'), 'w', encoding='utf-8') as f:
                        json.dump(getattr(self.m, 'bad', []), f, indent=1, ensure_ascii=False)
                except Exception: pass
                if errors >= 2 or getattr(self.m, 'rambles', False):
                    alt = self.fallback()
                    if alt:
                        io.emit('error', f'{self.m.name} ' + ('keeps thinking without answering' if getattr(self.m, 'rambles', False) else 'failed twice in a row')
                                + f'; switching to {alt.name} for the rest of this run.')
                        self.m = alt; errors = 0; n -= 1; continue
                    return self.finish('failed', f'The model can\'t produce a usable step ({e}). '
                                       'On a PC without a graphics card, try a smaller or text-only model: Setup > How careful > Model for the agent '
                                       f'(installed: {", ".join(self.m.installed) or "none"}).')
                n -= 1; continue
            act = dec.get('action'); text = str(dec.get('text') or ''); tgt = int(dec.get('target') or 0)
            risk = dec.get('risk') or 'none'
            lm = self.m.last
            io.emit('think', (dec.get('thinking') or '').strip()[:400] or '(no reason given)', secs=lm.get('secs'),
                    tokens=lm.get('answer_tokens'), prompt_tokens=lm.get('prompt_tokens'), tok_s=lm.get('tok_s'), model=self.m.name)
            if not getattr(self, 'placed', False): await self.check_placement()   # where it really runs (once)
            key = (act, tgt, text, dec.get('task'), dec.get('path'),          # the same step means the same settings too
                   json.dumps(sorted((str(x.get('name')), str(x.get('value'))) for x in dec.get('params') or [] if isinstance(x, dict))))
            repeats = repeats + 1 if key == last_key else 0
            last_key = key
            if repeats == 2:
                self.log.append({'n': n, 'do': f'{act} (again)', 'result': 'You have now tried exactly this three times. It is not working: do something different, or ask_user.'})
                io.emit('fail', 'Repeating the same step; told it to change approach.'); continue
            if repeats >= 4:
                ans = io.ask('ask', f'I keep trying the same thing ({act} {text[:60]}) and it is not working. What should I do?')
                if not ans: return self.finish('gave_up', 'Stuck, and nobody answered.')
                self.qa.append({'q': 'stuck', 'a': ans}); self.log.append({'n': n, 'do': 'asked for help', 'result': f'the person says: {ans}'})
                repeats = 0; continue
            try:
                res = await self.do(n, act, text, tgt, risk, dec)
            except Exception as e:
                io.emit('error', f'{act} failed: {e}', trace=traceback.format_exc()[-2000:])
                res = f'FAILED: {e}'
            if isinstance(res, tuple): return self.finish(*res)
            self.seen.append(res)                       # everything it has read, to check prices against
            entry = {'n': n, 'do': describe(dec), 'result': res}
            if res.startswith('SCREEN NOW') or '\nSCREEN NOW' in res: entry['screen'] = self.look_n
            self.log.append(entry)
            retry = self.note_fail(act, text, res)      # same command tool failing with only its arguments changed
            if retry == 'nudge':
                self.log.append({'n': n, 'do': f'{act} ({self._fail_stem} failing)', 'result': f"'{self._fail_stem}' has now failed 3 times with different "
                                 "arguments -- the command's form is likely wrong for this file or tool, not its arguments. Read the error, use a different "
                                 "tool or approach, or ask_user; don't just tweak the arguments again."})
                io.emit('fail', f"'{self._fail_stem}' keeps failing; told it to change approach."); continue
            if retry == 'ask':
                ans = io.ask('ask', f"'{self._fail_stem}' keeps failing no matter how I change the arguments. What should I do?")
                if not ans: return self.finish('gave_up', f"Stuck on '{self._fail_stem}', and nobody answered.")
                self.qa.append({'q': 'stuck', 'a': ans}); self.log.append({'n': n, 'do': 'asked for help (same tool failing)', 'result': f'the person says: {ans}'})
                self._fail_stem, self._fail_n = None, 0; continue
            if self.note_progress(act, res):            # several steps with no progress: ask, don't thrash to the budget
                thin = (getattr(self, 'front_app', '') or '').lower() in BROWSERS and len(self.els) < 8
                where = (self.front_title or '')[:50]
                detail = (f'The page in {self.front_app} is only giving me {len(self.els)} controls to work with, so I may not be able to '
                          f'read it. ' if thin else f'I\'ve taken several steps without getting anywhere{f" on \"{where}\"" if where else ""}. ')
                ans = io.ask('ask', detail + 'What should I do \u2014 tell me the value to use, point me another way, or stop?',
                             ['Tell you what to use', 'Try another way', 'Stop'])
                if not ans: return self.finish('gave_up', 'Stuck, and nobody answered. ' + detail)
                if ans.strip().lower() in ('stop', 'stop here'): return self.finish('stopped', 'You asked me to stop. ' + detail)
                self.qa.append({'q': 'stuck', 'a': ans}); self.log.append({'n': n, 'do': 'asked for help (stuck)', 'result': f'the person says: {ans}'})
                self._stuck = 0

    async def run_playbook(self):
        """Replay playbook.json with no model (see play). None = carry on with the model; otherwise the outcome."""
        r = await self.play(self.playbook)
        if r[0] == 'handover': return None
        if r[0] == 'done': self.io.emit('done', r[1])
        return self.finish(*r)

    async def play(self, pb):
        """Run a playbook's steps in order, each through the same checks and OKs as an agent step (a step that can't be
        undone still waits for a yes, and risk "cant_undo" in the file always asks, never auto-approved). {oa} in a
        command is the kit's openadapt folder. A step may have a before-check (a PowerShell line: exit 0 = go on;
        if_before_fails: skip or stop). When a step fails, on_fail says what next: stop, continue, ask (with its own
        question), or by default the agent takes over from there with what was done in front of it (with no model or
        nobody there, it stops and says which step). optional = a no to its OK skips just that step.
        -> ('done', answer) | ('stopped' | 'gave_up', why) | ('handover', '')"""
        io, steps = self.io, pb['steps']
        io.emit('think', f'Replaying the saved playbook: {len(steps)} steps, no model needed unless a step fails.', model='(none)', total=len(steps))
        results = []
        fill = lambda t: (t or '').replace('{oa}', OA)
        for i, st in enumerate(steps, 1):
            if io.stopped(): return ('stopped', 'Stopped by you.')
            label = st.get('label') or st.get('action')
            if st.get('before'):
                code, out = run_shell(fill(st['before']), io, self.work, i)
                if code != 0:
                    if st.get('if_before_fails') == 'stop':
                        why = (out or '').strip().splitlines()[-1:] or ['its check said no']
                        return ('gave_up', f'Stopped before "{label}": {why[0][:200]}')
                    self.log.append({'n': i, 'do': f'{label} (skipped)', 'result': 'its check found nothing to do here'})
                    io.emit('note', f'Skipped "{label}": nothing to do here.'); continue
            if st.get('risk') == 'cant_undo':                  # asked in every mode, even "never ask"; nobody there = no
                verdict, extra = self.approve(label, st.get('why') or 'this step cannot be undone', f'playbook|{i}|{label}', hard=True)
                if verdict == 'yes':                           # one yes for the step: its own check below doesn't ask again
                    self.allowed.add(f"{st['action']}|0|{fill(st.get('text'))}|{st.get('task') or ''}")
                else:
                    if st.get('optional'):
                        self.log.append({'n': i, 'do': f'{label} (not done)', 'result': 'the person said no'})
                        io.emit('note', f'Not done: "{label}" ({extra or "you said no"}).'); continue
                    return ('stopped', f'Not done: {label} ({extra or "you said no"}).')
            dec = {'action': st['action'], 'text': fill(st.get('text')), 'path': fill(st.get('path')), 'task': st.get('task') or '',
                   'params': [{'name': k, 'value': v} for k, v in (st.get('params') or {}).items()], 'target': 0,
                   'risk': 'none', 'thinking': 'playbook step'}
            try: res = await self.do(i, st['action'], dec['text'], 0, 'none', dec)
            except Exception as e:
                io.emit('error', f'{st["action"]} failed: {e}'); res = f'FAILED: {e}'
            if isinstance(res, tuple): return res
            self.seen.append(res); self.log.append({'n': i, 'do': describe(dec), 'result': res})
            ok = (res.startswith('exit 0') and not re.search(r'Result:\s*(fail|error)', res, re.I)) if st['action'] in ('shell', 'python', 'use_task') \
                else not res.startswith(('NOT', 'FAILED', 'write_file needs', 'append_file needs'))
            if ok: results.append(res); continue
            first = res.strip().splitlines()
            why = next((l for l in first if l.startswith('Result:')), first[-1] if first else 'no output')[:200]
            how = st.get('on_fail') or 'agent'
            if how == 'continue':
                io.emit('note', f'Step {i} ("{label}") did not work: {why}. Going on.'); continue
            if how == 'ask':
                verdict, extra = self.approve(st.get('ask') or f'"{label}" did not work. Go on with the rest?', why, f'playbook-fail|{i}', hard=True)
                if verdict == 'yes': continue
                return ('stopped', f'Stopped after step {i} ("{label}"): {why}')
            if how in ('stop', 'ask') or isinstance(self.m, NoModel) or self.a.unattended:
                return ('gave_up', f'Step {i} of {len(steps)} ("{label}") did not work: {why}')
            io.emit('think', f'Step {i} ("{label}") did not work; working it out from here.')
            self.log.append({'n': i, 'do': 'the saved playbook', 'result': f'Steps 1-{i - 1} worked. Step {i} ("{label}") failed. '
                             'Do that step another way, then the rest: ' + '; '.join(x.get('label') or x['action'] for x in steps[i:])})
            return ('handover', '')
        answer = task_answer(results[-1]) if results else ''
        return ('done', answer or f'Done: all {len(steps)} steps of the playbook ran.')

    async def run_direct(self):
        """A request that plainly names one ready-made task ("play minesweeper on hard") runs it at once, with no model
        step (seen 2026-12-21: 32 minutes of thinking around a 39-second game on a laptop with no graphics card). When it
        finishes cleanly, its result is the answer; otherwise the model takes over with the task's output in front of it.
        None = carry on with the model; otherwise the finished outcome."""
        hit = match_task(self.a.task, self.tasks)
        if not hit: return None
        task, params = hit
        io = self.io
        pb = load_playbook(task.get('playbook') or '')
        if pb:                                     # a playbook task runs here, its OKs asked in this run
            io.emit('think', f'The request names the playbook "{task.get("title") or task["id"]}": running its steps, with no model step.', model='(none)')
            self.playbook = pb
            return await self.run_playbook()
        shown = ', '.join(f'{k}={v}' for k, v in params.items() if v)
        io.emit('think', f'The request names the ready-made task "{task.get("title") or task["id"]}"'
                + (f' ({shown})' if shown else '') + ': running it straight away, with no model step.', model='(none)')
        dec = {'action': 'use_task', 'task': task['id'], 'params': [{'name': k, 'value': v} for k, v in params.items()],
               'text': '', 'target': 0, 'path': '', 'risk': 'none', 'thinking': 'named in the request'}
        try: res = await self.do(1, 'use_task', '', 0, 'none', dec)
        except Exception as e:
            io.emit('error', f'use_task failed: {e}'); res = f'FAILED: {e}'
        if isinstance(res, tuple): return self.finish(*res)
        self.seen.append(res)
        self.log.append({'n': 1, 'do': describe(dec), 'result': res})
        if res.startswith('exit 0') and not re.search(r'Result:\s*(fail|error)|cancelled|stopped before', res, re.I):
            answer = task_answer(res) or f'Done: "{task.get("title") or task["id"]}" finished.'
            io.emit('done', answer)
            return self.finish('done', answer)
        return None

    async def replay_first(self):
        """--macro: replay the recording exactly. Only if a step fails does the model take over (with the description,
        the caveats and the screen). None = carry on with the model; otherwise the finished outcome."""
        io, start = self.io, 1
        j = self.macro_j
        if j.get('risk') == 'irreversible' and not self.a.approved and self.a.approve != 'never':
            if self.a.unattended: return self.finish('stopped', f'"{j.get("title")}" cannot be undone, so it needs your OK, and nobody was there.')
            verdict, extra = self.approve(f'run the recorded task "{j.get("title")}"', 'it was saved as something that cannot be undone (it sends, deletes or buys)', f'macro|{j.get("id")}')
            if verdict != 'yes': return self.finish('stopped', 'Not run: ' + (extra or 'you said no') + '.')
        params = json.loads(self.a.params or '{}')
        for p in self.macro_j.get('params') or []: params.setdefault(p['name'], p.get('default') or '')
        self.params_used = params
        while True:
            code, failed, err = await self.replay(self.a.macro, params, start)
            if code == 0:
                self.steps.append({'action': 'replay', 'macro': self.macro_j.get('id'), 'params': params})
                io.emit('done', f'Done: "{self.macro_j.get("title")}" ran every step.')
                return self.finish('done', f'Done: "{self.macro_j.get("title")}" ran every step.')
            if code == 2 or io.stopped(): return self.finish('stopped', 'Stopped by you.')
            if code == 5:                                   # a password goes in: the person types it, then it carries on
                ans = io.ask('ask', f'Step {failed}: {err}. Type it, then answer "done".', ['done'])
                if ans is None: return self.finish('gave_up', 'A password was needed and nobody typed it.')
                start = failed + 1; continue
            break
        if self.a.unattended:
            who = 'the model engine is not running' if isinstance(self.m, NoModel) else 'nobody was there to help'
            return self.finish('failed', f'Step {failed} of the recorded task failed ({err}); {who}, so it stopped there.')
        self.macro_note = f'Its steps:\n{macro_steps_text(self.macro, failed, params)}\nIt stopped at step {failed}: {err}'
        io.emit('think', f'The recording stopped at step {failed}; working that step out on screen.')
        self.log.append({'n': 0, 'do': 'replay the recorded steps', 'result': f'stopped at step {failed}: {err}'})
        return None

    async def do(self, n, act, text, tgt, risk, dec):
        r = await self._do(n, act, text, tgt, risk, dec)
        if isinstance(r, str) and r.startswith(('there is no', 'a click needs', 'write_file needs', 'append_file needs', 'unknown action')):
            self.io.emit('fail', r)                  # a step it got wrong shows in the log, not only in the model's notes
        return r

    def note_checks(self, act, text):
        """A later command, script, task or open that names a file this run wrote counts as checking it."""
        if act not in ('shell', 'python', 'use_task', 'open_app') or not getattr(self, 'unchecked', None): return
        low = (text or '').lower().replace('\\\\', '\\')
        for k in list(self.unchecked):                 # keys are lower-case full paths
            if os.path.basename(k) in low or k in low: self.unchecked.pop(k, None)

    def unchecked_files(self):
        """Files changed in this run that no later step looked at: done is turned back once, so it checks them first
        (a typo in a script, a table one column short). Asked once per run, never twice."""
        if getattr(self, 'check_asked', True) or not getattr(self, 'unchecked', None): return []
        return [f for f in self.unchecked.values() if os.path.exists(f)]

    async def _do(self, n, act, text, tgt, risk, dec):
        io = self.io
        self.note_checks(act, ' '.join([text, str(dec.get('path') or ''),
                                        ' '.join(str(x.get('value') or '') for x in dec.get('params') or [] if isinstance(x, dict))]))
        el = self.els[tgt - 1] if 1 <= tgt <= len(self.els) else None
        no_clip = self.clipboard_refused(act, text)
        if no_clip: return no_clip
        if act in ('click', 'double_click', 'right_click') and not el:
            return f'there is no element {tgt} in the latest look; look first, then use a number from that list'
        if act in ('type', 'scroll') and tgt and not el:
            return f'there is no element {tgt} in the latest look'
        if act == 'done':
            text = self.fill_page(text)
            if text.startswith('NOT added'): return text
            links = self.unseen_links(text)            # a mistyped link first: it also makes the price look unread
            if links: return self.unseen_note(links, 'answer')
            bad = self.unread_prices(text)
            if bad: return self.unread_note(bad, 'answer')
            nums = self.unread_numbers(text) or self.unread_names(text)
            if nums: return nums
            seen_photos = self.unseen_photos(text)
            if seen_photos: return seen_photos
            short = self.short_coverage(text)
            if short:
                io.emit('fail', f'refused: {short}')
                return (f'NOT accepted yet: {short}. Scroll on through the results (scroll down, then look) and open the '
                        'next ones that fit. If there really are no more that fit, finish and say so in the answer '
                        '("no more matching results", and how far you looked).')
            missing = self.missing_reports()
            if missing:
                io.emit('fail', f'refused: the result file the request asked for is not there ({"; ".join(missing)})')
                return (f'NOT accepted: {"; ".join(missing)}. Find out the real result (check it, count it, read it back), write '
                        'that into the file, then finish. If it could not be done, write that and say so.')
            unchecked = self.unchecked_files()
            if unchecked:
                self.check_asked = True
                names = '; '.join(unchecked[:5])
                io.emit('fail', f'turned back once: files changed and not checked since ({names})')
                return (f'NOT accepted yet: you changed {names} and no step has looked at it since. Check it before you '
                        'finish: open it again (Get-Content, or office.ps1 text for a document), run it if it is a script, '
                        'and fix what is wrong. Then finish, with what the check showed.')
            claims = self.unbacked_claims(text)
            if claims:
                io.emit('fail', f'refused: it says it did what no step did ({"; ".join(claims)})')
                return (f'NOT accepted: your answer says {"; ".join(claims)}, but no step in this run did that. '
                        'Do it now and check the result, or say plainly that it was not done. Never report a step you did not take.')
            io.emit('done', text); return ('done', text)
        if act == 'give_up':
            # Seen 2026-12-09: it opened a Camry instead of a Prius and "gave up" meaning "go back". Short of what was
            # asked and nothing actually in the way: turn it back (at most twice, with done's turn-backs).
            short = '' if BLOCKED.search(text or '') else self.short_coverage(text)
            if short:
                io.emit('fail', f'refused to give up: {short}')
                return (f'NOT giving up yet: {short}, and nothing is blocking you. A wrong page is not a reason to stop: '
                        'press alt+left to go back to the results and go on with the next one that fits. Give up only if '
                        'something is in the way (signed out, the site refuses, an error), and say what.')
            return ('gave_up', text or 'It gave up without saying why.')
        if act == 'ask_user':
            ans = io.ask('ask', text or 'What should I do next?', [c for c in dec.get('choices') or [] if c][:5])
            if ans is None: return ('gave_up', f'I needed an answer to: {text}')
            self.qa.append({'q': text, 'a': ans}); return f'the person answered: {ans}'
        if act == 'remember':
            save_note(text, self.a.task); self.notes_added.append(text); io.emit('ok', f'Noted: {text}'); return 'noted'
        if act == 'past_runs':
            if not text.strip(): return 'past_runs needs a few words to look for'
            found = search_runs(text, skip=self.dir)
            io.emit('ok', f'looked through earlier runs for "{text[:60]}": {len(found)} found')
            return format_runs(found, text)
        if act == 'wait':
            secs = max(1, min(60, int(re.sub(r'\D', '', text) or 2)))
            for _ in range(secs * 4):
                if io.stopped(): break
                await asyncio.sleep(0.25)
            return f'waited {secs}s'
        if act == 'use_task' and (dec.get('task') or '').strip().lower().replace(' ', '_') == 'check_photos':
            act = 'check_photos'          # seen 2026-12-13: the model called the tool as a ready-made task, every time
        if act == 'check_photos':
            q = text.strip() or ' '.join(str(x.get('value') or '') for x in dec.get('params') or [] if isinstance(x, dict)).strip()
            try: return await self.check_photos(q)
            except Exception as e: io.emit('fail', f"Couldn't check the photos: {e}"); return f'FAILED: {e}'
        if act == 'look':
            try: return await self.look(read='read' in text.lower())
            except Exception as e: io.emit('fail', f"Can't see the screen: {e}"); return f'FAILED: {e}'

        task = None
        if act == 'use_task':
            task = next((t for t in self.tasks if t['id'] == (dec.get('task') or '').strip()), None)
            if not task: return f'there is no ready-made task "{dec.get("task")}". The ids are in the list.'
        if act == 'type' and not el and getattr(self, 'menu_open', False):
            io.emit('fail', 'Not done: a menu is open, and typing into it would press its shortcuts')
            return ('NOT done: a menu is dropped down, so typed letters would trigger its menu commands. Click the menu item '
                    'you want, or press escape to close the menu, then click the text box before typing.')
        if act == 'type' and el and SECRET.search(f'{el["name"]} {el["group"]}') and getattr(self, 'logins', None) \
                and not ONE_TIME.search(f'{el["name"]} {el["group"]}'):
            return ('NOT typed: this is a password box. Use sign_in with one of the saved sign-ins ('
                    + ', '.join(l['name'] for l in self.logins) + f') and target {tgt}; on a web page with none for this site, '
                    'sign_in with text "browser" (the browser\'s password manager); otherwise ask_user.')
        if act == 'sign_in':
            return await self.sign_in(n, text, el, tgt, dec)
        if act == 'type' and el and SECRET.search(f'{el["name"]} {el["group"]}'):
            ans = io.ask('ask', f'This looks like a password or code field ("{el["name"][:50]}"). Please click it and type it yourself, then answer "done".', ['done'])
            return 'the person typed it themselves' if ans is not None else ('gave_up', 'A password is needed and nobody answered.')
        held = self.touches_held(act, text, dec.get('path') or '')
        if held:
            io.emit('fail', f'Not done: it changes {held}, which is waiting for an OK')
            return (f'NOT done: this changes {held}, and changing it is waiting for the person\'s OK. Do not change it '
                    'any other way (no script, command, or screen route). Finish the rest, then say what is waiting.')
        if act in ('click', 'double_click') and el and SSO_BUTTON.match(el.get('name', '')):
            return await self.sign_in_account(SSO_BUTTON.match(el['name']).group(4), el)
        if act in ('click', 'double_click') and el and getattr(self, 'account', None) and CONSENT.match(el.get('name', '')):
            gate = await self.consent_gate(el)
            if gate is True: self.allowed.add(f'{act}|{tgt and el and el["name"]}|{text}|{dec.get("task")}')   # asked once, not twice
            elif gate: return gate
        if act == 'shell' and WAITS_ON_GUI.search(text) and not SILENT_SWITCH.search(text):
            # Seen 2026-12-11: Start-Process <installer> -Wait. The step then waits for the installer to close, while the
            # installer waits for someone to click through it: neither moves until the step times out.
            io.emit('fail', 'refused: starting a program and waiting for it to close')
            return ('NOT run: -Wait would hold this step until that program closes, and it waits for clicks you can only make '
                    'after this step ends. Start it without -Wait, then look and click through its window. (-Wait is fine for '
                    'a silent install: /S, /quiet, /silent, /qn.)')
        hard = self.always_ask(act, text)                 # restart/shutdown/sign-out: ask in every mode, never blanket-approved
        why = hard or self.needs_ok(act, text, risk, el, task, dec.get('path') or '')
        if risk in ('changes_something', 'cannot_undo') and self.max_risk != 'cannot_undo': self.max_risk = risk
        if why:
            self.max_risk = 'cannot_undo'
            verdict, extra = self.approve(describe(dec, el, task), why, f'{act}|{tgt and el and el["name"]}|{text}|{dec.get("task")}', hard=bool(hard))
            if verdict == 'no':
                io.emit('fail', f'Not done: {extra}')
                self.held |= held_paths(act, text, self.path(dec['path']) if act in ('write_file', 'append_file') and dec.get('path') else '')
                if extra == 'nobody answered':
                    self.unanswered += 1
                    if self.unanswered >= 2:
                        return ('gave_up', f'Waiting for your OK: {describe(dec, el, task)} ({why}). Nothing else was changed.')
                return (f'NOT done ({why}): {extra}. Do not make the same change another way (a script, a command or the screen '
                        'count as the same change). Do something else, ask_user, or finish and say what is waiting for an OK.')
            if verdict == 'instead': self.qa.append({'q': f'about to {describe(dec, el, task)}', 'a': extra}); return f'NOT done; the person says instead: {extra}'
        if io.stopped(): return ('stopped', 'Stopped by you.')
        if act in ('shell', 'python') and OPENS_EXPLORER.search(text):
            io.emit('fail', 'refused: a script that opens a File Explorer window')
            return ('NOT run: that opens a new File Explorer window each time (they pile up). To show the person a folder, '
                    'use open_app with the folder\'s full path: it reuses a File Explorer window that is already open.')
        wipe = catastrophic_delete(act, text)              # refuse a delete that could take a whole drive or Windows, whatever the approval
        if wipe:
            io.emit('fail', 'refused: a delete that could wipe a drive or system folder')
            return f'NOT run: {wipe} A recursive delete can\'t be undone (it skips the Recycle Bin), so I won\'t run this one. Delete a specific named subfolder instead.'

        io.emit('act', describe(dec, el, task), action=act, detail=text if act in ('shell', 'python', 'write_file', 'append_file') else '')
        if act in ('shell', 'python'):
            fresh = [f for f in held_paths(act, text) if not os.path.exists(f)]
            if re.search(r'invoke-webrequest|invoke-restmethod|\biwr\b|\bcurl\b|urllib|requests\.get|http[s]?://', text, re.I): self.looked_up = True
            code, out = run_shell(text, io, self.work, n) if act == 'shell' else run_python(text, io, self.work, n)
            if io.stopped(): return ('stopped', 'Stopped by you (the command was ended).')
            self.steps.append({'action': act, 'text': text})
            io.emit('ok' if code == 0 else 'fail', f'finished (exit {code})' if code == 0 else f'exit code {code}' + (' - there were errors' if code == 1 else ''), exit=code)
            self.wrote.update(os.path.abspath(f).lower() for f in fresh if os.path.isfile(f))   # files this run made
            named = [f for f in sorted(held_paths(act, text)) if os.path.isfile(f)]
            files = ''.join(f'\nfile now: {f} ({os.path.getsize(f)} bytes, changed {time.strftime("%H:%M:%S", time.localtime(os.path.getmtime(f)))})'
                            for f in named[:10])          # so it can see a write worked without writing it again
            return f'exit {code}\n' + clip(out, keep=os.path.join(self.work, f'output{n:02d}.txt')) + files
        if act == 'write_file':
            p = self.path(dec.get('path') or '')
            if not (dec.get('path') or '').strip(): return 'write_file needs a path'
            t = text.strip()
            if not t or (len(t) < 300 and '\n' not in t and (os.path.abspath(t).lower() == os.path.abspath(p).lower()
                                                              or re.fullmatch(r'[A-Za-z]:\\\S.*|\S*[\\/]\S+\.\w{1,5}', t))):
                return ('NOT written: text must be the whole content of the file, and you gave ' + ('nothing' if not t else 'a file path')
                        + '. Put the complete content in text and the path in path.')
            text = self.fill_page(text)
            if text.startswith('NOT added'): return text
            links = self.unseen_links(text)            # a mistyped link first: it also makes the price look unread
            if links: return self.unseen_note(links, 'file')
            bad = self.unread_prices(text)
            if bad: return self.unread_note(bad, 'file')
            nums = self.unread_numbers(text) or self.unread_names(text)
            if nums: return nums
            seen_photos = self.unseen_photos(text)
            if seen_photos: return seen_photos
            existed = os.path.exists(p)
            os.makedirs(os.path.dirname(p) or '.', exist_ok=True)
            with open(p, 'w', encoding='utf-8') as f: f.write(text)
            if not existed: self.wrote.add(os.path.abspath(p).lower())
            self.__dict__.setdefault('unchecked', {})[os.path.abspath(p).lower()] = os.path.abspath(p)   # look at it again before done
            self.steps.append({'action': act, 'path': p, 'text': text if len(text) <= 20000 else None}); io.emit('ok', f'wrote {p} ({len(text)} characters)')
            return f'wrote {p}'
        if act == 'append_file':
            p = self.path(dec.get('path') or '')
            if not (dec.get('path') or '').strip(): return 'append_file needs a path'
            if not text.strip(): return 'NOT added: text is empty. Put the lines to add in text.'
            text = self.fill_page(text)
            if text.startswith('NOT added'): return text
            if os.path.exists(p):                      # the same result twice: said first, it is the likeliest slip
                with open(p, encoding='utf-8-sig', errors='replace') as f: have = f.read().splitlines()
                # the same result twice (seen 2026-12-09: one listing added twice, reopened four times)
                had = {self.link_key(m.group(0)): i + 1 for i, l in enumerate(have) for m in self.URL.finditer(l)}
                dup = [m.group(0) for m in self.URL.finditer(text) if self.link_key(m.group(0)) in had and '/' in self.link_key(m.group(0))]
                if dup:
                    io.emit('fail', f'refused: already in the file ({dup[0]})')
                    front = self.link_key(getattr(self, 'front_url', '') or '')
                    here = ('' if not front or front == self.link_key(dup[0]) else
                            f' The page in front is a different one (https://{front}): if this line is about it, write {{page}} '
                            'as its link instead of copying one.')
                    return (f'NOT added: {dup[0]} is already in the file (line {had[self.link_key(dup[0])]}).{here} If you have '
                            'checked that one: key alt+left to go back to the results, scroll down past the ones already in the '
                            'file, and open the next one that fits. If none is left, finish and say so.')
            links = self.unseen_links(text)            # a mistyped link first: it also makes the price look unread
            if links: return self.unseen_note(links, 'file')
            bad = self.unread_prices(text)
            if bad: return self.unread_note(bad, 'file')
            nums = self.unread_numbers(text) or self.unread_names(text)
            if nums: return nums
            seen_photos = self.unseen_photos(text) or self.uncited_photos(text)
            if seen_photos: return seen_photos
            existed = os.path.exists(p)
            if existed:
                with open(p, encoding='utf-8-sig', errors='replace') as f: have = f.read().splitlines()
                # a table with a header: every line fills every column (seen: a line one column short)
                cols = have[0].count('|') if have else 0
                short = [l for l in text.strip().splitlines() if cols >= 2 and l.count('|') != cols]
                if short:
                    io.emit('fail', 'refused: a line with the wrong number of columns')
                    return (f'NOT added: the header has {cols + 1} columns ({have[0].strip()}), and this line has '
                            f'{short[0].count("|") + 1}: {short[0][:120]}. Fill every column, in that order ("not stated" '
                            'for what the page does not say).')
            os.makedirs(os.path.dirname(p) or '.', exist_ok=True)
            with open(p, 'a', encoding='utf-8') as f:
                if existed and os.path.getsize(p) and not open(p, 'rb').read()[-1:] in (b'\n',): f.write('\n')
                f.write(text.rstrip('\n') + '\n')
            if not existed: self.wrote.add(os.path.abspath(p).lower())
            self.__dict__.setdefault('unchecked', {})[os.path.abspath(p).lower()] = os.path.abspath(p)   # look at it again before done
            n_lines = sum(1 for _ in open(p, encoding='utf-8', errors='replace'))
            self.done_keys = getattr(self, 'done_keys', set()) | {self.link_key(u.group(0)) for u in self.URL.finditer(text)}
            self.steps.append({'action': act, 'path': p, 'text': text if len(text) <= 20000 else None}); io.emit('ok', f'added {len(text.strip().splitlines())} line(s) to {p} (now {n_lines})')
            return f'added to {p}; it has {n_lines} lines now'
        if act == 'use_task' and task.get('macro'):
            params, bad = clean_params(task, dec.get('params'))
            if bad: return bad
            for p in task.get('params') or []:
                params.setdefault(p['name'], p.get('default') or '')
            code, failed, err = await self.replay(task['macro'], params)
            if io.stopped(): return ('stopped', 'Stopped by you.')
            self.steps.append({'action': act, 'task': task['id'], 'params': params})
            if code == 0: io.emit('ok', f'recorded task {task["id"]} finished'); return f'the recorded task "{task.get("title")}" ran every step.'
            with open(os.path.join(task['macro'], 'macro.json'), encoding='utf-8-sig') as f: m = json.load(f)
            return (f'the recorded task "{task.get("title")}" stopped at step {failed}: {err}\nIts steps:\n{macro_steps_text(m, failed, params)}\n'
                    'Look at the screen and do that step and the ones after it yourself.')
        if act == 'use_task' and load_playbook(task.get('playbook') or ''):
            r = await self.play(load_playbook(task['playbook']))
            self.steps.append({'action': act, 'task': task['id'], 'params': {}})
            if r[0] == 'stopped': return r
            return ('exit 0\n' if r[0] == 'done' else 'exit 1\n') + (r[1] or 'a step of the playbook did not work; see the steps above')
        if act == 'use_task':
            params, bad = clean_params(task, dec.get('params'))
            if bad: return bad
            if re.search(r'web-search|deal|flight|price|site-check|page-watch', task.get('id', '')): self.looked_up = True
            code, out = run_task(task, params, io, self.work)
            if io.stopped(): return ('stopped', 'Stopped by you (the task was ended).')
            self.steps.append({'action': act, 'task': task['id'], 'params': params})
            ok = code == 0 and not re.search(r'Result:\s*(fail|error)|cancelled|stopped before', out, re.I)
            io.emit('ok' if ok else 'fail', f'task {task["id"]} ' + ('finished' if ok else f'had a problem (exit {code})'), exit=code)
            if not hasattr(self, 'task_fails'): self.task_fails = {}
            tid = task['id']
            self.task_fails[tid] = 0 if ok else self.task_fails.get(tid, 0) + 1
            # the plan header (task, steps, trust) is for people; the agent needs what the task found, first
            if re.match(r'\s*PLAN\b', out or ''): out = re.sub(r'^.*?\n[ \t]*> [^\n]*\n', '', out, count=1, flags=re.S)
            body = f'exit {code}\n' + clip(out, keep=os.path.join(self.work, f'output{n:02d}.txt'))
            if not ok and self.task_fails[tid] >= 2:
                io.emit('fail', f"task {tid} has failed {self.task_fails[tid]} times; treating it as unavailable this run.")
                return (body + f"\n\nSTOP: the task '{tid}' has failed {self.task_fails[tid]} times this run and is not working. "
                        "Do NOT call it again. Use a different approach (read the screen, open a URL, another task), or ask_user.")
            return body

        # screen actions
        if act in ('click', 'double_click') and el and re.search(r'^\s*(send|submit|pay|place order|buy|purchase|book|post|publish|transfer)\b', el.get('name', ''), re.I):
            once = (getattr(self, 'front_title', ''), el['name'].strip().lower())
            if once in self.pressed:
                io.emit('fail', f'refused: "{el["name"][:40]}" was already pressed in this window')
                return (f'NOT clicked: you already pressed "{el["name"][:40]}" in this window in this run. Pressing it again can do it twice '
                        '(a second email, a second order). Check what happened instead (look; for email, the Sent folder), then go on.')
            self.pressed.add(once)
        # Going round in circles (seen 2026-12-07: Online > Check for Updates > OK, three times over) isn't caught by
        # "the same step twice in a row". Count clicks per named control and window over the whole run.
        circle = ''
        if act in ('click', 'double_click') and el and PHOTO_STEP.search(el.get('name') or ''):
            pv = getattr(self, 'photo_views', {}); self.photo_views = pv
            k = self.link_key(self.urls[-1]) if self.urls else ''
            pv[k] = pv.get(k, 0) + 1
        if act in ('click', 'double_click') and el and el.get('ctrl') == 'Hyperlink':
            nm = re.sub(r'\s+', ' ', el['name'].strip().lower())[:80]
            # Reopening a result whose line is already written (seen 2026-12-13: the same listing, five times over,
            # while the rest of the results went unread): say so before going there again.
            page = getattr(self, 'name_page', {}).get(nm)
            if page and page in getattr(self, 'done_keys', set()):
                io.emit('fail', f'refused: "{el["name"][:40]}" is already in the file')
                return (f'NOT clicked: you already opened "{el["name"][:60]}" and its line is in the file. Scroll down the '
                        'results (scroll down, then look) and open one you have not opened yet. If there are no more, finish '
                        'and say so.')
            self.opened.add(nm); self.pending_link = nm
        if act in ('click', 'double_click', 'right_click') and el and not re.search(r'\w', el.get('name') or ''):
            # No name, no label: what it does is a guess (ElegooSlicer: unnamed icons opened windows nobody wanted).
            # With no picture of the screen the model can't even see it: refuse. With one, allow two guesses per window.
            wk = getattr(self, 'front_title', ''); before = self.nameless.get(wk, [])
            if not self.m.vision:
                io.emit('fail', 'refused: a control with no name, and this model cannot see the screen')
                return ('NOT clicked: that control has no name or label, and you can\'t see the screen, so what it does is a guess. '
                        'Use a control with a name, the menu bar (key alt), a keyboard shortcut, or ask_user.')
            if len(before) >= 2:
                io.emit('fail', f'refused: a third unnamed control in this window (steps {", ".join(map(str, before))})')
                return (f'NOT clicked: you already clicked {len(before)} controls with no name in this window (steps '
                        f'{", ".join(map(str, before))}). Guessing again can open or change things nobody asked for. Use a '
                        'control with a name, the menu bar (key alt), a keyboard shortcut, look at the screen again, or ask_user.')
            self.nameless[wk] = before + [n]
        if act in ('click', 'double_click') and el and el.get('name') and not STEP_THROUGH.match(el['name']):
            ck = (getattr(self, 'front_title', ''), el['name'].strip().lower())
            before = self.clicked.get(ck, [])
            if len(before) >= 4:
                io.emit('fail', f'refused: "{el["name"][:40]}" clicked {len(before)} times already')
                return (f'NOT clicked: you have clicked "{el["name"][:40]}" in this window {len(before)} times this run (steps '
                        f'{", ".join(map(str, before))}). Its result is in your log. That part is done or isn\'t working: go on with '
                        'the next part of the request, finish with what you found, or ask_user. In a web browser, key alt+left goes '
                        'back to the page before (a list of results).')
            if len(before) >= 2:
                circle = (f'Note: this is click number {len(before) + 1} on "{el["name"][:40]}" in this window this run (steps '
                          f'{", ".join(map(str, before))}). If that part of the request is already done (see what it led to in '
                          'your log), don\'t do it again: go on with the next part, or finish. To leave a page in a web browser, key '
                          'alt+left goes back.\n')
            self.clicked[ck] = before + [n]
        try:
            if act in ('click', 'double_click', 'right_click'):
                await self.hcall('click', x=el['x'], y=el['y'], button='right' if act == 'right_click' else 'left', clicks=2 if act == 'double_click' else 1)
                if re.match(r'\s*close\b', el.get('name', ''), re.I): self.owning = False   # what comes to front next isn't ours
            elif act == 'type':
                a = {'text': text, 'enter': bool(dec.get('enter'))}
                if el: a.update({'x': el['x'], 'y': el['y'], 'clear': True})
                if self.remote_front(): a['slow'] = True            # a remote session drops keys sent in big batches
                await self.hcall('type', 120, **a)
            elif act == 'key':
                if 'esc' in text.lower(): io.watch.quiet_until = time.time() + 1.0      # its own Esc isn't you pressing stop
                await self.hcall('key', keys=text)
                if re.fullmatch(r'\s*(alt\+f4|ctrl\+w|ctrl\+f4)\s*', text, re.I): self.owning = False
            elif act == 'scroll':
                a = {'dir': 'up' if 'up' in text.lower() else 'down'}
                if el: a.update({'x': el['x'], 'y': el['y']})
                await self.hcall('scroll', **a)
            elif act == 'open_app':
                self.pressed.clear()        # something new is opened (a new compose, a new order): its buttons are new
                r = await self.hcall('open', name=text); io.emit('ok', r.get('how', 'opened'))
                self.owning = True                              # windows in front from here on are this run's own...
            elif act == 'switch_to':
                self.owning = False                             # ...until it switches to some other window
                r = await self.hcall('focus', title=text); io.emit('ok', f'now in front: {r.get("title")}')
            else:
                return f'unknown action {act}'
        except Exception as e:
            io.emit('fail', f'{act} failed: {e}'); return f'FAILED: {e}'
        self.steps.append({'action': act, 'target': el and f'{el["ctrl"]} "{el["name"][:60]}"', 'text': text, 'enter': bool(dec.get('enter'))})
        await self.settle(longer=(act in ('open_app', 'switch_to')))
        seen = await self.look()
        if act == 'switch_to' and self.front_title not in getattr(self, 'own_titles', set()):
            seen = ('Note: this window was already open before this run (it is the person\'s). Unless the request is about '
                    'this very window, only read it: don\'t type in it, save it or close it.\n' + seen)
        return 'done.\n' + circle + seen

    # What a finished answer may claim, and the trace a step must have left for it. Seen on 2026-12-07: "Shortcuts
    # created ... Verified that the application opens" after a run that made no shortcut and started nothing.
    CLAIMS = [
        ('made a shortcut', r'\bshortcuts?\b.{0,40}\b(created|made|added|placed)\b|\b(created|made|added|placed)\b.{0,40}\bshortcuts?\b',
         r'createshortcut|\.lnk\b'),
        ('started the program', r'\b(opens|opened|launch(?:es|ed)?|started|starts)\b.{0,40}\b(successfully|fine|correctly|without (?:an )?errors?)\b'
                                r'|\bverified (?:that )?(?:it|the (?:app|application|program|software))\b.{0,20}\b(opens|runs|starts|launches)\b',
         r'start-process|invoke-item|"open_app"|\bstart\s+["\'a-z]|subprocess\.(?:popen|run)|os\.startfile|&\s*\\?["\'][^"\']+\.exe'),
        ('sent it', r'\b(email|message|reply|it)\b.{0,20}\b(was|has been|is)\s+sent\b|\bI\s+(?:have\s+)?sent\b|\bsent (?:the|your|an?) (?:email|message|reply)\b',
         r'"(?:click|double_click|key|use_task)"[^}]*(send|submit|post|reply)|send-mailmessage|smtp|sendmessage'),
        ('deleted something', r'\b(deleted|removed|erased)\b', r'remove-item|\bdel\b|\brm\b|rmdir|os\.remove|shutil\.rmtree|unlink|"(?:click|key)"[^}]*(delete|remove|trash)'),
        ('moved files', r'\b(moved|relocated)\b', r'move-item|robocopy|\bmove\b|shutil\.move|os\.rename|rename-item'),
        ('downloaded something', r'\b(downloaded|fetched)\b',
         r'invoke-webrequest|invoke-restmethod|fetch\.ps1|curl|wget|urllib|requests\.|start-bitstransfer|"(?:click|key)"[^}]*download'),
    ]
    # "... write/save ... to C:\\x\\result.txt" in the request: that file must really be written in this run, with more than a plan
    REPORT = re.compile(r'\b(?:write|save|put|record)\b[^.\n]{0,120}?\b(?:to|in|into|as)\s+["\']?'
                        r'((?:[A-Za-z]:\\|/|~[/\\])[^"\'\n]+?\.(?:txt|csv|json|md|html?|xlsx|docx|pdf|log))\b', re.I)   # C:\..., /..., ~/...
    PLAN_ONLY = re.compile(r'^\s*(?:i need to|i will|i\'ll|first,? i|next,? i|let me|i am going to)\b', re.I)

    def missing_reports(self):
        """Result files the request asked for that this run did not write, or wrote only its own plan into."""
        out = []
        for m in self.REPORT.finditer(self.a.task or ''):
            path = os.path.expanduser(os.path.expandvars(m.group(1).strip()))
            try:
                st = os.stat(path)
                if st.st_mtime < self.t_start - 2: out.append(f'{path} was not written in this run'); continue
                with open(path, encoding='utf-8-sig', errors='replace') as f: body = f.read(4000)
                if not body.strip() or self.PLAN_ONLY.search(body): out.append(f'{path} holds only a plan, not the result')
            except FileNotFoundError: out.append(f'{path} does not exist')
            except OSError as e: out.append(f'{path} could not be read ({e.strerror})')
        return out
    NEGATED = re.compile(r"\b(not|never|n't|unable|couldn|failed|could not|did not|no|nothing|none|neither|nor)\b", re.I)   # not "without": "installed without errors" is still a claim

    def unbacked_claims(self, text):
        """Things the final answer says were done that no step of this run did. Sentences that say something was NOT
        done are left alone."""
        trace = ' '.join(json.dumps(st, ensure_ascii=False) for st in self.steps).lower()
        out = []
        for sentence in re.split(r'(?<=[.!?])\s+|\n+', text or ''):
            if not sentence.strip() or self.NEGATED.search(sentence): continue
            for what, claim, proof in self.CLAIMS:
                if what not in out and re.search(claim, sentence, re.I) and not re.search(proof, trace, re.I): out.append(what)
        return out

    PRICE = re.compile(r'\$\s?(\d{1,3}(?:,\d{3})*|\d+)(\.\d{1,2})?')

    THUMB = re.compile(r'^\s*view (?:photo|image|picture) (\d{1,2})\s*$', re.I)
    NEXT_PHOTO = re.compile(r'^\s*(view )?next (image|photo|picture|slide)\s*$', re.I)
    PHOTO_ANSWER = {'type': 'object', 'required': ['visible', 'answer', 'sure'],
                    'properties': {'visible': {'type': 'boolean'}, 'answer': {'type': 'string', 'maxLength': 160},
                                   'sure': {'type': 'string', 'enum': ['low', 'medium', 'high']}}}

    async def check_photos(self, question):
        """Click through the photos of the page in front and ask the model about each one, alone (seen 2026-12-13: asked
        to look at a listing's photos, the model clicked one exterior shot and wrote what the seats were made of).
        One narrow question per picture is what a small vision model can answer well."""
        question = (question or '').strip()
        def no(why):                                         # every refusal shows in the log (they were silent)
            self.io.emit('fail', f'check_photos: {why.split(". ")[0]}'); return f'NOT done: {why}'
        if not question: return no('it needs text: the question to ask about each photo (action check_photos, text = the question).')
        if not self.m.vision: return no("this model can't see images, so it can't check photos. Say \"can't tell\" or ask_user.")
        def raw(r): return [e for e in r.get('elements') or [] if e.get('w') and e.get('h')]
        r = await self.hcall('look', 120, read=False, shot='', marks=False)
        els = raw(r)
        proc = re.sub(r'\.exe$', '', ((r.get('window') or {}).get('process') or '').lower())
        if proc not in BROWSERS: return no(f'the window in front is not a web browser ({proc or "?"}). Open the listing in the browser first.')
        thumbs = sorted(((int(m.group(1)), e) for e in els for m in [self.THUMB.match(e.get('name') or '')] if m), key=lambda t: t[0])
        nxt = next((e for e in els if self.NEXT_PHOTO.match(e.get('name') or '')), None)
        def main_photo(els):                                 # the biggest picture that is not a small thumbnail
            pics = [e for e in els if re.search(r'photo|image|picture', e.get('name') or '', re.I) and e['w'] >= 250 and e['h'] >= 200
                    and not self.THUMB.match(e.get('name') or '') and not self.NEXT_PHOTO.match(e.get('name') or '')]
            return max(pics, key=lambda e: e['w'] * e['h'], default=None)
        box = main_photo(els)
        if not box and not thumbs and not nxt:
            return no('no photos found on this page. Open the listing itself (not the list of results), then check_photos.')
        whole = r.get('rect') or {}
        prev = next((e for e in els if re.match(r'^\s*(view )?(previous|prev) (image|photo|picture|slide)\s*$', e.get('name') or '', re.I)), None)
        if not box and prev and nxt:
            # The big picture isn't named (seen 2026-12-13): it lies between its two arrows, centred on them, above the
            # thumbnails. A picture of the whole window would let the model read the listing's text instead.
            cy = prev['y'] + prev['h'] / 2
            bottom = min((e['y'] for _, e in thumbs), default=whole.get('y', 0) + whole.get('h', 0)) - 8
            top = max(whole.get('y', 0), int(2 * cy - bottom))
            box = {'x': prev['x'], 'y': top, 'w': nxt['x'] + nxt['w'] - prev['x'], 'h': bottom - top}
        if not box:                                          # photos, but nothing to place the picture by: the window
            box = {'x': whole.get('x', 0), 'y': whole.get('y', 0), 'w': whole.get('w', 0), 'h': whole.get('h', 0)}
        if not thumbs and not nxt: plan = [(1, None)]
        elif thumbs: plan = [(n, e) for n, e in thumbs[:12]]
        else: plan = [(1, None)] + [(i, nxt) for i in range(2, 13)]
        page = self.urls[-1] if self.urls else ''
        self.io.emit('act', f'check {len(plan) if thumbs else "up to 12"} photos: {question[:80]}')
        sysm = ('You are shown ONE photo from a web page (a listing or product). Answer the question about this photo only, '
                'from what is actually visible in it. If the photo does not show the thing asked about, visible = false. '
                'Never guess from the rest of the listing.')
        seen_md5, out, shown = set(), [], 0
        for n, el in plan:
            if el is not None:
                await self.hcall('click', 20, x=int(el['x'] + el['w'] / 2), y=int(el['y'] + el['h'] / 2))
                await asyncio.sleep(1.2)
                b2 = main_photo(raw(await self.hcall('look', 60, read=False, shot='', marks=False)))
                if b2 and b2['w'] * b2['h'] < box['w'] * box['h'] * 1.5: box = b2
            if not box.get('w') or not box.get('h'): return no("couldn't find where the photo is on the screen.")
            path = os.path.join(self.dir, f'photo{n:02d}.jpg')
            await self.hcall('shot', 30, path=path, rect={'x': box['x'], 'y': box['y'], 'w': box['w'], 'h': box['h']})
            with open(path, 'rb') as f: img = f.read()
            h = hashlib.md5(img).hexdigest()
            if h in seen_md5:
                if not thumbs: break                         # the arrow went round to a photo it already saw: the end
            seen_md5.add(h); shown += 1
            try:
                a = await asyncio.to_thread(self.m.json, sysm, f'Question: {question}', self.PHOTO_ANSWER, img, 300)
            except Exception as e:
                out.append(f'photo {n}: (no answer: {e})'); continue
            vis = bool(a.get('visible')); ans = str(a.get('answer') or '').strip()[:160]
            line = f'photo {n}: ' + (f'{ans} (sure: {a.get("sure", "?")})' if vis else f'does not show it ({ans})' if ans else 'does not show it')
            out.append(line); self.io.emit('output', line, image=os.path.basename(path))
        pv = getattr(self, 'photo_views', {}); self.photo_views = pv
        pc = getattr(self, 'photo_checked', {}); self.photo_checked = pc
        k = self.link_key(page) if page else ''
        pv[k] = pv.get(k, 0) + shown
        pc[k] = {int(m.group(1)) for m in re.finditer(r'^photo (\d+): (?!does not show|\(no answer)', '\n'.join(out), re.M)}
        self.io.emit('ok', f'checked {shown} photo(s)')
        showed = sorted(pc[k])
        return (f'PHOTOS of {page or "this page"} - {question}\n' + '\n'.join(out) + '\n' +
                (f'Photos that showed it: {", ".join(map(str, showed))}. Cite those numbers.' if showed else
                 'No photo showed it: write "can\'t tell" for it.'))

    BIGNUM = re.compile(r'(?<![\d$.,/])(\d{1,3}(?:,\d{3})+|\d{5,})(?![\d,]*\d)')

    def unread_numbers(self, text):
        """Big numbers (mileage, counts, model numbers: 5+ digits or with thousands commas) it writes must be ones it read.
        Seen 2026-12-13: a listing that said "Driven 195,650 miles" was written down as 165,000 miles."""
        if not self.looked_up: return ''
        def key(x): return x.replace(',', '')
        # numbers in the addresses of pages it had open count as read too (a listing's id: seen 2026-12-13)
        seen = {key(m.group(1)) for t in self.seen + [self.a.task] + list(self.urls)
                for m in self.BIGNUM.finditer(re.sub(r'[/?=&]', ' ', str(t)))}
        bad = []
        for m in self.BIGNUM.finditer(re.sub(r'https?://\S+|\$\s?[\d,]+(?:\.\d+)?', ' ', text or '')):
            if key(m.group(1)) not in seen and m.group(1) not in bad: bad.append(m.group(1))
        if not bad: return ''
        self.io.emit('fail', f'refused: numbers it never read ({", ".join(bad[:3])})')
        return (f'NOT accepted: {", ".join(bad[:5])} is not on any page you read. Copy numbers (miles, counts) exactly as the '
                'page shows them, from the page of that item; if the page doesn\'t say, write "not stated".')

    NAME_CELL = re.compile(r"^[A-Z][A-Za-z.'\-]+(?: [A-Z][A-Za-z.'\-]+){0,3}(?:, ?[A-Z]{2})?$")
    NAME_OK = {'yes', 'no', 'none', 'n/a', 'unknown', 'not stated', 'cloth', 'leather', 'description', 'see listing'}

    def unread_names(self, text):
        """A table cell that is just a name (a city like "Waukegan, IL", a person, a shop) must be one it read.
        Seen 2026-12-13: a listing "in Waukegan, IL" was written down as San Jose, three runs running."""
        if not self.looked_up: return ''
        read = ' '.join(re.sub(r'\s+', ' ', str(t)) for t in self.seen + [self.a.task]).lower()
        bad = []
        for line in (text or '').splitlines():
            if line.count('|') < 2: continue
            for cell in (c.strip() for c in re.sub(r'https?://\S+', ' ', line).split('|')):
                if not self.NAME_CELL.match(cell) or cell.lower() in self.NAME_OK: continue
                town = cell.split(',')[0].strip().lower()
                if town not in read and cell not in bad: bad.append(cell)
        if not bad: return ''
        self.io.emit('fail', f'refused: names it never read ({", ".join(bad[:3])})')
        return (f'NOT accepted: {", ".join(bad[:4])} is not on any page you read. Copy names (the city, the seller) as that '
                'item\'s page shows them (Marketplace: "Listed ... in <city>, <state>" under the price); if it doesn\'t say, '
                'write "not stated".')

    def fill_page(self, text):
        """{page} in a line = the exact address of the web page in front. Copying long links is where the model slips
        (seen 2026-12-13: 16-digit listing ids mistyped, or the last listing's link copied onto the next one)."""
        if '{page}' not in text: return text
        u = getattr(self, 'front_url', '')
        if not u: return 'NOT added: {page} needs a web page in front that you have looked at. Look first.'
        return text.replace('{page}', re.split(r'[?#]', u.strip(), 1)[0])

    def uncited_photos(self, text):
        """check_photos found the answer in some photos, and a line about that page cites none of them (seen
        2026-12-13: photos 3, 5 and 6 showed cloth seats; the line said "can't tell", from "description"). Said once per
        page: if the description really says it, the same line goes in when sent again."""
        pc = getattr(self, 'photo_checked', {}); nag = getattr(self, 'photo_nag', set()); self.photo_nag = nag
        for line in (text or '').splitlines():
            for k in [self.link_key(u.group(0)) for u in self.URL.finditer(line)]:
                if pc.get(k) and not re.search(r'\b(photo|picture|image)s?\b', line, re.I) and k not in nag:
                    nag.add(k)
                    shown = ', '.join(map(str, sorted(pc[k])))
                    self.io.emit('fail', f'refused once: check_photos found it in photo(s) {shown}, and this line cites none')
                    return (f'NOT added (yet): check_photos found the answer in photo(s) {shown} of that page, and this line '
                            'cites no photo. Use what it found and write "photo N" in the line. If the seller\'s description '
                            'itself says it, send the same line again and it goes in.')
        return ''

    PHOTO_CLAIM = re.compile(r'\b(photo|picture|image|pic)s?\s*#?\s*\d+\b|\b(photos?|pictures?) show|'
                             r'\bno\b[\w ]{0,20}\b(photos?|pictures?|images?)\b', re.I)   # "no seat photos" is a claim about them too

    def unseen_photos(self, text):
        """A line that says a photo showed something, for a page where it never stepped through the photos (seen
        2026-12-13: "photo 72 shows cloth" - 72 was the number of a text on the screen, and no photo was ever opened)."""
        if not self.looked_up: return ''
        pv = getattr(self, 'photo_views', {})
        here = self.link_key(self.urls[-1]) if self.urls else ''
        for line in (text or '').splitlines():
            if not self.PHOTO_CLAIM.search(line): continue
            keys = [self.link_key(u.group(0)) for u in self.URL.finditer(line)] or [here]
            checked = getattr(self, 'photo_checked', {})
            cited = {int(x) for x in re.findall(r'\b(?:photo|picture|image|pic)s?\s*#?\s*(\d+)', line, re.I)}
            for k in keys:
                if k in checked and cited and not cited <= checked[k]:
                    self.io.emit('fail', f'refused: cites photo {", ".join(map(str, sorted(cited - checked[k])))}, which did not show it')
                    return (f'NOT accepted: check_photos found it in photo(s) {", ".join(map(str, sorted(checked[k]))) or "none"} of '
                            f'that page, and this line cites {", ".join(map(str, sorted(cited)))}. Cite the photos that showed it, '
                            'or write "can\'t tell".')
            if not any(pv.get(k) for k in keys):
                self.io.emit('fail', 'refused: says a photo showed something, but no photo was opened on that page')
                return ('NOT accepted: this line says what the photos show (or don\'t), but you have not looked at the photos '
                        'on that page. Open the listing and use check_photos with your question: it goes through every photo '
                        'and tells you which ones showed it. Then cite those photo numbers.')
        return ''

    @classmethod
    def price_key(cls, m): return f'{float(m.group(1).replace(",", "") + (m.group(2) or "")):.2f}'

    def unread_prices(self, text):
        """Prices in text that appear nowhere in what this run read (or the request), when it looked things up online.
        A made-up price is the worst thing it can hand someone, so these are refused."""
        if not self.looked_up: return []
        norm = self.price_key
        seen = {norm(m) for t in self.seen + [self.a.task] for m in self.PRICE.finditer(str(t))}
        out = []
        for m in self.PRICE.finditer(text or ''):
            v = norm(m)
            if v not in seen and m.group(0) not in out: out.append(m.group(0))
        # a price it did read must also belong to the thing it is written next to: the words around the price on that
        # line (links left out) have to share at least two real words with what it read around that price. "Around" is
        # the price's line plus the 3 lines before it and 1 after: many pages put the price on a line of its own under
        # the title (Facebook Marketplace: "2004 Toyota Prius Hatchback 4D" / "$3,495"), seen 2026-12-12.
        lines_read = []
        for t in self.seen + [self.a.task]:
            ls = str(t).splitlines()
            for i, l in enumerate(ls):
                if '$' in l: lines_read.append((l, ' '.join(ls[max(0, i - 3):i + 2])))   # (its line, the words around)
        pages = getattr(self, 'page_prices', {})
        for line in (text or '').splitlines():
            bare = re.sub(r'https?://\S+|\(\s*\)', ' ', line)
            # the line links to a page this run had open that showed this price: it is that page's price
            own = set().union(*[pages.get(self.link_key(u.group(0)), set()) for u in self.URL.finditer(line)])
            for m in self.PRICE.finditer(bare):
                v = norm(m)
                if v not in seen or m.group(0) in out or v in own: continue
                mine = self.words(bare)
                if len(mine) < 2: continue                     # nothing to compare (a bare total, a short label)
                best = max((len(mine & self.words(near)) for l, near in lines_read if any(norm(x) == v for x in self.PRICE.finditer(l))), default=0)
                if best < min(2, len(mine)): out.append(f'{m.group(0)} (that price was for something else)')
        return out

    STOP = set('the and for with from that this your you are was has have its out per pcs set new sale each item items gift gifts '
               'ideas idea price prices store stores walmart amazon target etsy ebay costs cost only just more less women womens men '
               'mens best great deal deals free shipping rated reviews review star stars'.split())

    URL = re.compile(r'(?:https?://|www\.)[^\s|<>"\'\])]+|\b[a-z0-9-]+(?:\.[a-z0-9-]+)*\.(?:com|net|org|io|gov|edu)/[^\s|<>"\'\])]+', re.I)

    @staticmethod
    def link_key(u):
        """A link reduced to host + path, so the same page compares equal with or without https://, www., a trailing
        slash or tracking (?ref=...)."""
        u = re.sub(r'^[a-z]+://', '', u.strip().rstrip('.,;:'), flags=re.I)
        u = re.sub(r'^www\.', '', u, flags=re.I)
        u = re.split(r'[?#]', u, 1)[0].rstrip('/')
        host, _, path = u.partition('/')
        return host.lower() + ('/' + path if path else '')

    def unseen_links(self, text):
        """Links in text that are not a page this run had open, nor in anything it read or the request. A link copied
        wrong (a digit dropped) sends the person to the wrong page or none, so these are refused like unread prices."""
        if not self.looked_up: return []
        seen = {self.link_key(u) for u in self.urls}
        seen |= {self.link_key(m.group(0)) for t in self.seen + [self.a.task] for m in self.URL.finditer(str(t))}
        out = []
        for m in self.URL.finditer(text or ''):
            k = self.link_key(m.group(0))
            if '/' not in k: continue                          # a bare site name, not a page
            if k not in seen and m.group(0) not in out: out.append(m.group(0))
        return out

    def unseen_note(self, links, where):
        self.io.emit('fail', f'refused: links it never had open ({", ".join(links[:3])})')
        recent = '\n'.join('  ' + u for u in self.urls[-8:]) or '  (none yet)'
        return (f'NOT accepted: this {where} has links that are not a page you had open: {", ".join(links[:5])}. '
                f'Copy links exactly from the pages you opened. The page addresses you had open most recently:\n{recent}')

    WANT = re.compile(r'\bup to (\d{1,3})\b|\b(?:check|open|look at|go through|compare|find|list)\s+(?:at least\s+)?(\d{1,3})\b', re.I)
    EXHAUSTED = re.compile(r'no more|no other|only (?:found|saw|\d+|one|two|three|four|five|a few)|end of the (?:results|list)|'
                           r'nothing else|there (?:are|were) only|that(?:\'s| is| was) all|all (?:of )?the (?:matching )?results', re.I)

    def short_coverage(self, text):
        """The request asks for up to N (listings, results, items) and this run opened far fewer, without saying there were
        no more: it is quitting early (seen 2026-12-09: 1 Prius of "up to 15", after going round three listings). Turned
        back at most twice."""
        m = self.WANT.search(self.a.task or '')
        if not m or self.short_refused >= 2 or self.EXHAUSTED.search(text or ''): return ''
        want = int(m.group(1) or m.group(2))
        got = len(self.opened)
        if want < 3 or not self.looked_up or got >= want: return ''
        self.short_refused += 1
        return f'the request asks for up to {want}, and you opened {got} so far'

    def words(self, s):
        return {w for w in re.findall(r'[a-z][a-z0-9-]{2,}', s.lower()) if w not in self.STOP}

    def unread_note(self, bad, what):
        self.io.emit('fail', f'refused: prices it never read ({", ".join(bad[:6])})')
        return (f'NOT accepted: this {what} has prices that are not what you read for that item: {", ".join(bad[:10])}. '
                'Never make up a product or a price. Use only products and prices exactly as a page or search showed them '
                '(search again if you need to), or leave that item out.')

    async def sign_in(self, n, text, el, tgt, dec):
        io = self.io
        name, _, want = (text or '').strip().partition(':')
        if not el: return f'sign_in needs target = the number of the user-name or password box in the latest look (there is no element {tgt})'
        label = f'{el["name"]} {el["group"]}'
        if ONE_TIME.search(label):
            ans = io.ask('ask', f'This box wants a code or card details ("{el["name"][:50]}"). Please type it yourself, then answer "done".', ['done'])
            return 'the person typed it themselves' if ans is not None else ('gave_up', 'A code is needed and nobody answered.')
        button = SSO_BUTTON.match(el.get('name', ''))
        if button: return await self.sign_in_account(button.group(4), el)
        saved = any(l['name'].lower() == name.strip().lower() for l in getattr(self, 'logins', None) or [])
        if SSO_PROVIDER.match(name) and not saved and el.get('ctrl') not in ('Edit', 'ComboBox', 'Document'):
            return await self.sign_in_account(name, el)
        if BROWSER_PM.match(name):
            return await self.sign_in_browser(el)
        login = next((l for l in getattr(self, 'logins', None) or [] if l['name'].lower() == name.strip().lower()), None)
        if not login:
            return (f'there is no saved sign-in called "{name}". Saved: ' + (', '.join(l['name'] for l in self.logins) if getattr(self, 'logins', None) else 'none')
                    + '. ask_user to type it, or to save one with tools\\logins.bat.')
        field = want.strip().lower() if want.strip().lower() in ('user', 'password') else ('password' if SECRET.search(label) else 'user')
        what = f'fill in the {"password" if field == "password" else "user name"} of the saved sign-in "{login["name"]}" into {el["ctrl"]} "{el["name"][:60]}"'
        if login.get('ask'):
            verdict, extra = self.approve(what, 'it uses your saved sign-in', f'sign_in|{login["name"]}|{field}')
            if verdict == 'no': io.emit('fail', f'Not done: {extra}'); return f'NOT done: {extra}. Ask the person to sign in themselves.'
            if verdict == 'instead': return f'NOT done; the person says instead: {extra}'
        if io.stopped(): return ('stopped', 'Stopped by you.')
        io.emit('act', what, action='sign_in')
        try:
            r = await self.hcall('type_login', 60, name=login['name'], field=field, x=el['x'], y=el['y'], enter=bool(dec.get('enter')))
        except Exception as e:
            io.emit('fail', str(e))
            return (f'NOT filled in: {e} Do not type it, paste it or look for it any other way. If this is the right site, '
                    'ask_user to sign in themselves.')
        io.emit('ok', f'filled in ({r.get("how")}, {r.get("place")})')
        self.steps.append({'action': 'sign_in', 'name': login['name'], 'field': field, 'target': f'{el["ctrl"]} "{el["name"][:60]}"', 'enter': bool(dec.get('enter'))})
        await self.settle()
        return f'filled in the {field}.\n' + await self.look()

    async def sign_in_account(self, provider, el):
        """Sign in with an account the person already has: a "Sign in with Google" (Microsoft, Apple, GitHub, Facebook)
        button on a web page, or "Sign in with your browser" in a program, which hands the sign-in to the web browser.
        The person says yes first; the sign-in page that opens must belong to that provider (a look-alike page is
        refused); the agent may then pick the account, and a permissions page (Allow, Continue) is asked again.
        Passwords and codes never pass through here: the browser's password manager or the person fills them."""
        io = self.io
        prov = (provider or 'browser').strip().lower()
        prov = 'browser' if prov in ('browser', 'web browser', 'browser handoff', 'account') else prov
        try: site = await self.hcall('browser_site', 20)
        except Exception as e: return f'NOT done: could not tell which window is in front ({e}).'
        if site.get('browser'):
            origin = site.get('host') or ''
            if not site.get('secure'): return f'NOT done: this page ({origin or "address unreadable"}) is not a secure https page. Do not sign in here; ask_user.'
        else:
            origin = getattr(self, 'front_app', '') or site.get('app') or 'this program'
        label = 'your web browser' if prov == 'browser' else f'your {prov.title()} account'
        what = f'sign in to {origin} with {label} (clicks "{el["name"][:50]}")'
        verdict, extra = self.approve(what, f'{origin} gets your name and email from {label}, and it signs you in',
                                      f'account|{prov}|{origin}')
        if verdict == 'no': io.emit('fail', f'Not done: {extra}'); return f'NOT signed in: {extra}. Do not try another way; ask_user or finish.'
        if verdict == 'instead': return f'NOT done; the person says instead: {extra}'
        if io.stopped(): return ('stopped', 'Stopped by you.')
        io.emit('act', what, action='sign_in')
        try: await self.hcall('click', 20, x=el['x'], y=el['y'])
        except Exception as e: return f'NOT done: could not click "{el["name"][:40]}" ({e}).'
        hosts = SSO_HOSTS.get(prov, set())
        seen = ''
        for _ in range(40):                                  # up to 20 s for the sign-in page to open
            if io.stopped(): return ('stopped', 'Stopped by you.')
            await asyncio.sleep(0.5)
            try: now_site = await self.hcall('browser_site', 20)
            except Exception: continue
            if not now_site.get('browser') or not now_site.get('host'): continue
            seen = now_site['host']
            if seen in hosts or (prov == 'browser' and seen != origin): break   # else still on the page: it may redirect yet
        self.steps.append({'action': 'sign_in', 'name': prov, 'site': origin, 'target': f'{el["ctrl"]} "{el["name"][:60]}"'})
        if prov == 'browser':
            if not seen:
                return ('Clicked; no browser page came to the front. The program may be waiting for the browser: look, and if a '
                        'browser window is open behind, switch_to it. If nothing opened, ask_user.\n' + await self.look())
            if not now_site.get('secure'): self.account = None; return f'NOT continuing: the browser opened {seen}, which is not https. ask_user.'
            hosts = {seen} | set().union(*SSO_HOSTS.values())
        elif seen not in hosts:
            if seen == origin or not seen:
                return (f'Clicked; {prov.title()}\'s sign-in page did not come up (you may already be signed in, or it opened behind). '
                        'Look at the screen to see which.\n' + await self.look())
            self.account = None
            io.emit('fail', f'refused: the sign-in page is {seen}, not {prov.title()}\'s')
            return (f'NOT continuing: the page that opened is {seen}, which is not {prov.title()}\'s sign-in page '
                    f'({", ".join(sorted(hosts))}). It could be a look-alike. Type nothing there; ask_user.')
        self.account = {'provider': prov, 'origin': origin, 'hosts': hosts, 'until': time.time() + 600}
        io.emit('ok', f'{seen} is open for signing in to {origin}')
        await self.settle()
        return (f'{seen} is open. If it lists accounts, click the person\'s account. If it asks for a password, use sign_in '
                'with text "browser" (or a saved sign-in); never type one. Codes and "Verify it\'s you" prompts: ask_user. '
                'Clicking Allow or Continue on a permissions page is shown to the person first.\n' + await self.look())

    async def consent_gate(self, el):
        """A click on Allow / Continue / Authorize on the provider's page during a sign-in this run started: the person
        sees it first (a permissions page can give an app more than a sign-in). "Continue" and "Confirm" only count when
        the page talks about access or permissions. '' = not a permissions click; True = the person said yes."""
        acc = self.account
        if time.time() > acc['until']: self.account = None; return ''
        try: site = await self.hcall('browser_site', 20)
        except Exception: return ''
        host = site.get('host') or ''
        if not site.get('browser') or host not in acc['hosts']: return ''
        if re.match(r'\s*(continue|confirm)\b', el['name'], re.I) and not any(
                ACCESS_ASK.search(e.get('name', '')) for e in getattr(self, 'els', None) or []): return ''
        what = f'click "{el["name"][:40]}" on {host}: lets {acc["origin"]} use your {acc["provider"].title()} account as that page lists'
        verdict, extra = self.approve(what, 'a permissions page can give an app or site access to your account, not just a sign-in',
                                      f'consent|{acc["provider"]}|{acc["origin"]}')
        if verdict == 'yes': return True
        if verdict == 'instead': return f'NOT done; the person says instead: {extra}'
        self.io.emit('fail', f'Not done: {extra}')
        return f'NOT allowed: {extra}. Do not click it another way. Close the sign-in or ask_user.'

    async def sign_in_browser(self, el):
        """Sign in with the browser's own password manager (Google Password Manager in Chrome, Edge's in Edge). The
        person picks the saved login in the browser's list, which is their OK inside the password manager itself; the
        browser fills the boxes. Nothing here reads, sees, copies or types the password."""
        io = self.io
        try: site = await self.hcall('browser_site', 20)
        except Exception as e: return f'NOT done: could not tell which page is in front ({e}).'
        if not site.get('browser'):
            return (f'NOT done: the window in front is {site.get("app") or "not a browser"}, and only a browser\'s password manager can '
                    'fill a sign-in this way. For a program, use a saved sign-in (tools\\logins.bat) or ask_user to sign in.')
        host = site.get('host') or ''
        if not site.get('secure'):
            return f'NOT done: this page ({host or "address unreadable"}) is not a secure https page. Do not sign in here; ask_user.'
        io.emit('act', f'open the browser\'s saved sign-ins for {host}', action='sign_in')
        try: await self.hcall('click', 20, x=el['x'], y=el['y'])
        except Exception as e: return f'NOT done: could not click the user-name box ({e}).'
        ans = io.ask('ask', f'Sign-in page for {host}: please choose your saved login in the browser\'s list (approve Windows Hello if it '
                            'asks) so the browser fills it in. OCC never sees the password. Answer "done" when the boxes are filled.', ['done', 'no'])
        if ans is None: return ('gave_up', f'Signing in to {host} needs you to choose the saved login in the browser, and nobody answered.')
        if not re.match(r'\s*(done|yes|y|ok|filled)\b', ans, re.I): return f'NOT signed in: the person answered "{ans}". Do not try another way.'
        self.steps.append({'action': 'sign_in', 'name': 'browser', 'site': host, 'target': f'{el["ctrl"]} "{el["name"][:60]}"'})
        io.emit('ok', f'the browser filled the sign-in for {host}')
        await self.settle()
        return (f'The browser\'s password manager filled the sign-in for {host}. Now click the page\'s Sign in / Log in button. '
                'Do not type into the password box.\n' + await self.look())

    def finish(self, outcome, text):
        if outcome == 'stopped':                                   # say what stopped it, so a stop nobody meant is easy to find
            why = getattr(self.io.watch, 'why', '') or ('a stop file' if os.path.exists(os.path.join(self.io.dir, 'stop')) else '')
            if why and why not in text: text = f'{text.rstrip(".")} ({why}).'
        self.outcome, self.answer = outcome, text
        kind = {'done': 'done', 'stopped': 'stopped'}.get(outcome, 'gave_up')
        if outcome != 'done': self.io.emit(kind, text)
        state = {'outcome': outcome, 'answer': text, 'task': self.a.task, 'model': self.m.name, 'ran_on': getattr(self, 'where', ''),
                 'model_note': getattr(self.m, 'note', ''), 'steps': self.steps,
                 'questions': self.qa, 'max_risk': self.max_risk, 'allowed': sorted(self.allowed), 'notes': self.notes_added,
                 'learned': self.a.learned or '', 'time': now()}
        with open(os.path.join(self.dir, 'state.json'), 'w', encoding='utf-8') as f: json.dump(state, f, indent=1)
        self.io.emit('end', text, outcome=outcome, steps=len(self.steps), can_save=bool(outcome == 'done' and self.steps and not self.a.learned and not self.macro))
        return outcome


SAVED_OUT = re.compile(r'The whole output is saved in (.+?): read the part')


def clip(out, head=2400, tail=2000, keep=''):
    """Long output: keep the start and the end, and say what was cut and how to read it (it used to keep only the end).
    keep = a file to save the whole output in when some of it is cut, so nothing is lost: the agent reads the part it
    needs from there instead of running the command again."""
    out = (out or '').strip()
    if len(out) <= head + tail + 200: return out or '(no output)'
    cut = out[head:-tail]
    saved = ''
    if keep:
        try:
            os.makedirs(os.path.dirname(keep) or '.', exist_ok=True)
            with open(keep, 'w', encoding='utf-8') as f: f.write(out + '\n')
            saved = keep
        except Exception: saved = ''
    if saved:
        how = (f'The whole output is saved in {saved}: read the part you need from there (Select-String -Path "{saved}" '
               f'-Pattern <words>, or Get-Content "{saved}" | Select-Object -Skip <n> -First 80) instead of running it again')
    else:
        how = ('To read a long file, read it in parts: Get-Content <file> | Select-Object -Skip <n> -First 80, or Select-String '
               'for the lines you need')
    return out[:head] + f'\n... ({cut.count(chr(10)) + 1} lines / {len(cut)} characters in the middle not shown. {how}) ...\n' + out[-tail:]

PLAYBOOK_ACTS = ('shell', 'python', 'write_file', 'append_file', 'use_task')


def compile_playbook(state):
    """A finished run as a playbook (playbook.json): its steps as fixed commands, replayed without the model (asked
    2026-12-22, the Agent Workflow Memory idea done in code). Only runs made of commands, files and ready-made tasks
    qualify: screen steps and sign-ins depend on what the screen shows, so those runs stay recipes for the agent.
    Each step's after-check is its own result (exit 0, the file written, the task finished); its risk is checked again
    when it runs, exactly as for the agent. None = this run can't be a playbook."""
    steps = state.get('steps') or []
    if not steps or any(st.get('action') not in PLAYBOOK_ACTS for st in steps): return None
    out = []
    for st in steps:
        a = st['action']
        if a in ('write_file', 'append_file') and st.get('text') is None: return None     # content too big to keep
        step = {'label': describe({'action': a, 'text': st.get('text') or '', 'path': st.get('path') or '', 'task': st.get('task') or '',
                                   'params': [{'name': k, 'value': v} for k, v in (st.get('params') or {}).items()]})[:120],
                'action': a, 'risk': 'auto'}
        for k in ('text', 'path', 'task', 'params'):
            if st.get(k) not in (None, '', {}): step[k] = st[k]
        out.append(step)
    return {'version': 1, 'request': state.get('task', ''), 'made': datetime.date.today().isoformat(), 'steps': out}


def load_playbook(folder):
    """playbook.json in a task folder, checked: a list of steps of the known kinds. None when there is none or it's wrong."""
    f = os.path.join(folder or '', 'playbook.json')
    if not folder or not os.path.exists(f): return None
    try:
        with open(f, encoding='utf-8-sig') as fh: pb = json.load(fh)
    except Exception: return None
    steps = pb.get('steps') if isinstance(pb, dict) else None
    if not steps or not all(isinstance(x, dict) and x.get('action') in PLAYBOOK_ACTS for x in steps): return None
    return pb


def match_task(request, tasks):
    """(task, params) when a short request plainly names one ready-made task, else None. Plainly: its id or title,
    or two of its keywords with at least one that no other task has, and more than any other task. Never a task that
    can't be undone (unless it is a playbook, which asks before each step that can't be), one that is a recorded macro, a request that asks for more than the task (and, then, commas),
    or one whose needed settings the request doesn't give. A setting with a fixed list of values (game =
    minesweeper|solitaire|skifree) is filled from the request's words; the rest keep their defaults."""
    req = (request or '').strip().lower()
    words = re.findall(r"[a-z0-9][a-z0-9+'-]*", req)
    if not words or len(words) > 12 or re.search(r'[,;:]|\b(and|then|after|also|plus|email|send|tell|save|write|report)\b', req):
        return None
    wset = set(words)
    owners = {}
    for t in tasks or []:
        for k in {str(x).lower() for x in t.get('keywords') or []}: owners.setdefault(k, set()).add(t['id'])
    scored = []
    for t in tasks or []:
        if (t.get('risk') == 'irreversible' and not t.get('playbook')) or t.get('macro'): continue   # a playbook asks at each such step
        named = t['id'].lower() in req or (t.get('title') and t['title'].lower() in req)
        keys = {str(x).lower() for x in t.get('keywords') or []} & wset
        own = {k for k in keys if owners.get(k) == {t['id']}}
        if named or (len(keys) >= 2 and own): scored.append((100 if named else len(keys) + len(own), t))
    if not scored: return None
    scored.sort(key=lambda x: -x[0])
    if len(scored) > 1 and scored[1][0] >= scored[0][0]: return None
    task, params = scored[0][1], {}
    for p in task.get('params') or []:
        m = re.fullmatch(r'\^\(([a-z0-9|_ -]+)\)\??\$', p.get('pattern') or '')
        val = ''
        if m: val = next((v for v in m.group(1).split('|') if v and v in wset), '')
        if not val and p.get('required') and not p.get('default'): return None
        params[p['name']] = val or (p.get('default') or '')
    return task, params


def task_answer(out):
    """A ready-made task's own result lines, as the answer: what it printed after its summary heading, or its last
    few lines, without the plan header, commands and the bare "Result: ok"."""
    body = re.sub(r'^exit \d+\n', '', out or '')
    lines = [l.strip() for l in body.splitlines() if l.strip() and not l.lstrip().startswith(('>', 'PLAN', 'Result: ok'))]
    if not lines: return ''
    for i, l in enumerate(lines):
        if re.match(r'(demo )?summary\b', l, re.I): lines = lines[i + 1:] or lines; break
    return ' '.join(lines[-4:])[:600]


def describe(dec, el=None, task=None):
    act, text = dec.get('action'), str(dec.get('text') or '')
    short = text if len(text) < 140 else text[:137] + '...'
    if act == 'shell': return f'run: {short}'
    if act == 'python': return f'run a Python script ({len(text.splitlines())} lines)'
    if act == 'write_file': return f'write the file {dec.get("path")}'
    if act == 'append_file': return f'add to the file {dec.get("path")}'
    if act == 'use_task':
        ps = ', '.join(f'{x.get("name")}={x.get("value")}' for x in dec.get('params') or [])
        return f'use the task "{(task or {}).get("title", dec.get("task"))}"' + (f' ({ps})' if ps else '')
    what = f'{el["ctrl"]} "{el["name"][:60]}"' if el else (f'#{dec.get("target")}' if dec.get('target') else '')
    return {'click': f'click {what}', 'double_click': f'double-click {what}', 'right_click': f'right-click {what}',
            'type': f'type "{short}"' + (f' into {what}' if what else '') + (' and press Enter' if dec.get('enter') else ''),
            'key': f'press {short}', 'scroll': f'scroll {short or "down"} {what}', 'open_app': f'open {short}', 'switch_to': f'switch to "{short}"',
            'look': 'look at the screen', 'wait': f'wait {short}s', 'sign_in': f'fill in the saved sign-in "{short}"' + (f' into {what}' if what else '')}.get(act, f'{act} {short}')


# ---- earlier runs --------------------------------------------------------------------------------------------------
RUN_STOP = {'the', 'and', 'for', 'what', 'with', 'this', 'that', 'from', 'are', 'was', 'were', 'run', 'runs', 'did', 'last',
            'time', 'before', 'earlier', 'when', 'how', 'you', 'can', 'any', 'all', 'about', 'into', 'out', 'has', 'had'}
OUTCOME_WORDS = {'done': 'done finished', 'gave_up': 'gave up failed', 'failed': 'failed', 'stopped': 'stopped',
                 'interrupted': 'interrupted failed restart'}


def search_runs(query, n=5, logs=None, skip='', limit=400):
    """Earlier agent runs on this PC that match the words: their request, answer, commands, files and errors, read
    from each run's state.json and events.jsonl. Newest first among equals. Read-only."""
    logs = logs or LOGS
    words = [w for w in dict.fromkeys(re.findall(r'[a-z0-9][a-z0-9._-]{2,}', (query or '').lower())) if w not in RUN_STOP]
    if not words: return []
    need = max(1, (len(words) + 1) // 2)
    skip = os.path.abspath(skip).lower() if skip else ''
    try: names = sorted((d for d in os.listdir(logs) if os.path.isdir(os.path.join(logs, d))), reverse=True)[:limit]
    except Exception: return []
    found = []
    for d in names:
        full = os.path.join(logs, d)
        if skip and os.path.abspath(full).lower() == skip: continue
        st = {}
        try:
            with open(os.path.join(full, 'state.json'), encoding='utf-8') as f: st = json.load(f)
        except Exception:
            try:
                with open(os.path.join(full, 'request.txt'), encoding='utf-8-sig') as f: st = {'task': f.read().strip()}
            except Exception: pass
        lines = []
        try:
            with open(os.path.join(full, 'events.jsonl'), encoding='utf-8', errors='replace') as f:
                for i, raw in enumerate(f):
                    if i >= 3000: break
                    try: e = json.loads(raw)
                    except Exception: continue
                    k = e.get('kind')
                    if k == 'start' and not st.get('task'): st['task'] = e.get('text', '')
                    elif k == 'end' and not st.get('outcome'): st['outcome'], st['answer'] = e.get('outcome', ''), e.get('text', '')
                    elif k in ('act', 'fail', 'error', 'say'):
                        t = ' '.join(str(x) for x in (e.get('text'), e.get('detail')) if x)
                        if t: lines.append(({'act': 'did', 'say': 'they said'}.get(k, k), ' '.join(t.split())[:300]))
        except Exception: pass
        task, answer, outcome = str(st.get('task') or ''), str(st.get('answer') or ''), str(st.get('outcome') or 'unfinished')
        hay = ' '.join([task, answer, OUTCOME_WORDS.get(outcome, outcome)] + [t for _, t in lines] +
                       [json.dumps(s, ensure_ascii=False) for s in st.get('steps') or []]).lower()
        hits = [w for w in words if w in hay]
        if len(hits) < need: continue
        score = len(hits) + sum(1 for w in hits if w in task.lower())
        match = [f'{k}: {t[:160]}' for k, t in lines if any(w in t.lower() for w in hits)][:3]
        m_ = re.match(r'(\d{4})(\d{2})(\d{2})-(\d{2})(\d{2})', d)
        when = f'{m_.group(1)}-{m_.group(2)}-{m_.group(3)} {m_.group(4)}:{m_.group(5)}' if m_ else str(st.get('time') or '')[:16]
        found.append({'score': score, 'when': when, 'task': task, 'outcome': outcome, 'answer': answer, 'match': match, 'dir': full})
    found.sort(key=lambda r: -r['score'])                      # stable: newest first among equals
    return found[:n]


def format_runs(found, query=''):
    if not found: return f'No earlier run on this PC matches "{query}".'
    out = [f'EARLIER RUNS matching "{query}" (closest first):']
    for i, r in enumerate(found, 1):
        out.append(f'{i}. {r["when"]}, {r["outcome"]}: "{r["task"][:160]}"')
        if r['answer']: out.append(f'   answer: {" ".join(r["answer"].split())[:300]}')
        out += [f'   {m}' for m in r['match']]
        out.append(f'   log: {r["dir"]}')
    out.append('What these runs found may be out of date: check anything you pass on.')
    return '\n'.join(out)


# ---- notes and learned tasks ---------------------------------------------------------------------------------------
def load_notes(task, n=8):
    try: rows = [json.loads(l) for l in open(NOTES, encoding='utf-8') if l.strip()]
    except Exception: return []
    words = set(re.findall(r'[a-z0-9]{3,}', task.lower()))
    def score(r): return len(words & set(re.findall(r'[a-z0-9]{3,}', (r.get('text', '') + ' ' + r.get('task', '')).lower())))
    return [r['text'] for r in sorted(rows, key=lambda r: -score(r))[:n] if score(r)]


def similar_learned(task, n=2):
    """Saved tasks (journeys/learned-*) that sound like this request: their recipes go into the prompt."""
    words = set(re.findall(r'[a-z0-9]{3,}', task.lower())) - {'the', 'and', 'for', 'what', 'tell', 'with', 'this', 'that', 'from', 'are', 'which', 'most', 'can', 'you'}
    found = []
    try: dirs = [d for d in os.listdir(JOURNEYS) if d.startswith('learned-')]
    except Exception: return []
    for d in dirs:
        try:
            with open(os.path.join(JOURNEYS, d, 'journey.json'), encoding='utf-8-sig') as f: j = json.load(f)
        except Exception: continue
        if not j.get('learned'): continue
        hay = set(re.findall(r'[a-z0-9]{3,}', ' '.join([j.get('title', ''), ' '.join(j.get('keywords') or []), j['learned'].get('request', '')]).lower()))
        score = len(words & hay)
        if score >= 2: found.append((score, j))
    return [j for _, j in sorted(found, key=lambda x: -x[0])[:n]]


def save_note(text, task):
    os.makedirs(LOGS, exist_ok=True)
    with open(NOTES, 'a', encoding='utf-8') as f:
        f.write(json.dumps({'time': now(), 'text': text[:300], 'task': task[:200]}, ensure_ascii=False) + '\n')


GENERALIZE = {'type': 'object', 'required': ['title', 'blurb', 'keywords', 'params', 'template', 'recipe'],
              'properties': {'title': {'type': 'string'}, 'blurb': {'type': 'string'},
                             'keywords': {'type': 'array', 'items': {'type': 'string'}},
                             'params': {'type': 'array', 'items': {'type': 'object', 'required': ['name', 'description', 'example'],
                                        'properties': {'name': {'type': 'string'}, 'description': {'type': 'string'}, 'example': {'type': 'string'}}}},
                             'template': {'type': 'string'},
                             'recipe': {'type': 'array', 'items': {'type': 'string'}}}}


def save_learned(state, model):
    steps = '\n'.join('- ' + json.dumps({k: v for k, v in s.items() if v}, ensure_ascii=False)[:300] for s in state['steps'])
    qa = '\n'.join(f'- Q: {q["q"]} A: {q["a"]}' for q in state['questions'])
    user = (f'REQUEST: {state["task"]}\nSTEPS THAT WORKED:\n{steps}\nQUESTIONS AND ANSWERS:\n{qa or "(none)"}\nRESULT: {state["answer"][:600]}\n\n'
            'Turn this into a reusable task. title: short, starts with a verb. blurb: one sentence. keywords: 4-10 words people '
            'would use. params: only the parts that would change next time (a drive, a file, a host, a name), 0-3 of them, name in '
            'lower_case; example = the value from this request. template: the request rewritten with {name} where each param goes. '
            'recipe: the steps in plain words, 3-10 lines, general enough to follow again (include the exact commands that worked).')
    g = model.json('You turn a finished computer task into a reusable task description. Plain, short, accurate.', user, GENERALIZE, tokens=1200)
    params = []
    for p in (g.get('params') or [])[:3]:
        name = re.sub(r'[^a-z0-9_]', '', str(p.get('name', '')).lower())[:20]
        if re.match(r'^[a-z][a-z0-9_]*$', name) and '{' + name + '}' in g.get('template', ''):
            params.append({'name': name, 'description': str(p.get('description', ''))[:120], 'required': False,
                           'default': str(p.get('example', ''))[:200]})
    template = g.get('template') or state['task']
    for p in params: template = template.replace('{' + p['name'] + '}', '{param:' + p['name'] + '}')
    template = re.sub(r'\s+', ' ', re.sub(r'\{(?!param:)[^}]*\}', '', template)).strip()
    title = (g.get('title') or state['task'])[:70]
    slug = re.sub(r'[^a-z0-9]+', '-', title.lower()).strip('-')[:40] or 'task'
    d = os.path.join(JOURNEYS, f'learned-{slug}'); k = 2
    while os.path.exists(d): d = os.path.join(JOURNEYS, f'learned-{slug}-{k}'); k += 1
    risk = {'none': 'read', 'changes_something': 'reversible', 'cannot_undo': 'irreversible'}.get(state.get('max_risk'), 'reversible')
    recipe = [str(s)[:300] for s in (g.get('recipe') or [])][:10] or [json.dumps(s)[:200] for s in state['steps']]
    defaults = {p['default'].strip().lower() for p in params}
    j = {'id': os.path.basename(d), 'title': title, 'blurb': (g.get('blurb') or '')[:160],
         'description': f'{g.get("blurb", "")} Learned on {datetime.date.today()} from: "{state["task"]}".',
         'keywords': [str(x)[:30] for x in (g.get('keywords') or [])][:10], 'risk': risk,
         'platforms': ['windows' if WIN else 'macos' if sys.platform == 'darwin' else 'linux'],   # where it was worked out
         'summary': recipe[:6], 'params': params,
         'learned': {'request': state['task'], 'template': template, 'recipe': recipe,
                     'answers': [q for q in state['questions'] if q['a'].strip().lower() not in defaults and q['q'] != '(correction)'],
                     'approved': sorted(x for x in state.get('allowed', []) if '{' not in x), 'model': model.name,
                     'date': datetime.date.today().isoformat(), 'notes': state.get('notes', [])},
         'commands': [{'ps': 'skills\\figure-it-out.ps1', 'args': {'Task': template, 'Learned': '{journey}'}}]}
    j['learned']['has_params'] = bool(params)
    os.makedirs(d)
    with open(os.path.join(d, 'journey.json'), 'w', encoding='utf-8') as f: json.dump(j, f, indent=2, ensure_ascii=False)
    pb = compile_playbook(state) if not params else None      # settings to fill in: the agent follows the recipe instead
    if pb:
        with open(os.path.join(d, 'playbook.json'), 'w', encoding='utf-8') as f: json.dump(pb, f, indent=2, ensure_ascii=False)
        j['playbook'] = len(pb['steps'])
    return j


DRAFT = {'type': 'object', 'required': ['title', 'describe', 'caveats', 'params', 'keywords'],
         'properties': {'title': {'type': 'string'}, 'describe': {'type': 'string'},
                        'caveats': {'type': 'array', 'items': {'type': 'string'}},
                        'params': {'type': 'array', 'items': {'type': 'object', 'required': ['step', 'name', 'description'],
                                   'properties': {'step': {'type': 'integer'}, 'name': {'type': 'string'}, 'description': {'type': 'string'}}}},
                        'keywords': {'type': 'array', 'items': {'type': 'string'}}}}


def draft_macro(d, url, wanted=''):
    """A fresh recording -> a first draft of its description, caveats and settings, for the person to correct.
    The waits the recording saw become caveats by themselves; the model only words things."""
    with open(os.path.join(d, 'macro.json'), encoding='utf-8-sig') as f: m = json.load(f)
    steps = m.get('steps') or []
    typed = [(i, st) for i, st in enumerate(steps, 1) if st.get('do') == 'type' and st.get('text')]
    seen = []
    for i, st in enumerate(steps, 1):
        t = st.get('target') or {}
        what = f'"{t.get("name") or (t.get("anchor") or {}).get("name") or t.get("type", "it")}"'
        if float(st.get('gap') or 0) >= 2.5:
            seen.append(f'Step {i}: {what} took about {st["gap"]:.0f}s to be ready when recorded; it waits up to {st.get("wait", 8)}s.')
        if st.get('do') == 'type_secret': seen.append(f'Step {i}: a password goes into {what}; you will be asked to type it.')
        if st.get('do') == 'click' and not (t.get('name') or t.get('aid')) and not (t.get('anchor') or {}).get('name'):
            seen.append(f'Step {i}: the thing clicked has no name; it is found by its picture or its place in the window.')
    draft = {'title': 'Recorded task', 'describe': '', 'caveats': seen, 'keywords': [],
             'params': [{'step': i, 'name': '', 'description': '', 'value': st['text']} for i, st in typed], 'model': ''}
    try:
        model = Model(url, wanted)
        user = (f'RECORDED STEPS:\n{macro_steps_text(m)}\n\nWHAT THE RECORDING NOTICED:\n' + ('\n'.join(seen) or '(nothing)') +
                '\n\nWrite: title (short, starts with a verb); describe (2-3 sentences: what this does and what it is for, plainly); '
                'caveats (things that can go differently next time: slow windows, boxes that move, things to check first; 0-5); '
                'params: which typed steps hold a value that changes each time (a name, an address, a number, a message), '
                'with a lower_case name and a short description; keywords (4-8 words someone would use to ask for it).')
        g = model.json('You describe a recorded computer task so another person (and a computer) can repeat it reliably. Plain and short.',
                       user, DRAFT, tokens=1200)
        draft['model'] = model.name
        draft['title'] = (g.get('title') or draft['title'])[:70]
        draft['describe'] = (g.get('describe') or '')[:600]
        draft['caveats'] = seen + [str(c)[:200] for c in (g.get('caveats') or [])[:5] if str(c).strip()]
        draft['keywords'] = [str(k)[:30] for k in (g.get('keywords') or [])[:8]]
        want = {int(p.get('step') or 0): p for p in g.get('params') or []}
        for p in draft['params']:
            q = want.get(p['step'])
            if q:
                p['name'] = re.sub(r'[^a-z0-9_]', '', str(q.get('name', '')).lower())[:20]
                p['description'] = str(q.get('description', ''))[:120]
    except SystemExit as e:
        draft['error'] = f'No model to describe it ({e.code}); fill it in yourself.'
    except Exception as e:
        draft['error'] = f'The model could not describe it ({e}); fill it in yourself.'
    with open(os.path.join(d, 'draft.json'), 'w', encoding='utf-8') as f: json.dump(draft, f, indent=1, ensure_ascii=False)
    return 0


# ---- main ----------------------------------------------------------------------------------------------------------
async def run_agent(a):
    run_dir = a.run_dir or os.path.join(LOGS, datetime.datetime.now().strftime('%Y%m%d-%H%M%S-') +
                                        re.sub(r'[^a-z0-9]+', '-', a.task.lower())[:40].strip('-'))
    # Full path: script steps run from their own folder, so a relative --run-dir made "step01.ps1 does not exist" (2026-12-08).
    run_dir = os.path.abspath(run_dir)
    os.makedirs(run_dir, exist_ok=True)
    rq = os.path.join(run_dir, 'request.txt')
    if not os.path.exists(rq):
        with open(rq, 'w', encoding='utf-8') as f: f.write(a.task)          # the page lists runs by their request
    io_ = IO(a.ui, run_dir, voice=a.voice)
    try:
        model = Model(a.ollama, a.model, a.ctx)
    except SystemExit as e:
        if not a.macro:
            io_.emit('error', str(e.code)); io_.emit('end', str(e.code), outcome='failed', steps=0, can_save=False); return 3
        model = NoModel(str(e.code)); a.unattended = True     # a recording replays without a model; it just can't step in
    agent = Agent(a, model, io_, run_dir)
    try:
        outcome = await agent.run()
    except Exception as e:
        io_.emit('error', f'The agent crashed: {e}', trace=traceback.format_exc()[-3000:])
        agent.finish('failed', f'The agent crashed: {e}'); outcome = 'failed'
    finally:
        if agent.hands: agent.hands.close()
        if agent.errlog: agent.errlog.close()
    if a.macro and a.log_journey: log_macro_run(agent, outcome)
    if a.ui == 'console': console_wrapup(agent, io_, run_dir)
    if outcome == 'done' and agent.macro and agent.macro_note: return 6        # done, but the agent had to finish a step
    return {'done': 0, 'stopped': 2}.get(outcome, 1)


def log_macro_run(agent, outcome):
    """The task's track record (logs/journeys.jsonl, as ask.ps1 writes it): a clean replay earns trust; one the agent had
    to finish, or that failed, starts the streak again."""
    o = 'ok' if outcome == 'done' and not agent.macro_note else ('failed (finished by the agent)' if outcome == 'done' else
                                                                  'cancelled: stopped' if outcome == 'stopped' else f'failed: {outcome}')
    e = {'prompt': agent.a.task, 'planner': 'recorded task (page)', 'journey': agent.macro_j.get('id'), 'params': getattr(agent, 'params_used', None) or json.loads(agent.a.params or '{}'),
         'outcome': o, 'run': agent.dir, 'time': datetime.datetime.now().astimezone().isoformat(),
         'computer': os.environ.get('COMPUTERNAME', ''), 'user': os.environ.get('USERNAME') or os.environ.get('USER', '')}
    try:
        os.makedirs(os.path.join(OA, 'logs'), exist_ok=True)
        with open(os.path.join(OA, 'logs', 'journeys.jsonl'), 'a', encoding='utf-8') as f: f.write(json.dumps(e, ensure_ascii=False) + '\n')
    except Exception: pass


def console_wrapup(agent, io_, run_dir):
    print(f'\033[90m  Full log: {run_dir}\033[0m')
    if agent.outcome != 'done' or agent.a.learned or agent.macro or not agent.steps: return
    ok = io_.ask('ask', 'Did that do what you wanted? (y / n / or say what was wrong)')
    if ok and ok.lower() in ('y', 'yes'):
        if (io_.ask('ask', 'Save it as a task, so next time is quicker? (y/n)') or '').lower() in ('y', 'yes'):
            save_run(run_dir, io_)
    elif ok and ok.lower() not in ('n', 'no'):
        save_note(f'For "{agent.a.task}" the person said the result was wrong: {ok}', agent.a.task)


def save_run(run_dir, io_=None):
    io_ = io_ or IO('page', run_dir)
    try:
        with open(os.path.join(run_dir, 'state.json'), encoding='utf-8') as f: state = json.load(f)
        if state.get('outcome') != 'done' or not state.get('steps'): raise RuntimeError('only a finished run with steps can be saved')
        if state.get('saved_as'): raise RuntimeError(f'it is already saved as {state["saved_as"]}')
        model = Model(os.environ.get('FK_OLLAMA', 'http://127.0.0.1:11434'), state.get('model', ''))
        j = save_learned(state, model)
        state['saved_as'] = j['id']
        with open(os.path.join(run_dir, 'state.json'), 'w', encoding='utf-8') as f: json.dump(state, f, indent=1)
        io_.emit('saved', f'Saved as a task: "{j["title"]}". It starts in watch mode and earns trust like a taught task.',
                 id=j['id'], params=[p['name'] for p in j['params']])
        return 0
    except SystemExit as e:
        io_.emit('fail', f"Couldn't save it: {e.code}"); return 1
    except Exception as e:
        io_.emit('fail', f"Couldn't save it: {e}"); return 1


def warm(url, wanted, ctx):
    """Load the model a run would pick (same choice, same context size) so the first task starts at once. Sends no
    prompt; the engine keeps it 20 minutes, as a run does. Prints the model's name. Exit 0 = loaded."""
    try:
        m = Model(url, wanted, ctx, quiet=True)
        _http(m.url + '/api/generate', {'model': m.name, 'keep_alive': '20m', 'options': {'num_ctx': ctx}}, timeout=m.timeout)
    except SystemExit as e: print(e); return 1
    except Exception as e: print(f'could not load the model: {e}'); return 1
    print(m.name); return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--task', default='')
    ap.add_argument('--task-file', default='', help='read the request from this file (the page uses this)')
    ap.add_argument('--ui', choices=['console', 'page'], default='console')
    ap.add_argument('--voice', action='store_true', help='console: read questions and the answer aloud, and listen for answers (voice.ps1)')
    ap.add_argument('--run-dir', default='')
    ap.add_argument('--tasks', default='', help='ready-made tasks (JSON list written by the front door / figure-it-out.ps1)')
    ap.add_argument('--model', default='')
    ap.add_argument('--ollama', default=os.environ.get('FK_OLLAMA', 'http://127.0.0.1:11434'))
    ap.add_argument('--learned', default='')
    ap.add_argument('--playbook', default='', help='a task folder with playbook.json: its steps replay with no model (Tune-up)')
    ap.add_argument('--after', default='', help='an earlier run this one follows up on')
    ap.add_argument('--approve', choices=['cant_undo', 'changes', 'never'], default='cant_undo')
    ap.add_argument('--max-steps', type=int, default=30)
    ap.add_argument('--ctx', type=int, default=0, help='context size; default 16384 with a graphics card, 8192 without')
    ap.add_argument('--save-run', default='')
    ap.add_argument('--macro', default='', help='a recorded task (journey folder with macro.json) to replay')
    ap.add_argument('--params', default='', help='its values as JSON: {"name": "value"}, or @file.json')
    ap.add_argument('--unattended', action='store_true', help='nobody is watching: if a step fails, stop and report')
    ap.add_argument('--approved', action='store_true', help='the person already said yes to running it (ask.ps1 asked)')
    ap.add_argument('--repair-ok', action='store_true', help='the person said "do whatever is necessary": contained, '
                    'reversible device/driver/service repair runs without a prompt (restart and the dangerous set still ask)')
    ap.add_argument('--log-journey', action='store_true', help='write the run to logs/journeys.jsonl (the page; ask.ps1 logs its own)')
    ap.add_argument('--draft-macro', default='', help='describe a fresh recording: DIR/macro.json -> DIR/draft.json')
    ap.add_argument('--warm', action='store_true', help='load the model this PC would use into memory and exit (the tray, at start)')
    ap.add_argument('--search-runs', default='', help='find earlier runs on this PC by words (request, commands, files, errors)')
    a = ap.parse_args()
    if a.search_runs: print(format_runs(search_runs(a.search_runs, n=10), a.search_runs)); sys.exit(0)
    if a.save_run: sys.exit(save_run(a.save_run))
    if not a.ctx: a.ctx = 16384 if vram_gb() >= 8 else 8192     # less to work through on a processor (same as frontdoor.ps1)
    if a.warm: sys.exit(warm(a.ollama, a.model, a.ctx))
    if a.draft_macro: sys.exit(draft_macro(a.draft_macro, a.ollama, a.model))
    if a.unattended or os.environ.get('FK_SCHEDULED') == '1': a.unattended = True
    if a.params.startswith('@'):                          # --params @file.json (Windows PowerShell 5.1 mangles quotes in arguments)
        with open(a.params[1:], encoding='utf-8-sig') as f: a.params = f.read()
    if a.params: json.loads(a.params)                     # fail early on bad JSON
    if a.playbook and not a.task.strip():
        pbj = os.path.join(a.playbook, 'journey.json')
        try:
            with open(pbj, encoding='utf-8-sig') as f: a.task = json.load(f).get('title', 'playbook')
        except Exception: a.task = 'playbook'
    if a.macro and not a.task.strip():
        with open(os.path.join(a.macro, 'journey.json'), encoding='utf-8-sig') as f: a.task = json.load(f).get('title', 'recorded task')
    if a.task_file:
        with open(a.task_file, encoding='utf-8-sig') as f: a.task = f.read().strip()
    if not a.task.strip(): raise SystemExit('Say what you want done (--task).')
    if os.environ.get('OCC_ADMIN') == '1':
        # Admin mode (admin-task.ps1): someone is at the PC and said yes to Windows' admin prompt for this one task.
        # Steps that can't be undone (sending, paying, passwords, deleting) still wait for their OK, whatever settings say.
        if a.unattended: raise SystemExit('Admin mode needs someone at the PC: it is never run unattended.')
        if a.approve == 'never': a.approve = 'cant_undo'
    try: sys.exit(asyncio.run(run_agent(a)))
    except KeyboardInterrupt: print('\n  Stopped (Ctrl+C).'); sys.exit(2)


if __name__ == '__main__':
    main()
