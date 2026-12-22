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
    a.urls, a.opened, a.short_refused, a.seen, a.looked_up = [], set(), 0, [], False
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

print('== "Sign in with Google" and "Sign in with your browser"')
def sso_agent(sites, answers, els):
    a = screen_agent(True)
    a.a.approve = 'ask'; a.logins = [{'name': 'google', 'user': 'me', 'where': ['x'], 'ask': False}]
    a.asked, a.sites, a.called = [], list(sites), []
    a.io.ask = lambda kind, what, choices, **kw: (a.asked.append(what), answers.pop(0) if answers else None)[1]
    a.els = els
    async def hcall(what, *x, **k):
        a.called.append(what)
        if what == 'click': a.clicks += 1
        if what == 'browser_site': return a.sites.pop(0) if len(a.sites) > 1 else a.sites[0]
        if what == 'type_login': return {'how': 'test', 'place': 'x'}
        return {}
    async def settle(*x, **k): return None
    a.hcall, a.settle = hcall, settle
    return a
web = {'browser': True, 'host': 'app.example.com', 'secure': True}
goog = {'browser': True, 'host': 'accounts.google.com', 'secure': True}
B = lambda n, c='Button': {'name': n, 'ctrl': c, 'group': '', 'x': 5, 'y': 5, 'window': 'w'}
async def sso():
    a = sso_agent([web, goog], ['Yes, do it'], [B('Sign in with Google'), B('Continue'), B('Allow'), B('Jon Hinman jon@example.com')])
    r = str(await a._do(1, 'click', '', 1, '', {}))
    check('clicking "Sign in with Google" asks once, then opens Google', len(a.asked) == 1 and a.clicks == 1 and 'accounts.google.com is open' in r)
    r = str(await a._do(2, 'click', '', 4, '', {}))
    check('picking the account needs no extra yes', len(a.asked) == 1 and a.clicks == 2)
    r = str(await a._do(3, 'click', '', 2, '', {}))
    check('"Continue" with no permissions on the page needs no extra yes', len(a.asked) == 1 and a.clicks == 3)
    a.asked.clear()
    a.io.ask = lambda kind, what, choices, **kw: (a.asked.append(what), 'No')[1]
    r = str(await a._do(4, 'click', '', 3, '', {}))
    check('"Allow" on Google\'s page asks, and a no is not clicked', len(a.asked) == 1 and a.clicks == 3 and r.startswith('NOT allowed'))

    a = sso_agent([web, {'browser': True, 'host': 'accounts-google.login-help.com', 'secure': True}], ['Yes, do it'], [B('Continue with Google')])
    r = str(await a._do(1, 'click', '', 1, '', {}))
    check('a look-alike sign-in page is refused', r.startswith('NOT continuing') and a.account is None)

    a = sso_agent([web], ['No'], [B('Sign in with Microsoft')])
    r = str(await a._do(1, 'click', '', 1, '', {}))
    check('a no to signing in clicks nothing', a.clicks == 0 and r.startswith('NOT signed in'))

    gcm = {'browser': False, 'app': 'git-credential-manager'}
    gh = {'browser': True, 'host': 'github.com', 'secure': True}
    a = sso_agent([gcm, gh], ['Yes, do it', 'Yes, do it'], [B('Sign in with your browser'), B('Authorize git-ecosystem'), B('git-ecosystem wants to access your account', 'Text')])
    a.front_app = 'git-credential-manager'
    r = str(await a._do(1, 'click', '', 1, '', {}))
    check('a program\'s "Sign in with your browser" opens the browser sign-in', 'github.com is open' in r and 'git-credential-manager' in a.asked[0])
    r = str(await a._do(2, 'click', '', 2, '', {}))
    check('"Authorize" on that page asks once and is clicked after a yes', len(a.asked) == 2 and a.clicks == 2 and not r.startswith('NOT'))

    a = sso_agent([web], [], [B('Email', 'Edit')])
    r = str(await a._do(1, 'sign_in', 'google', 1, '', {}))
    check('a saved sign-in called "google" still fills its box', 'type_login' in a.called and a.clicks == 0)
asyncio.run(sso())

print('== the Prius run of 2026-12-09: junk settings, a mistyped link, quitting after one of up to 15')
mp = {'id': 'marketplace', 'params': [{'name': 'query', 'required': True, 'pattern': '^.{1,120}$'},
                                       {'name': 'max_price', 'required': False, 'pattern': '^[0-9]{0,7}$'},
                                       {'name': 'days', 'required': False, 'pattern': '^(1|7|30)?$'}]}
p, bad = m.clean_params(mp, [{'name': 'query', 'value': 'prius'}, {'name': 'max_price', 'value': '), {'}, {'name': 'days', 'value': 'week'},
                             {'name': 'nonsense', 'value': '1'}])
check('junk in optional settings becomes blank; unknown ones are dropped', not bad and p == {'query': 'prius', 'max_price': '', 'days': ''})
p, bad = m.clean_params(mp, [{'name': 'query', 'value': '), {'}])
check('a missing required setting goes back to the model', bad.startswith('NOT run') and 'query is needed' in bad)

a = screen_agent(True)
a.looked_up = True
a.urls = ['https://www.facebook.com/marketplace/item/146928808437937/?ref=search&referral_code=x']
a.a.task = 'Find a Prius. Open each listing (up to 15). Write every listing into C:\\x\\prius-results.txt'
check('the link it had open passes (no www, no tracking, no slash)', a.unseen_links('2006 | $3,200 | facebook.com/marketplace/item/146928808437937') == [])
check('the same link with a digit dropped is refused',
      a.unseen_links('2006 | https://www.facebook.com/marketplace/item/14692880843793/') == ['https://www.facebook.com/marketplace/item/14692880843793/'])
a.a.task += ' Start at https://www.facebook.com/marketplace/search?query=prius'
check('the search link from the request is not refused', a.unseen_links('https://www.facebook.com/marketplace/search?query=prius&x=1') == [])
a.opened = {'2006 toyota prius'}
r = a.short_coverage('I recorded the details.')
check('finishing after 1 of up to 15 is turned back', 'up to 15' in r and 'opened 1' in r)
check('... but only twice', a.short_coverage('done') != '' and a.short_coverage('done') == '')
a.short_refused = 0
check('saying there are no more is accepted', a.short_coverage('Only 1 Prius matched; no more matching results.') == '')

print('== the Prius run of 2026-12-12: the price sits on its own line under the title')
a = screen_agent(True)
a.looked_up = True; a.a.task = 'Find a Prius.'
a.seen = ['SCREEN NOW\n[63] ScreenText "2004 Toyota prius Hatchback 4D"\n[64] ScreenText "$3,495"\n'
          '[65] ScreenText "Dealership listed 2 hours ago in Kalamazoo, MI"\n[90] ScreenText "Related: 2012 Honda Civic"\n[91] ScreenText "$7,900"']
check('a price under its title counts as that listing\'s',
      a.unread_prices('2004 Toyota Prius | $3,495 | 227,000 miles | Kalamazoo') == [])
check('the same price next to some other thing is still refused',
      a.unread_prices('2012 Honda Civic | $3,495 | Chicago, IL') != [])
row = '2004 | $3,495 | 227,000 | no (cloth) | photo 3 | Kalamazoo, MI | https://www.facebook.com/marketplace/item/4144185055885824/'
a.page_prices = {}
check('a bare row (no words in common) without its page is refused', a.unread_prices(row) != [])
a.page_prices = {a.link_key('https://www.facebook.com/marketplace/item/4144185055885824/?ref=search&x=1'): {'3495.00'}}
check('a row linking the page that showed that price passes', a.unread_prices(row) == [])
check('... but not a price that page never showed',
      a.unread_prices(row.replace('$3,495', '$7,900')) != [])

print('== the Prius run of 2026-12-13: photo claims need photos opened; Facebook photo buttons step through')
a = screen_agent(True)
a.looked_up = True; a.a.task = 'Find a Prius.'
a.urls = ['https://www.facebook.com/marketplace/item/4780821428842128/?ref=search&x=1']
row = '2006 | $4,500 | 195,650 | no (cloth) | photo 72 | Waukegan, IL | https://www.facebook.com/marketplace/item/4780821428842128/'
check('"photo 72" with no photo ever opened is refused', 'not looked at the photos' in a.unseen_photos(row))
check('a line that names no photo is not checked', a.unseen_photos(row.replace('photo 72', 'description')) == '')
check('"no seat photos" without opening any photo is refused (run 8 of 2026-12-13)',
      'check_photos' in a.unseen_photos(row.replace('photo 72', 'no seat photos')))
check('"View next image" counts as a photo step', bool(m.PHOTO_STEP.search('View next image')) and bool(m.PHOTO_STEP.search('View photo 3')))
check('... and is not a repeat-click limit', bool(m.STEP_THROUGH.match('View next image')) and bool(m.STEP_THROUGH.match('View photo 12')))
check('"Messenger" is not a photo step', not m.PHOTO_STEP.search('Messenger, 1 unread'))
a.photo_views = {a.link_key(a.urls[-1]): 3}
check('after stepping through that page\'s photos the line passes', a.unseen_photos(row.replace('photo 72', 'photo 3')) == '')
check('... but not for another listing it never opened photos on',
      a.unseen_photos(row.replace('4780821428842128', '1234567890123456').replace('photo 72', 'photo 3')) != '')

print('== check_photos: clicks through a listing\'s photos and asks about each one alone')
async def photos():
    a = screen_agent(True); a.dir = tempfile.mkdtemp(prefix='occ-photos-'); a.looked_up = True
    a.urls = ['https://www.facebook.com/marketplace/item/4780821428842128/?ref=x']
    page = {'n': 1}
    els = [{'name': 'Product photo of 2006 Toyota Prius', 'type': 'Image', 'x': 10, 'y': 180, 'w': 1180, 'h': 1300}] + \
          [{'name': f'View photo {i}', 'type': 'Button', 'x': 300 + 60 * i, 'y': 1900, 'w': 50, 'h': 40} for i in range(1, 6)] + \
          [{'name': 'View next image', 'type': 'Button', 'x': 1120, 'y': 1050, 'w': 60, 'h': 60}]
    clicks = []
    async def hcall(what, *x, **k):
        if what == 'look': return {'window': {'process': 'chrome', 'title': 'Marketplace'}, 'elements': els,
                                   'rect': {'x': 0, 'y': 0, 'w': 1900, 'h': 2050}}
        if what == 'click':
            clicks.append(k['x']); page['n'] = (k['x'] - 300 - 25) // 60
        if what == 'shot':
            with open(k['path'], 'wb') as f: f.write(f'picture {page["n"]}'.encode())
        return {}
    a.hcall = hcall
    asked = []
    def fake_json(system, user, schema, image=None, tokens=0):
        asked.append(image)
        n = int(image.decode().split()[-1])
        return {'visible': n == 4, 'answer': 'grey woven cloth seats' if n == 4 else 'outside of the car', 'sure': 'high'}
    a.m = types.SimpleNamespace(vision=True, name='test', json=fake_json)
    r = await a.check_photos('Are the front seats visible? Leather or cloth?')
    check('every thumbnail is clicked and each photo asked about on its own', len(clicks) == 5 and len(asked) == 5 and asked[0] == b'picture 1')
    check('the answer names the photo that showed it', 'photo 4: grey woven cloth seats' in r and 'Photos that showed it: 4' in r)
    row = '2006 | $4,500 | 195,650 | no (cloth) | photo 4 | Waukegan, IL | https://www.facebook.com/marketplace/item/4780821428842128/'
    check('a row citing that photo passes', a.unseen_photos(row) == '')
    check('a row citing a photo that did not show it is refused', 'Cite the photos that showed it' in a.unseen_photos(row.replace('photo 4', 'photo 2')))
    blind = screen_agent(False)
    check('a model that cannot see images is told so', "can't see images" in await blind.check_photos('seats?'))
    a.io.events = [] if hasattr(a.io, 'events') else None
    r = await a._do(9, 'use_task', '', 0, 'none', {'action': 'use_task', 'task': 'check_photos',
                                                     'params': [{'name': 'question', 'value': 'Leather or cloth seats?'}]})
    check('check_photos called as a ready-made task, question in params, still runs (run 9)', str(r).startswith('PHOTOS of'))
    r = await a._do(10, 'check_photos', '', 0, 'none', {'action': 'check_photos'})
    check('no question: refused, and it says what to give', 'text = the question' in str(r))
    els[:] = [e for e in els if not e['name'].startswith('Product photo')]
    clicks.clear(); asked.clear()
    r = await a.check_photos('seats?')
    check('the big photo not named: falls back to the window, still checks each photo', len(asked) == 5 and 'photo 4: grey woven cloth' in r)
asyncio.run(photos())

print('== the Prius run 10 of 2026-12-13: miles it never read; the photo between its arrows')
a = screen_agent(True); a.looked_up = True; a.a.task = 'Find a Prius under 210,000 miles.'
a.seen = ['[68] Text "Driven 195,650 miles"\n[58] Text "$4,500"']
check('miles it read pass', a.unread_numbers('2006 | $4,500 | 195,650 | no (cloth) | photo 3 | Waukegan, IL') == '')
check('miles it never read are refused', '165,000' in a.unread_numbers('2006 | $4,500 | 165,000 | no (cloth) | photo 3 | San Jose'))
check('the same number without its comma still counts as read', a.unread_numbers('miles: 195650') == '')
check('years, prices and links are not counted', a.unread_numbers('2006 | $14,500 | https://x.com/item/1234567890123') == '')
a.urls = ['https://www.facebook.com/marketplace/item/4780821428842128/?ref=search']
check('a listing id from a page it had open counts as read (run 11)', a.unread_numbers('Listing 4780821428842128: cloth, photo 5') == '')
check('... but another long number still does not', a.unread_numbers('Listing 4780821428842129') != '')
async def arrows():
    a = screen_agent(True); a.dir = tempfile.mkdtemp(prefix='occ-photos-'); a.looked_up = True
    a.urls = ['https://www.facebook.com/marketplace/item/1/']
    els = [{'name': 'View previous image', 'type': 'Button', 'x': 30, 'y': 1050, 'w': 60, 'h': 60},
           {'name': 'View next image', 'type': 'Button', 'x': 1110, 'y': 1050, 'w': 60, 'h': 60}] + \
          [{'name': f'View photo {i}', 'type': 'Button', 'x': 300 + 60 * i, 'y': 1900, 'w': 50, 'h': 40} for i in range(1, 3)]
    rects = []
    async def hcall(what, *x, **k):
        if what == 'look': return {'window': {'process': 'chrome.exe'}, 'elements': els, 'rect': {'x': 0, 'y': 0, 'w': 1900, 'h': 2050}}
        if what == 'shot':
            rects.append(k['rect'])
            with open(k['path'], 'wb') as f: f.write(str(len(rects)).encode())
        return {}
    a.hcall = hcall
    a.m = types.SimpleNamespace(vision=True, name='t', json=lambda *x, **k: {'visible': False, 'answer': '', 'sure': 'low'})
    await a.check_photos('seats?')
    r0 = rects[0] if rects else {}
    check('unnamed big photo: the picture is the area between its arrows, not the whole window',
          r0.get('x') == 30 and r0.get('w') == 1140 and r0.get('y', 0) > 100 and r0.get('y', 0) + r0.get('h', 0) <= 1900)
asyncio.run(arrows())

print('== run 11 of 2026-12-13: names it never read; reopening a result already written')
a = screen_agent(True); a.looked_up = True; a.a.task = 'Find a Prius. Columns: year | price | miles | city | link'
a.seen = ['[60] Text "Listed 2 hours ago in Waukegan, IL"\n[68] Text "Driven 195,650 miles"']
row = '2006 | $4,500 | 195,650 | no (cloth) | photo 5 | {} | https://www.facebook.com/marketplace/item/4780821428842128/'
check('a city it read passes', a.unread_names(row.format('Waukegan, IL')) == '')
check('a city it never read is refused', 'San Jose' in a.unread_names(row.format('San Jose')))
check('... with or without the state', 'San Jose, CA' in a.unread_names(row.format('San Jose, CA')))
check('plain words and a capitalised header are not names to check',
      a.unread_names('Year | Price | City | Link') == '' and a.unread_names(row.format('not stated')) == '')
check('a sentence (not a table line) is not checked', a.unread_names('I found one in San Jose.') == '')
async def reopen():
    a = screen_agent(True); a.looked_up = True; a.work = tempfile.mkdtemp(); a.a.task = 'Find a Prius.'
    a.seen = ['2006 Toyota prius, $4,500, Waukegan, IL, Driven 195,650 miles']
    a.urls = ['https://www.facebook.com/marketplace/item/4780821428842128/?ref=x']
    a.name_page = {'just listed, 2006 toyota prius hatchback 4d, $4,500, waukegan': a.link_key(a.urls[0])}
    r = await a._do(1, 'append_file', '2006 | $4,500 | 195,650 | Waukegan, IL | https://www.facebook.com/marketplace/item/4780821428842128/', 0, '', {'path': 'r.txt'})
    check('the line goes in', 'added to' in str(r))
    a.els = [{'n': 1, 'name': 'Just listed, 2006 Toyota prius Hatchback 4D, $4,500, Waukegan', 'ctrl': 'Hyperlink', 'x': 10, 'y': 10}]
    r = await a._do(2, 'click', '', 1, '', {'action': 'click', 'target': 1})
    check('reopening that listing is refused, with what to do instead', 'its line is in the file' in str(r) and 'Scroll down' in str(r))
asyncio.run(reopen())

print('== run 12 of 2026-12-13: {page} for the link; the duplicate names the page in front; cite the photos found')
async def page12():
    a = screen_agent(True); a.looked_up = True; a.work = tempfile.mkdtemp(); a.a.task = 'Find a Prius.'
    a.seen = ['2006 Toyota prius, $2,200, Listed in Chicago, IL, Driven 145,000 miles',
              '2006 Toyota prius, $4,500, Listed in Waukegan, IL, Driven 195,650 miles']
    chi = 'https://www.facebook.com/marketplace/item/1223073290351361/'
    wau = 'https://www.facebook.com/marketplace/item/4780821428842128/'
    a.urls = [chi + '?ref=search', wau + '?ref=search']
    a.front_url = chi + '?ref=search&tracking=x'
    a.photo_checked = {a.link_key(chi): {3, 5, 6}}; a.photo_views = {a.link_key(chi): 8}
    a.page_prices = {a.link_key(chi): {'2200.00'}, a.link_key(wau): {'4500.00'}}   # what each page showed (look fills it)
    r = await a._do(1, 'append_file', "2006 | $2,200 | 145,000 | can't tell | description | Chicago, IL | {page}", 0, '', {'path': 'r.txt'})
    check('a line that ignores the photos check_photos found is held once', 'photo(s) 3, 5, 6' in str(r))
    r = await a._do(2, 'append_file', '2006 | $2,200 | 145,000 | no (cloth) | photo 3 | Chicago, IL | {page}', 0, '', {'path': 'r.txt'})
    body = open(os.path.join(a.work, 'r.txt'), encoding='utf-8').read()
    check('{page} becomes the exact address of the page in front, without the tracking part',
          'added to' in str(r) and chi.rstrip('/') in body and '{page}' not in body and '?ref' not in body)
    a.front_url = wau
    r = await a._do(3, 'append_file', '2006 | $4,500 | 195,650 | no (cloth) | description | Waukegan, IL | ' + chi, 0, '', {'path': 'r.txt'})
    check('the last link copied onto the next listing: told the page in front is another and to use {page}',
          'already in the file' in str(r) and '4780821428842128' in str(r) and '{page}' in str(r))
    r = await a._do(4, 'append_file', '2006 | $4,500 | 195,650 | no (cloth) | description | Waukegan, IL | {page}', 0, '', {'path': 'r.txt'})
    check('... and with {page} it goes in', 'added to' in str(r))
asyncio.run(page12())

async def appends():
    a = screen_agent(True)
    a.work = tempfile.mkdtemp(); a.looked_up = True; a.urls = ['https://www.facebook.com/marketplace/item/111/']
    a.seen = ['2006 Toyota Prius IV Hatchback, $3,200, Chicago', '2008 Toyota Prius Touring, $4,100, Gary']
    a.path = lambda q: os.path.join(a.work, q)
    r1 = await a._do(1, "append_file", '2006 | $3,200 | https://www.facebook.com/marketplace/item/111/', 0, '', {'path': 'r.txt'})
    r2 = await a._do(2, 'append_file', '2008 | $4,100 | https://www.facebook.com/marketplace/item/22/', 0, '', {'path': 'r.txt'})
    body = open(os.path.join(a.work, 'r.txt')).read()
    check('append_file adds a line it can back up', 'it has 1 lines' in str(r1) and body.count('\n') == 1)
    check('... and refuses a link it never had open, leaving the file as it was', str(r2).startswith('NOT accepted') and body.count('\n') == 1)
asyncio.run(appends())

async def second_run():
    a = screen_agent(True)
    a.work = tempfile.mkdtemp(); a.looked_up = True
    a.urls = ['https://www.facebook.com/marketplace/item/1644548070058781/', 'https://www.facebook.com/marketplace/item/222/']
    a.seen = ['2007 Toyota prius, $100, Skokie, IL, Driven 1,000 miles', '2008 Toyota Prius Touring, $4,100, Gary, IN, Driven 150,000 miles']
    a.path = lambda q: os.path.join(a.work, q)
    a.a.task = 'Open each Prius listing (up to 15).'
    await a._do(1, 'write_file', 'year | price | miles | leather | city | listing title | link', 0, '', {'path': 'r.txt'})
    one = '2007 | $100 | 1,000 | not stated | Skokie, IL | 2007 Toyota prius | https://www.facebook.com/marketplace/item/1644548070058781/'
    r1 = await a._do(2, 'append_file', one, 0, '', {'path': 'r.txt'})
    r2 = await a._do(3, 'append_file', one.replace('$100 | 1,000', '$100'), 0, '', {'path': 'r.txt'})
    r3 = await a._do(4, 'append_file', '2008 | $4,100 | 150,000 | yes | Gary, IN | 2008 Toyota Prius Touring', 0, '', {'path': 'r.txt'})
    check('a listing already in the file is not added again', str(r2).startswith('NOT added') and 'already in the file' in str(r2))
    check('a line one column short is refused', str(r3).startswith('NOT added') and 'columns' in str(r3))
    check('... and the good line went in once', open(os.path.join(a.work, 'r.txt')).read().count('1644548070058781') == 1)
    a.opened = {'2007 toyota prius', '2008 toyota camry hybrid'}
    r = await a._do(5, 'give_up', 'The listing I just opened is a Camry, not a Prius. I should return to the search results.', 0, '', {})
    check('"giving up" over a wrong page is turned back', isinstance(r, str) and r.startswith('NOT giving up'))
    r = await a._do(6, 'give_up', 'Facebook signed me out and asks to log in.', 0, '', {})
    check('a real blocker can give up', isinstance(r, tuple) and r[0] == 'gave_up')
asyncio.run(second_run())

print('== starting an installer and waiting for it (2026-12-11: MuMu, stuck until the step timed out)')
gui = lambda x: bool(m.WAITS_ON_GUI.search(x) and not m.SILENT_SWITCH.search(x))
check('Start-Process <installer>.exe -Wait is refused', gui("Start-Process -FilePath 'C:\\Users\\Admin\\Downloads\\MuMu_6.0.2.exe' -Wait"))
check('... but a silent install may wait', not gui("Start-Process 'setup.exe' -ArgumentList '/S' -Wait") and not gui("Start-Process msiexec.exe -ArgumentList '/i a.msi /qn' -Wait"))
check('... and starting without -Wait is fine', not gui("Start-Process 'C:\\x\\setup.exe'"))
async def waits():
    a = screen_agent(True)
    r = await a._do(1, 'shell', "Start-Process -FilePath 'C:\\x\\MuMu.exe' -Wait", 0, '', {})
    check('the agent is told to start it without -Wait', str(r).startswith('NOT run') and '-Wait' in str(r))
asyncio.run(waits())

print('== voice: only clear, exact answers count')
class FakeVoice(m.Voice):
    def __init__(self, reply): self.reply = reply; import queue; self.q = queue.Queue(); self.args = None
    def _run(self, args, text='', timeout=60): self.args = args; return self.reply
v = FakeVoice('{"text":"yes do it","confidence":0.93}')
check('"yes do it" approves', v.answer('approve', []) == 'Yes, do it' and 'yes do it|no|always in this run' in v.args)
check('a mumbled "yes do it" (low confidence) goes to the keyboard', FakeVoice('{"text":"yes do it","confidence":0.5}').answer('approve', []) is None)
check('a choice is matched to its label', FakeVoice('{"text":"use the second one","confidence":0.9}').answer('ask', ['Use the second one!', 'Stop']) == 'Use the second one!')
check('nothing heard goes to the keyboard', FakeVoice('{"text":"","confidence":0}').answer('ask', ['a']) is None)
check('free answers need some confidence', FakeVoice('{"text":"the blue one","confidence":0.7}').answer('ask', []) == 'the blue one'
      and FakeVoice('{"text":"the blue one","confidence":0.3}').answer('ask', []) is None)
check('spoken text skips paths and links', m.spoken('done', r'Saved C:\x\y.txt from https://a.b/c') == 'Saved a file from a link')
check('approvals are read as a question', m.spoken('approve', 'Run the script.') == 'May I run the script?')

print('== vision fallback: read the screen with OCR when UIA sees almost nothing')
nv = lambda read, n, win: object.__new__(m.Agent)._needs_vision(read, n, win)
chrome = {'process': 'chrome', 'title': 'Amtrak'}
check('a near-blank browser page falls back to OCR', nv(False, 3, chrome) is True)
check('a browser page UIA reads fine does not', nv(False, 20, chrome) is False)
check('a look that already read the screen does not re-read', nv(True, 1, chrome) is False)
check('an ordinary thin dialog (not a browser or remote desktop) does not', nv(False, 2, {'process': 'notepad', 'title': 'Untitled'}) is False)
check('an admin window is left alone (clicks are blocked there anyway)', nv(False, 1, {'process': 'chrome', 'title': 'x', 'admin': True}) is False)
check('a thin remote/virtual desktop falls back to OCR', nv(False, 2, {'process': 'mstsc', 'title': 'server - Remote Desktop'}) is True)
check('the floor is the same thinness the stuck detector uses (8)', m.Agent.VISION_FLOOR == 8)

print('== catastrophic delete is refused outright (the Windows drive-wipe class)')
cd = lambda t: m.catastrophic_delete('shell', t)
check('deleting a drive root is refused', bool(cd('Remove-Item -Recurse -Force C:\\')))
check('rmdir /s on a drive root is refused', bool(cd('cmd /c rmdir /s /q D:\\')))
check('deleting C:\\Windows is refused', bool(cd('Remove-Item -Recurse -Force "C:\\Windows"')))
check('deleting C:\\Users is refused', bool(cd('rd /s /q C:\\Users')))
check('a trailing backslash before a quote is refused (quote-collapse)', bool(cd('cmd /c rmdir /s /q "C:\\temp\\build\\"')))
check('deleting %SystemRoot% is refused', bool(cd('Remove-Item -Recurse -Force %SystemRoot%')))
check('deleting a specific deep subfolder is allowed', cd('Remove-Item -Recurse -Force "C:\\Users\\me\\project\\node_modules"') == '')
check('a non-recursive delete of one file is allowed', cd('Remove-Item "C:\\Users\\me\\old.log"') == '')
check('a non-delete command is not touched', cd('Get-ChildItem C:\\') == '')

print('== tidy: curly quotes and invisible characters fixed before a command runs')
check('curly quotes become straight in a shell line', m.tidy_cmd('Get-Content \u201cC:\\a b\\x.txt\u201d') == 'Get-Content "C:\\a b\\x.txt"')
check('a non-breaking space becomes a real space', m.tidy_cmd('Get-Process\u00a0-Name') == 'Get-Process -Name')
check('a zero-width space is removed entirely', m.tidy_cmd('Remove\u200bItem') == 'RemoveItem')
check('code keeps its quotes but loses invisible characters', m.tidy_code('x = \u201chi\u201d  # \u200bnote') == 'x = \u201chi\u201d  # note')

print('== same tool failing with different arguments is caught (not just exact repeats)')
def fa():
    a = object.__new__(m.Agent); a._fail_stem, a._fail_n = None, 0; return a
a = fa()
r = [a.note_fail('shell', f'expand file.cab -F:{i} dest', 'exit 1 - there were errors') for i in range(5)]
check('the 3rd differing failure of the same tool nudges', r[2] == 'nudge')
check('the 5th asks', r[4] == 'ask')
a = fa()
check('a success in between resets it', a.note_fail('shell', 'expand a', 'exit 1') is None and a.note_fail('shell', 'expand b', 'exit 0\nok') is None and a._fail_n == 0)
check('cmd_stem reads the leading tool', m.cmd_stem('expand -f:x.cab dest') == 'expand' and m.cmd_stem('pnputil /add-driver x.inf') == 'pnputil')

print('== restart/shutdown/sign-out always waits for a yes (even auto mode, never blanket-approved)')
ag = object.__new__(m.Agent)
check('a restart command is flagged', bool(ag.always_ask('shell', 'Restart-Computer -Force')))
check('shutdown is flagged', bool(ag.always_ask('shell', 'shutdown /r /t 0')))
check('sign-out is flagged', bool(ag.always_ask('shell', 'logoff')))
check('a service restart is not (contained, not everyone)', not ag.always_ask('shell', 'Restart-Service Audiosrv'))
check('a network-adapter restart is not', not ag.always_ask('shell', 'Restart-NetAdapter -Name Wi-Fi'))
check('a plain click is not', not ag.always_ask('click', ''))
class _IO:
    def __init__(self, ans): self.ans, self.asked, self.last = ans, 0, []
    def ask(self, kind, what, choices, **kw): self.asked += 1; self.last = choices; return self.ans
def _ag(approve, ans, allowed=()):
    a = object.__new__(m.Agent); a.io = _IO(ans); a.allowed = set(allowed); a.a = type('A', (), {'approve': approve})(); return a
a = _ag('never', 'No'); v, _ = a.approve('restart now', 'kicks everyone off', 'kick|rc', hard=True)
check('a hard gate asks even in auto mode (no silent yes)', a.io.asked == 1 and v == 'no')
a = _ag('cant_undo', 'No', allowed=['kick|rc']); v, _ = a.approve('restart now', 'kicks everyone off', 'kick|rc', hard=True)
check('a hard gate is not skipped by an earlier blanket Always', a.io.asked == 1 and v == 'no')
a = _ag('cant_undo', 'Yes, do it'); v, _ = a.approve('restart now', 'kicks everyone off', 'kick|rc', hard=True)
check('a hard gate never offers or persists Always', 'Always, in this run' not in a.io.last and len(a.allowed) == 0)
a = _ag('never', 'No'); v, _ = a.approve('enable a device', 'reversible', 'shell|x', hard=False)
check('an ordinary step is still auto-approved in auto mode', a.io.asked == 0 and v == 'yes')

print('== "do whatever is necessary" runs contained repair, keeps the dangerous set asking')
def ra(repair, approve='cant_undo'):
    a = object.__new__(m.Agent); a.a = type('A', (), {'approve': approve, 'repair_ok': repair})(); return a
nk = lambda ag, text: ag.needs_ok('shell', text, 'cannot_undo', None, None)
check('with repair-ok, resetting a device just runs', nk(ra(True), 'Disable-PnpDevice -InstanceId "USB\\X"; Enable-PnpDevice -InstanceId "USB\\X"') == '')
check('with repair-ok, uninstalling a device just runs', nk(ra(True), 'Remove-PnpDevice -InstanceId "USB\\X" -Confirm:$false') == '')
check('with repair-ok, reinstalling a driver just runs', nk(ra(True), 'pnputil /add-driver net.inf /install') == '')
check('with repair-ok, restarting a service just runs', nk(ra(True), 'Restart-Service WlanSvc') == '')
check('a restart still asks even with repair-ok', nk(ra(True), 'Restart-Computer -Force') != '')
check('deleting data still asks even with repair-ok', nk(ra(True), 'Remove-Item C:\\Users\\me\\report.docx') != '')
check('a security change still asks even with repair-ok', nk(ra(True), 'Disable-NetFirewallRule -All') != '')
check('a repair that also deletes data still asks', nk(ra(True), 'Remove-PnpDevice -InstanceId X; Remove-Item C:\\important.txt') != '')
check('without repair-ok, resetting a device still asks', nk(ra(False), 'Disable-PnpDevice -InstanceId "USB\\X"') != '')

print('== stuck detector: notice fast and ask, instead of thrashing to the step budget')
SAME = 'SCREEN NOW\n[1] Hyperlink "Train Tickets, Schedules & Routes | Amtrak"'
def det(front_app='chrome', url='https://www.amtrak.com', els=3):
    a = object.__new__(m.Agent)
    a._stuck, a._last_sig, a._last_url = 0, None, url                 # url baseline set, so a step isn't "navigating" by default
    a.front_title, a.front_app, a.front_url = 'Amtrak', front_app, url
    a.els = [{'name': f'control {i}'} for i in range(els)]
    return a
d = det()
thrash = [d.note_progress('click', SAME) for _ in range(6)]           # one call sets the baseline, then 5 that change nothing
check('a thrash on an unchanging page asks after 5 stuck steps', thrash[:5] == [False] * 5 and thrash[5] is True, str(thrash))
d = det()
check('a run of waits never trips it (patient on loading)', not any(d.note_progress('wait', '') for _ in range(10)))
d = det(); nav = []
for i in range(8):
    d.front_url = f'https://www.amtrak.com/step{i}'                   # the address keeps changing: a page is loading each time
    nav.append(d.note_progress('click', SAME))
check('a page that keeps navigating is given time, not called stuck', not any(nav), str(nav))
d = det()
ref = [d.note_progress('click', 'NOT clicked: you already pressed that control') for _ in range(5)]
check('five refusals in a row ask', ref[:4] == [False] * 4 and ref[4] is True, str(ref))
d = det()
for _ in range(4): d.note_progress('click', SAME)                    # baseline + 3 stalls
d.note_progress('use_task', 'web-search found 12 results')           # a tool returned something: progress
check('a useful step resets the stuck counter', d._stuck == 0)
d = det()
for _ in range(4): d.note_progress('click', SAME)
d.front_url = 'https://www.amtrak.com/tickets/departure.html'        # it finally navigated somewhere new
check('navigating after stalls clears the stall (loading, not stuck)', d.note_progress('click', SAME) is False)

print('== tokens a second (shown with each step)')
check('tokens/s from Ollama counters', m.tok_rate({'eval_count': 100, 'eval_duration': 2_000_000_000}) == 50.0)
check('no counters: no figure', m.tok_rate({}) is None and m.tok_rate({'eval_count': 5, 'eval_duration': 0}) is None)

print('== long output is kept whole in a file')
big = '\n'.join(f'line {i} ' + 'x' * 60 for i in range(400))
keep = os.path.join(tmp, 'work', 'output07.txt')
c = m.clip(big, keep=keep)
check('cut output names the file it is saved in', keep in c and 'not shown' in c, c[2400:2700])
check('the file holds every line', os.path.exists(keep) and open(keep, encoding='utf-8').read().count('\n') == 400)
short_keep = os.path.join(tmp, 'work', 'output08.txt')
check('short output is not saved', m.clip('hello', keep=short_keep) == 'hello' and not os.path.exists(short_keep))
check('no keep: the old advice', 'Get-Content <file>' in m.clip(big))

print('== checkpoint: steps past the last 14 are kept in short, and the person\'s words in full')
def long_run(n=20):
    a = object.__new__(m.Agent)
    a.a = types.SimpleNamespace(task='Clean up the Downloads folder'); a.before = a.learned = a.macro = None
    a.similar, a.look_n, a.logins = [], 0, []
    a.qa = [{'q': '(correction)', 'a': 'leave the PDFs alone'}]
    a.steps = [{'action': 'write_file', 'path': 'C:\\work\\plan.txt'}]
    a.log = [{'n': 1, 'do': 'run: Get-ChildItem Downloads', 'result': 'exit 0\n120 files'},
             {'n': 2, 'do': 'THE PERSON SAYS', 'result': 'leave the PDFs alone'}] + \
            [{'n': i, 'do': f'run: step {i}', 'result': 'FAILED: access denied' if i == 5 else f'exit 0\nok {i}'} for i in range(3, n + 1)]
    return a
pr = long_run().prompt()
check('a correction from step 2 is still in the prompt at step 20', 'leave the PDFs alone' in pr)
check('older steps get one line each', '1. run: Get-ChildItem Downloads -> exit 0: 120 files' in pr and '5. run: step 5 -> FAILED: access denied' in pr, pr[:900])
check('files the run wrote are listed', 'C:\\work\\plan.txt' in pr)
check('the last 14 steps stay in full', 'WHAT YOU HAVE DONE LATELY' in pr and 'ok 20' in pr)
check('a short run has no checkpoint', 'WHERE THINGS STAND' not in long_run(10).prompt())
ck = long_run(80).checkpoint(long_run(80).log[:-14], keep=30)
check('a very long run keeps the last 30 older steps', 'steps before these' in ck and ck.count('\n    ') <= 32, ck[:300])

print('== files it changed are checked before done (once)')
def wrote(path):
    a = object.__new__(m.Agent); a.unchecked, a.check_asked = {path.lower(): path}, False
    return a
rep = os.path.join(tmp, 'Report.txt'); open(rep, 'w').write('x')
a = wrote(rep)
check('a file nobody looked at since is caught', a.unchecked_files() == [rep])
a.note_checks('look', 'Report.txt'); check('a look does not count as checking a file', bool(a.unchecked_files()))
a.note_checks('shell', f'Get-Content "{rep}"'); check('reading it back counts', a.unchecked_files() == [])
a = wrote(rep); a.note_checks('python', 'print(open("report.txt").read())'); check('a script that names it counts', a.unchecked_files() == [])
a = wrote(rep); a.check_asked = True; check('asked once, never twice', a.unchecked_files() == [])
a = wrote(os.path.join(tmp, 'gone.txt')); check('a file that is gone is not asked about', a.unchecked_files() == [])
check('an agent built without the tracker asks nothing', object.__new__(m.Agent).unchecked_files() == [])

print('== past_runs: find earlier runs on this PC')
logs = os.path.join(tmp, 'runs')
def mkrun(name, state, events):
    d = os.path.join(logs, name); os.makedirs(d)
    if state: json.dump(state, open(os.path.join(d, 'state.json'), 'w'))
    with open(os.path.join(d, 'events.jsonl'), 'w') as f:
        for e in events: f.write(json.dumps(e) + '\n')
    return d
r1 = mkrun('20261210-091500-a', {'task': 'Fix the printer spooler', 'outcome': 'done', 'answer': 'Restarted the Spooler service; test page printed.', 'steps': []},
           [{'kind': 'act', 'text': 'run: Restart-Service Spooler', 'detail': 'Restart-Service Spooler'}])
r2 = mkrun('20261212-140000-b', {'task': 'Update the Wi-Fi driver', 'outcome': 'gave_up', 'answer': 'The installer needs admin.', 'steps': []},
           [{'kind': 'error', 'text': 'pnputil failed: access denied'}])
r3 = mkrun('20261216-080000-c', None, [{'kind': 'start', 'text': 'Check printer toner levels'}])
f = m.search_runs('printer spooler', logs=logs)
check('the best match comes first', f and f[0]['dir'] == r1 and f[0]['when'] == '2026-12-10 09:15', str(f[:1]))
check('a run with no state.json is still found', any(x['dir'] == r3 and x['outcome'] == 'unfinished' for x in m.search_runs('printer', logs=logs)))
check('"failed" finds runs that did not finish', [x['dir'] for x in m.search_runs('failed driver', logs=logs)] == [r2])
check('matching lines are given back', any('Restart-Service' in l for l in f[0]['match']))
check('the run that is asking is skipped', all(x['dir'] != r1 for x in m.search_runs('spooler', logs=logs, skip=r1)))
check('no match says so', m.format_runs([], 'tax forms') == 'No earlier run on this PC matches "tax forms".')
check('only stop words: nothing', m.search_runs('what did you do last time', logs=logs) == [])
check('past_runs is an action the model can choose', 'past_runs' in m.ACTION_NAMES and 'past_runs' in m.DECIDE['properties']['action']['enum'])
check('past_runs is described to the model', 'past_runs    text =' in m.ACTIONS)

print('== no graphics card for models (RTX pulled, iGPU only, or none): small model, more time, plain words')
OA_DIR = os.path.join(os.path.dirname(os.path.dirname(HERE)), 'openadapt')
R = types.SimpleNamespace
err = R(returncode=9, stdout="NVIDIA-SMI has failed because it couldn't communicate with the NVIDIA driver. Make sure that the latest NVIDIA driver is installed and running.\n")
real_which = m.shutil.which
m.shutil.which = lambda n: 'C:\\Windows\\System32\\nvidia-smi.exe' if n == 'nvidia-smi' else real_which(n)
check('nvidia-smi printing its error (card pulled, driver left) gives 0, no crash', m.nvidia_gb(lambda *a, **k: err) == 0)
check('the same text with exit code 0 still gives 0', m.nvidia_gb(lambda *a, **k: R(returncode=0, stdout=err.stdout)) == 0)
check('a 16 GB card reads 16', m.nvidia_gb(lambda *a, **k: R(returncode=0, stdout='16380\n')) == 16.0)
check('two cards add up', m.nvidia_gb(lambda *a, **k: R(returncode=0, stdout='8192\n8192\n')) == 16.0)
def boom(*a, **k): raise OSError('cannot run')
check('nvidia-smi that will not start gives 0', m.nvidia_gb(boom) == 0)
m.shutil.which = lambda n: None if n == 'nvidia-smi' else real_which(n)
check('no nvidia-smi at all gives 0', m.nvidia_gb() == 0)
m.shutil.which = real_which
old_env = {k: os.environ.get(k) for k in ('OCC_VRAM_GB', 'FK_VRAM_GB')}
os.environ['OCC_VRAM_GB'] = ''; os.environ['FK_VRAM_GB'] = '0'
check('FK_VRAM_GB=0 from the page means no card', m.vram_gb() == 0)
os.environ['OCC_VRAM_GB'] = '16'
check('OCC_VRAM_GB set by hand wins', m.vram_gb() == 16)
for k, v in old_env.items():
    if v is None: os.environ.pop(k, None)
    else: os.environ[k] = v
for name, kind in [('Intel(R) UHD Graphics P630', 'built-in'), ('Intel(R) Iris(R) Xe Graphics', 'built-in'),
                   ('AMD Radeon(TM) Graphics', 'built-in'), ('AMD Radeon 780M Graphics', 'built-in'), ('Intel(R) Arc(TM) Graphics', 'built-in'),
                   ('NVIDIA GeForce RTX 4060 Ti', 'card'), ('AMD Radeon RX 7800 XT', 'card'), ('AMD Radeon(TM) RX 6600', 'card'),
                   ('Intel(R) Arc(TM) A770 Graphics', 'card'), ('Microsoft Basic Display Adapter', 'none'), ('Microsoft Remote Display Adapter', 'none')]:
    check(f'"{name}" is {kind}', m.gpu_kind(name) == kind, m.gpu_kind(name))
# platform.ps1 says the same about each name (the same patterns, checked here without PowerShell)
ps = open(os.path.join(OA_DIR, 'platform.ps1'), encoding='utf-8').read()
import re as _re
pats = _re.findall(r"\$n -match '\(\?i\)([^']+)'", ps)
pypats = _re.findall(r"re\.search\(r'([^']+)', n, re\.I\)", open(AGENT, encoding='utf-8').read())
check('platform.ps1 Get-GpuKind and occ_agent.py gpu_kind use the same patterns', len(pats) == 3 and pats == pypats[:3], f'{pats} vs {pypats[:3]}')
check('platform.ps1 no longer casts nvidia-smi output straight to a number', '[double]$_ }' not in ps.split('function Get-NvidiaVramGB')[0].split('function Get-VramGB')[1])
llm = open(os.path.join(OA_DIR, 'llm.ps1'), encoding='utf-8-sig').read()
lst = _re.search(r"FkCpuAgentModels = @\(([^)]*)\)", llm)
check('llm.ps1 FkCpuAgentModels is the same list as CPU_PREFER', lst and _re.findall(r"'([^']+)'", lst.group(1)) == m.CPU_PREFER)

sizes = {'gemma4:12b': 9.6e9, 'qwen3-vl:8b': 6.1e9, 'gemma4:e4b': 9.6e9, 'qwen3.5:4b': 3.4e9, 'lfm3:1.7b': 1.2e9}
jon = {'gemma4:12b', 'qwen3-vl:8b', 'qwen3.5:4b', 'bonsai-2:4b', 'gemma4:e4b', 'lfm3:1.7b'}
name, note = m.pick_model(jon, '', 0, sizes)
check('no card, nothing set: the first small model', name == 'gemma4:e4b' and 'processor' in note, f'{name} {note}')
name, note = m.pick_model(jon, '', 16, sizes)
check('16 GB card, nothing set: gemma4:12b as before, nothing to say', name == 'gemma4:12b' and note == '', f'{name} {note}')
name, note = m.pick_model(jon, 'gemma4:12b', 0, sizes)
check('no card, gemma4:12b in settings: swapped for a small one, and said', name == 'gemma4:e4b' and 'your setting' in note and 'gemma4:12b' in note, f'{name} {note}')
name, note = m.pick_model(jon, 'gemma4:12b', 16, sizes)
check('a card, gemma4:12b in settings: kept (a model that only partly fits is not swapped)', name == 'gemma4:12b' and note == '')
name, note = m.pick_model(jon, 'qwen3.5:4b', 0, sizes)
check('no card, a small model in settings: kept', name == 'qwen3.5:4b' and note == '')
name, note = m.pick_model({'gemma4:12b', 'qwen3-vl:8b'}, '', 0, sizes)
check('no card and only the card-sized models: the smaller of them (qwen3-vl:8b, not gemma4:12b)', name == 'qwen3-vl:8b', f'{name} {note}')
name, note = m.pick_model({'gemma4:12b'}, 'gemma4:12b', 0, sizes)
check('no card, only the big model in settings: kept, and said', name == 'gemma4:12b' and 'slow' in note)
name, note = m.pick_model({'mystery:3b'}, '', 0, {'mystery:3b': 2e9})
check('no card, an unknown small model: used, no warning about speed', name == 'mystery:3b' and 'slow' not in note)
check('nothing installed: no model', m.pick_model(set(), '', 0)[0] is None)
check('a 9.6 GB file that is in the small list counts as small (gemma4:e4b)', m.small_model('gemma4:e4b', sizes))
check('qwen3-vl:8b (6.1 GB) counts as small enough', m.small_model('qwen3-vl:8b', sizes))
check('gemma4:12b does not', not m.small_model('gemma4:12b', sizes))
ps_out = {'models': [{'name': 'gemma4:12b', 'model': 'gemma4:12b', 'size': 9_600_000_000, 'size_vram': 0}]}
check('Ollama /api/ps with size_vram 0 reads as the processor', m.placement(ps_out, 'gemma4:12b') == 'cpu')
check('all of it in graphics memory reads as the card', m.placement({'models': [{'name': 'x:4b', 'size': 100, 'size_vram': 100}]}, 'x:4b') == 'gpu')
check('part of it reads as split', m.placement({'models': [{'name': 'x:4b', 'size': 100, 'size_vram': 40}]}, 'x:4b') == 'split')
check('not loaded reads as nothing', m.placement({'models': []}, 'x:4b') == '')

# after the first answer: on the processor though a card was expected -> switch to a small model, and say so
said = []
pa = object.__new__(m.Agent)
pa.io = types.SimpleNamespace(emit=lambda kind, text, **k: said.append((kind, text)))
pa.m = types.SimpleNamespace(url='http://127.0.0.1:1', name='gemma4:12b', gpu=16, sizes=sizes, installed=sorted(jon), last={'tok_s': 2.1}, ctx=16384)
real_http, real_model = m._http, m.Model
m._http = lambda url, body=None, timeout=900: ps_out
m.Model = lambda url, wanted='', ctx=16384, gpu=None, quiet=False: types.SimpleNamespace(name=wanted, gpu=gpu, ctx=ctx, last={}, installed=sorted(jon), url=url, sizes=sizes)
asyncio.run(pa.check_placement())
check('a card was expected but the model runs on the processor: switches to the small one', pa.m.name == 'gemma4:e4b' and pa.m.gpu == 0, pa.m.name)
check('...and says so with the speed', said and 'processor' in said[-1][1] and '2.1 tokens/s' in said[-1][1] and 'gemma4:e4b' in said[-1][1], str(said))
said.clear(); pa.placed = False
pa.m = types.SimpleNamespace(url='http://127.0.0.1:1', name='gemma4:e4b', gpu=0, sizes=sizes, installed=sorted(jon), last={}, ctx=8192)
asyncio.run(pa.check_placement())
check('no card expected (the start already said so): nothing more to say', not said and pa.m.name == 'gemma4:e4b')
m._http, m.Model = real_http, real_model

print('== laptop fixes (2026-12-21): a named task runs at once, thinking closed, screen actions only with a screen')
tk = [{'id': 'game-demo', 'title': 'Show off: play Minesweeper, Solitaire and SkiFree', 'risk': 'reversible', 'macro': '',
       'keywords': ['demo', 'show', 'play', 'game', 'minesweeper', 'solitaire', 'skifree', 'games', 'off', 'hard', 'expert', 'easy', 'beginner'],
       'params': [{'name': 'game', 'required': False, 'default': 'all', 'pattern': '^(all|minesweeper|solitaire|skifree)?$'},
                  {'name': 'level', 'required': False, 'default': 'medium', 'pattern': '^(easy|beginner|medium|intermediate|hard|expert)?$'}]},
      {'id': 'web-search', 'title': 'Look something up on the web', 'risk': 'read', 'macro': '', 'keywords': ['search', 'look', 'web', 'find'],
       'params': [{'name': 'query', 'required': True, 'default': '', 'pattern': ''}]},
      {'id': 'send-report', 'title': 'Send the report', 'risk': 'irreversible', 'macro': '', 'keywords': ['report', 'mail', 'weekly'], 'params': []}]
hit = m.match_task('Play Minesweeper on hard', tk)
check('"Play Minesweeper on hard" runs game-demo at once, game=minesweeper, level=hard',
      hit and hit[0]['id'] == 'game-demo' and hit[1] == {'game': 'minesweeper', 'level': 'hard'}, str(hit and hit[1]))
hit = m.match_task('play solitaire', tk)
check('"play solitaire": game=solitaire, level keeps its default', hit and hit[1] == {'game': 'solitaire', 'level': 'medium'}, str(hit and hit[1]))
check('a request that asks for more than the task goes to the model', m.match_task('play minesweeper and email me the time', tk) is None)
check('one generic word is not enough ("show me my disk space")', m.match_task('show me my disk space', tk) is None)
check('a task whose needed setting the request does not give goes to the model', m.match_task('web-search', tk) is None)
check('a task that cannot be undone never runs without the model', m.match_task('send-report weekly report', tk) is None)
check('a long request goes to the model', m.match_task('play minesweeper but first close every window that is open on the screen right now ok', tk) is None)
out = ('exit 0\n\n  OPEN CRUISE CONTROL - GAME DEMO\n>> Minesweeper: opens every square\n   won Expert (30x16, 99 mines) in 81.2s: 300 clicks\n\n'
       '  Demo summary\n   Minesweeper  won Expert (30x16, 99 mines) in 81.2s: 300 clicks, 2 forced guess(es), try 1\n\nResult: ok\n')
check('the task\'s own summary is the answer', m.task_answer(out).startswith('Minesweeper  won Expert (30x16, 99 mines)'), m.task_answer(out))

# the whole run: no model at all (NoModel raises if asked), the task's result is the answer
rd = tempfile.mkdtemp(prefix='occ-direct-')
tf = os.path.join(rd, 'tasks.json'); json.dump(tk, open(tf, 'w'))
args = types.SimpleNamespace(task='play minesweeper on hard', tasks=tf, learned='', after='', approve='never', max_steps=5, ctx=8192,
                             macro='', params='', unattended=False, approved=False, repair_ok=False, ui='page', voice=False, model='',
                             ollama='', log_journey=False)
ran = []
real_run_task = m.run_task
m.run_task = lambda task, params, io, work: (ran.append((task['id'], dict(params))) or (0, out))
try:
    ag = m.Agent(args, m.NoModel('no model in this test'), m.IO('page', rd), rd)
    outcome = asyncio.run(ag.run())
except Exception as e:
    outcome = f'crashed: {e}'
m.run_task = real_run_task
st = json.load(open(os.path.join(rd, 'state.json'))) if os.path.exists(os.path.join(rd, 'state.json')) else {}
check('a named task runs with no model step and finishes done', outcome == 'done' and st.get('outcome') == 'done', f'{outcome} {st.get("answer")}')
check('...with the settings from the request', ran == [('game-demo', {'game': 'minesweeper', 'level': 'hard'})], str(ran))
check('...and its own result as the answer', 'won Expert' in st.get('answer', ''), st.get('answer', ''))

gd = open(os.path.join(OA_DIR, 'skills', 'game-demo.ps1'), encoding='utf-8').read()
jj = json.load(open(os.path.join(OA_DIR, 'journeys', '19-game-demo', 'journey.json'), encoding='utf-8-sig'))
check('game-demo.ps1 takes -Level and maps hard to Expert', "'^(hard|expert|difficult)$' { 'expert' }" in gd and "'--level', $Level" in gd)
check('the game task passes the level through', jj['commands'][0]['args'].get('Level') == '{param:level}' and any(p['name'] == 'level' for p in jj['params']))
check('tasks.json carries each task\'s keywords', 'keywords = @(' in open(os.path.join(OA_DIR, 'trust.ps1'), encoding='utf-8-sig').read())

check('qwen3-vl:4b thinks; its -instruct twin does not', m.THINKS.match('qwen3-vl:4b') and not m.THINKS.match('qwen3-vl:4b-instruct') and not m.THINKS.match('gemma4:e4b'))
check('the twin of qwen3-vl:4b is qwen3-vl:4b-instruct', m.instruct_twin('qwen3-vl:4b') == 'qwen3-vl:4b-instruct' and m.instruct_twin('qwen3-vl:8b:latest'.replace(':latest', '')) == 'qwen3-vl:8b-instruct')
lap = {'qwen3-vl:4b', 'lfm3:1.7b'}
name, note = m.pick_model(lap, '', 0, {'qwen3-vl:4b': 3.3e9, 'lfm3:1.7b': 1.2e9})
check('the laptop (qwen3-vl:4b only, no card): it is used, its thinking is closed, and it says how to get the faster twin',
      name == 'qwen3-vl:4b' and 'qwen3-vl:4b-instruct' in note and 'Add it' in note, f'{name} {note}')
name, note = m.pick_model(lap | {'qwen3-vl:4b-instruct'}, '', 0, {})
check('with the twin installed, the twin is picked', name == 'qwen3-vl:4b-instruct', name)
name, note = m.pick_model(lap | {'qwen3-vl:4b-instruct'}, 'qwen3-vl:4b', 16, {})
check('qwen3-vl:4b in settings and the twin installed: the twin, and the setting stays', name == 'qwen3-vl:4b-instruct' and 'setting stays qwen3-vl:4b' in note, note)
sent = []
real_http = m._http
def fake_http(url, body=None, timeout=900):
    if url.endswith('/api/tags'): return {'models': [{'name': 'qwen3-vl:4b', 'size': 3.3e9}]}
    if url.endswith('/api/show'): return {'capabilities': ['completion', 'vision', 'thinking']}
    sent.append(body); return {'message': {'content': json.dumps({'action': 'done', 'text': 'x'})}, 'done_reason': 'stop'}
m._http = fake_http
try:
    mm = m.Model('http://127.0.0.1:1', '', 8192, gpu=0)
    mm.json('sys', 'user', m.DECIDE)
    check('a thinker gets an empty think block to answer from (its thinking closed for it)',
          sent and sent[-1]['messages'][-1] == {'role': 'assistant', 'content': m.CLOSED_THINK} and sent[-1].get('think') is False, str(sent[-1]['messages'][-1] if sent else ''))
finally:
    m._http = real_http

sa = object.__new__(m.Agent); sa.no_screen = True
enum = sa.decide_schema()['properties']['action']['enum']
check('no screen control: the model is never offered look, click, open_app...', not set(m.SCREEN_ACTIONS) & set(enum) and 'use_task' in enum and 'shell' in enum)
check('...and the full list is untouched for other runs', 'click' in m.DECIDE['properties']['action']['enum'])
sa.no_screen = False
check('with screen control, every action is offered', sa.decide_schema() is m.DECIDE)

print('== Citrix and remote desktops: no clipboard, files through a shared folder')
check('a folder on this PC is \\\\Client\\D$\\... inside Citrix', m.inside_path('D:\\OCC-transfer') == '\\\\Client\\D$\\OCC-transfer', m.inside_path('D:\\OCC-transfer'))
check('a mapped drive is its share inside', m.inside_path('H:\\work', '\\\\fs01\\home\\jon') == '\\\\fs01\\home\\jon\\work')
check('a share stays as it is', m.inside_path('\\\\srv\\share\\OCC') == '\\\\srv\\share\\OCC')
st = os.path.join(tmp, 'settings.json')
json.dump({'agent': {'model': ''}, 'citrix': {'mode': 'auto', 'shared': 'D:\\OCC-transfer'}}, open(st, 'w'))
cs = m.citrix_settings(st)
check('settings.json citrix: mode, folder, and the inside path worked out', cs == {'mode': 'auto', 'shared': 'D:\\OCC-transfer', 'inside': '\\\\Client\\D$\\OCC-transfer'}, str(cs))
check('no citrix block: auto, no folder', m.citrix_settings(os.path.join(tmp, 'none.json')) == {'mode': 'auto', 'shared': '', 'inside': ''})
said = []
cx = object.__new__(m.Agent); cx.io = types.SimpleNamespace(emit=lambda kind, text, **k: said.append(text)); cx.citrix = cs
cx.front_title, cx.front_app = 'Patient chart - Citrix Viewer', 'CDViewer'
r = cx.clipboard_refused('key', 'ctrl+v')
check('auto: ctrl+v into a Citrix window is refused, with the shared folder to use', 'NOT done' in r and 'D:\\OCC-transfer' in r and '\\\\Client\\D$\\OCC-transfer' in r, r)
check('...and so is Set-Clipboard in a command', 'NOT done' in cx.clipboard_refused('shell', 'Set-Clipboard -Value $t'))
check('typing is fine', cx.clipboard_refused('type', 'hello') == '')
cx.front_title, cx.front_app = 'Untitled - Notepad', 'notepad'
check('auto: copy and paste in an ordinary window is left alone', cx.clipboard_refused('key', 'ctrl+v') == '')
cx.citrix = dict(cs, mode='on')
check('on: refused in every window', 'NOT done' in cx.clipboard_refused('key', 'ctrl+c'))
cx.citrix = dict(cs, mode='off'); cx.front_title = 'Citrix Viewer'
check('off: never refused', cx.clipboard_refused('key', 'ctrl+v') == '')
cx.citrix = {'mode': 'on', 'shared': '', 'inside': ''}
check('no shared folder yet: says where to choose one', 'Settings > Citrix' in cx.clipboard_refused('key', 'ctrl+v'))
sp = object.__new__(m.Agent); sp.soul = 'soul'; sp.tasks = []; sp.work = tmp; sp.no_screen = False; sp.citrix = cs
sysm = sp.system()
check('the model is told about the shared folder on both sides', 'D:\\OCC-transfer' in sysm and '\\\\Client\\D$\\OCC-transfer' in sysm and 'never use the clipboard' in sysm.replace('\n', ' '))
sp.citrix = dict(cs, mode='off')
check('Citrix mode off: nothing about it in the prompt', 'Citrix and remote desktops' not in sp.system())

print('== playbooks: saved steps replay with no model (asked 2026-12-22)')
pb = m.compile_playbook({'task': 'tidy downloads', 'steps': [
    {'action': 'shell', 'text': 'Get-ChildItem $HOME\\Downloads'}, {'action': 'write_file', 'path': 'C:\\x\\r.txt', 'text': 'done'}]})
check('a run of commands and files becomes a playbook', pb and [x['action'] for x in pb['steps']] == ['shell', 'write_file'] and pb['steps'][1]['text'] == 'done', str(pb))
check('a run with screen steps does not (it depends on what the screen shows)', m.compile_playbook({'steps': [{'action': 'shell', 'text': 'x'}, {'action': 'click'}]}) is None)
check('a file step whose text was not kept does not', m.compile_playbook({'steps': [{'action': 'write_file', 'path': 'x'}]}) is None)
tu = m.load_playbook(os.path.join(OA_DIR, 'journeys', '34-tune-up'))
check('the Tune-up playbook loads', tu and len(tu['steps']) == 12, str(tu and len(tu['steps'])))
drv = [x for x in (tu or {}).get('steps', []) if '-Part drivers' in x['text'] and 'drivers-list' not in x['text']]
check('...its driver step can\'t-undo (asks first) and comes after the restore point step',
      drv and drv[0]['risk'] == 'cant_undo' and [x['text'] for x in tu['steps']].index(drv[0]['text']) > [i for i, x in enumerate(tu['steps']) if 'restorepoint' in x['text']][0])
tus = open(os.path.join(OA_DIR, 'skills', 'tune-up.ps1'), encoding='utf-8-sig').read()
check('tune-up.ps1 refuses drivers without a restore point from the last day, never restarts, never /ResetBase',
      'TotalHours -lt 24' in tus and "Stop-Part 5 'no restore point" in tus and 'Restart-Computer' not in tus
      and '/ResetBase' not in tus.replace('never /ResetBase', ''))
check('nothing in it is past plain ASCII (Windows PowerShell 5.1)', all(ord(c) < 128 for c in tus))
tkj = json.load(open(os.path.join(OA_DIR, 'journeys', '34-tune-up', 'journey.json'), encoding='utf-8-sig'))
check('"Tune up this PC" names the playbook task (it can\'t-undo, but each such step asks)',
      m.match_task('tune up this PC', [{'id': 'tune-up', 'title': tkj['title'], 'risk': 'irreversible', 'keywords': tkj['keywords'], 'playbook': 'x', 'params': []}]) is not None)
check('...an irreversible task without a playbook still never does', m.match_task('tune up this PC', [{'id': 'tune-up', 'title': tkj['title'], 'risk': 'irreversible', 'keywords': tkj['keywords'], 'params': []}]) is None)

pf = tempfile.mkdtemp(prefix='occ-pb-')
json.dump({'title': 'Test playbook'}, open(os.path.join(pf, 'journey.json'), 'w'))
json.dump({'steps': [
    {'label': 'one', 'action': 'shell', 'text': 'echo {oa}', 'risk': 'auto'},
    {'label': 'skip me', 'action': 'shell', 'text': 'echo two', 'risk': 'auto', 'before': 'check-two'},
    {'label': 'three', 'action': 'shell', 'text': 'echo three', 'risk': 'cant_undo', 'optional': True},
    {'label': 'four', 'action': 'shell', 'text': 'echo four', 'risk': 'auto', 'on_fail': 'continue'},
    {'label': 'five', 'action': 'shell', 'text': 'echo five', 'risk': 'auto', 'on_fail': 'stop'}]}, open(os.path.join(pf, 'playbook.json'), 'w'))
def pb_run(answers, fails_at=(), approve='cant_undo'):
    rd = tempfile.mkdtemp(prefix='occ-pbrun-')
    args = types.SimpleNamespace(task='', tasks='', learned='', after='', approve=approve, max_steps=5, ctx=8192, playbook=pf,
                                 macro='', params='', unattended=False, approved=False, repair_ok=False, ui='page', voice=False, model='',
                                 ollama='', log_journey=False)
    args.task = 'Test playbook'
    ran, asked = [], []
    ag = m.Agent(args, m.NoModel('no model in this test'), m.IO('page', rd), rd)
    ag.io.ask = lambda kind, what, choices=None, **k: (asked.append(what) or (answers.pop(0) if answers else None))
    async def fake_do(n, act, text, tgt, risk, dec):
        ran.append(text)
        return 'exit 1\nResult: fail' if any(f in text for f in fails_at) else 'exit 0\nok'
    ag.do = fake_do
    real = m.run_shell
    m.run_shell = lambda cmd, io, work, step=0: (1, 'nothing to do') if cmd == 'check-two' else (0, '')
    try: outcome = asyncio.run(ag.run())
    except Exception as e: outcome = f'crashed: {e}'
    finally: m.run_shell = real
    st = json.load(open(os.path.join(rd, 'state.json'))) if os.path.exists(os.path.join(rd, 'state.json')) else {}
    nowj = json.load(open(os.path.join(rd, 'now.json'))) if os.path.exists(os.path.join(rd, 'now.json')) else {}
    return outcome, ran, asked, st, nowj
outcome, ran, asked, st, nowj = pb_run(['Yes, do it'])
check('a playbook runs with no model and finishes done', outcome == 'done', f'{outcome} {st.get("answer")}')
check('...{oa} becomes the kit\'s openadapt folder', ran and ran[0] == 'echo ' + m.OA, str(ran[:1]))
check('...a step whose check finds nothing to do is skipped', 'echo two' not in ran, str(ran))
check('...a step that can\'t be undone asks first, even so', len(asked) == 1 and 'three' in asked[0] and 'echo three' in ran, str(asked))
check('...now.json says done, with the step count', nowj.get('state') == 'done' and nowj.get('total') == 5, str(nowj))
outcome, ran, asked, st, nowj = pb_run(['No'])
check('a no to an optional step skips just that step', outcome == 'done' and 'echo three' not in ran and 'echo five' in ran, f'{outcome} {ran}')
outcome, ran, asked, st, nowj = pb_run([], approve='never')
check('"never ask" still asks before a step that can\'t be undone (nobody answers: not done)', asked and 'echo three' not in ran, f'{asked} {ran}')
outcome, ran, asked, st, nowj = pb_run(['Yes, do it'], fails_at=('four',))
check('on_fail continue: a failed step is reported and the rest runs', outcome == 'done' and 'echo five' in ran, f'{outcome} {ran}')
outcome, ran, asked, st, nowj = pb_run(['Yes, do it'], fails_at=('five',))
check('on_fail stop: the run stops and says which step', outcome == 'gave_up' and 'five' in st.get('answer', ''), f'{outcome} {st.get("answer")}')
check('...now.json says problem', nowj.get('state') == 'problem', str(nowj))
outcome, ran, asked, st, nowj = pb_run(['Yes, do it'], fails_at=(m.OA,))
check('a failed step with no rule and no model stops (it never guesses)', outcome == 'gave_up' and ran == ['echo ' + m.OA], f'{outcome} {ran}')

rd = tempfile.mkdtemp(prefix='occ-pbdirect-')
tf = os.path.join(rd, 'tasks.json'); json.dump([{'id': 'test-pb', 'title': 'Test playbook', 'risk': 'irreversible', 'keywords': [], 'playbook': pf, 'params': [], 'macro': ''}], open(tf, 'w'))
args = types.SimpleNamespace(task='test playbook', tasks=tf, learned='', after='', approve='cant_undo', max_steps=5, ctx=8192, playbook='',
                             macro='', params='', unattended=False, approved=False, repair_ok=False, ui='page', voice=False, model='',
                             ollama='', log_journey=False)
ag = m.Agent(args, m.NoModel('no model in this test'), m.IO('page', rd), rd)
ran = []
ag.io.ask = lambda kind, what, choices=None, **k: 'Yes, do it'
async def fake_do2(n, act, text, tgt, risk, dec): ran.append(text); return 'exit 0\nok'
ag.do = fake_do2
real = m.run_shell; m.run_shell = lambda cmd, io, work, step=0: (0, '')
try: outcome = asyncio.run(ag.run())
except Exception as e: outcome = f'crashed: {e}'
finally: m.run_shell = real
check('a request that names a playbook task runs its steps here, with no model step', outcome == 'done' and len(ran) == 5, f'{outcome} {ran}')

print('== portable apps')
pa = tempfile.mkdtemp(prefix='occ-pa-')
os.makedirs(os.path.join(pa, 'FirefoxPortable', 'App', 'AppInfo'))
open(os.path.join(pa, 'FirefoxPortable', 'App', 'AppInfo', 'appinfo.ini'), 'w').write('[Details]\nName=Mozilla Firefox, Portable Edition\nCategory=Internet\n[Control]\nStart=FirefoxPortable.exe\n')
os.makedirs(os.path.join(pa, 'Broken', 'App', 'AppInfo'))
open(os.path.join(pa, 'Broken', 'App', 'AppInfo', 'appinfo.ini'), 'w').write('[Details]\nName=No start line\n')
apps = m.portable_apps([pa])
check('PortableApps.com apps are found by their appinfo.ini, with name, category and the program to start',
      apps == [{'name': 'Mozilla Firefox, Portable Edition', 'category': 'Internet', 'exe': os.path.join(pa, 'FirefoxPortable', 'FirefoxPortable.exe')}], str(apps))
pp = open(os.path.join(OA_DIR, 'platform.ps1'), encoding='utf-8-sig').read()
check('the tray uses the same rule (platform.ps1 Get-PortableApps)', 'function Get-PortableApps' in pp and "'App\\AppInfo\\appinfo.ini'" in pp)
tray = open(os.path.join(os.path.dirname(OA_DIR), 'tools', 'occ-tray.ps1'), encoding='utf-8-sig').read()
check('the tray watches now.json and has the new menus, in plain ASCII', all(x in tray for x in ("'now.json'", 'Quick tasks', 'Portable apps', 'Ask OCC', 'ShowContextMenu', '--warm')) and all(ord(c) < 128 for c in tray))

print(f'{"ALL PASSED" if not fails else str(fails) + " FAILED"}')
sys.exit(1 if fails else 0)
