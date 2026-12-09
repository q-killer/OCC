"""guards_test.py - quick checks of the agent's safety and honesty rules, without a model or a screen.

  python tools\\occ-test\\guards_test.py        (the kit's own: openadapt\\python\\python.exe)

Each check builds the agent's rule by hand and feeds it the case that once went wrong (or must never go wrong).
Exit code 0 = all passed. Run by tools\\occ-test\\umbrella-test.ps1 before a release.
"""
import asyncio, importlib.util, json, os, sys, tempfile, time, types

HERE = os.path.dirname(os.path.abspath(__file__))
AGENT = os.path.join(os.path.dirname(os.path.dirname(HERE)), 'openadapt', 'agent', 'occ_agent.py')
spec = importlib.util.spec_from_file_location('occ_agent', AGENT)
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)

fails = 0
def check(name, ok, detail=''):
    global fails
    if not ok: fails += 1
    print(f"  {'PASS' if ok else 'FAIL'}  {name}{('  - ' + detail) if detail and not ok else ''}")

def agent(task, steps=()):
    a = object.__new__(m.Agent)            # the rules only, no model or screen
    a.a = types.SimpleNamespace(task=task); a.steps = list(steps); a.t_start = time.time()
    return a

tmp = tempfile.mkdtemp(prefix='occ-guards-')
report = os.path.join(tmp, 'result.txt')
task = f'Set it up, then write a short report to {report} (games found, games added).'

print('== result file the request asks for')
check('missing file refuses done', agent(task).missing_reports() == [f'{report} does not exist'])
with open(report, 'w') as f: f.write('I need to generate the final report. I will first count the games.')
check('a plan in the file refuses done', 'holds only a plan' in ' '.join(agent(task).missing_reports()))
with open(report, 'w') as f: f.write('games found: 16, games added: 16')
check('a real result passes', agent(task).missing_reports() == [])
old = agent(task); old.t_start = time.time() + 60          # file older than the run
check('a file from before the run refuses done', 'not written in this run' in ' '.join(old.missing_reports()))
check('no file asked for: nothing to check', agent('How much free space is on C:?').missing_reports() == [])

print('== claims in the final answer need a step behind them')
check('"downloaded" with no download step is caught',
      'downloaded something' in agent('x', [{'do': 'click', 'name': 'Next'}]).unbacked_claims('All metadata and artwork were downloaded.'))
check('"downloaded" after a fetch passes',
      'downloaded something' not in agent('x', [{'do': 'shell', 'code': '& fetch.ps1 https://x/y.7z'}]).unbacked_claims('The file was downloaded.'))
check('"started without errors" is still a claim',
      'started the program' in agent('x', []).unbacked_claims('Playnite started without errors.'))
check('"nothing was downloaded" is not a claim',
      agent('x', []).unbacked_claims('Nothing was downloaded.') == [])

print('== pattern rules')
check('Explorer launch is refused', bool(m.OPENS_EXPLORER.search('explorer.exe C:\\Users')))
check('explorer word in text is fine', not m.OPENS_EXPLORER.search('File Explorer shows the folder'))
check('"Next" counts as stepping through', bool(m.STEP_THROUGH.match('Next >')))
check('"Install" is risky', bool(m.RISKY.search('Install')))
check('step time limit is 15 min unless OCC_STEP_SECS says otherwise', m.STEP_SECS == max(60, int(os.environ.get('OCC_STEP_SECS') or 900)))

check('restart check answers with text (empty when none pending)', isinstance(m.restart_pending(), str))

print('== what counts as installing software')
cu = lambda t: m.cant_undo('shell', t)
check('a file name with "install-" in it is not an install',
      cu(r'7z x Playnite.7z -o"$env:LOCALAPPDATA\Playnite"; Get-Item C:\x\playnite-install-result.txt') != 'it installs or uninstalls software')
check('a folder name with "install-" in it is not an install', cu(r'Get-ChildItem .\runs\playnite-install6') == '')
check('Install-Module is', cu('Install-Module PSReadLine -Scope CurrentUser') == 'it installs or uninstalls software')
check('winget install is', cu('winget install Playnite.Playnite') == 'it installs or uninstalls software')
check('an .msi is', cu(r'Start-Process C:\x\setup.msi') == 'it installs or uninstalls software')
check('Uninstall-Package is', cu('Uninstall-Package foo') == 'it installs or uninstalls software')

print('== controls with no name (a guess each time)')
class FakeIO:
    watch = types.SimpleNamespace(quiet_until=0)
    def __init__(self): self.ev = []
    def emit(self, k, t='', **kw): self.ev.append((k, t))
    def stopped(self): return False
def screen_agent(vision):
    a = object.__new__(m.Agent)
    a.io = FakeIO(); a.m = types.SimpleNamespace(vision=vision, name='test'); a.a = types.SimpleNamespace(approve='never', task='x', approved=False)
    a.nameless, a.clicked, a.held, a.wrote, a.steps, a.allowed = {}, {}, set(), set(), [], set()
    a.front_title, a.owning, a.clicks = 'Slicer', True, 0
    a.els = [{'name': '', 'ctrl': 'Button', 'group': '', 'x': 10, 'y': 10, 'window': 'Slicer'},
             {'name': 'Slice', 'ctrl': 'Button', 'group': '', 'x': 20, 'y': 10, 'window': 'Slicer'}]
    async def hcall(what, *x, **k):
        if what == 'click': a.clicks += 1
        return {}
    async def look(*x, **k): return ''
    a.hcall, a.look = hcall, look
    return a
async def nameless():
    blind = screen_agent(False)
    r = await blind._do(1, 'click', '', 1, '', {})
    check('no picture of the screen: an unnamed control is refused', str(r).startswith('NOT clicked') and blind.clicks == 0)
    seeing = screen_agent(True)
    rs = [str(await seeing._do(i, 'click', '', 1, '', {})) for i in (1, 2, 3)]
    check('with a picture: two guesses per window, the third refused', seeing.clicks == 2 and rs[2].startswith('NOT clicked'))
    r = await seeing._do(4, 'click', '', 2, '', {})
    check('a named control is still clicked after that', seeing.clicks == 3 and not str(r).startswith('NOT'))
asyncio.run(nameless())

print(f'{"ALL PASSED" if not fails else str(fails) + " FAILED"}')
sys.exit(1 if fails else 0)
