"""play.py - Open Cruise Control's game demo player.

    python -I play.py minesweeper [--level intermediate] [--tries 5] [--seed N]
    python -I play.py solitaire   [--seed N]
    python -I play.py skifree --exe <ski32.exe> [--seconds 30]
    python -I play.py capture --aumid <Store app id> --title "Minesweeper" --out <folder>
Common: --browser <path> (Chromium/Edge/Chrome), --speed 1.0 (bigger = faster), --headless (tests only)

Minesweeper and Solitaire here are the kit's own classic pages (demo/games), played through a real browser window
with real mouse moves, so an audience can follow every step. The deciding is done by mines.py and klondike.py
from what's visible on the board. The last line printed is  RESULT {json}  for the task to read.
"""
import argparse
import json
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)                                          # -I leaves the script's folder off the path
import klondike  # noqa: E402
import mines  # noqa: E402


def result(**kw):
    print('RESULT ' + json.dumps(kw), flush=True)
    return kw


# ---- browser ----------------------------------------------------------------------------------------------------
def open_page(name, query, args, width, height):
    from playwright.sync_api import sync_playwright
    pw = sync_playwright().start()
    opts = dict(headless=args.headless, args=[f'--window-size={width},{height}', '--disable-features=Translate'])
    tried, browser = [], None
    for how in ([{'executable_path': args.browser}] if args.browser else []) + [{}, {'channel': 'msedge'}, {'channel': 'chrome'}]:
        try:
            browser = pw.chromium.launch(**opts, **how); break
        except Exception as e:                                     # the kit's Chromium, then Edge, then Chrome
            tried.append(str(e).splitlines()[0])
    if not browser:
        pw.stop()
        raise RuntimeError('no browser could be started: ' + ' | '.join(tried))
    page = browser.new_page(viewport={'width': width - 16, 'height': height - 90})
    url = 'file:///' + os.path.join(HERE, 'games', name).replace('\\', '/').lstrip('/') + query
    page.goto(url)
    page.wait_for_function('window.OCC !== undefined')
    return pw, browser, page


class Mouse:
    """Moves the pointer the way a person would, so people watching can follow it."""
    def __init__(self, page, speed):
        self.p, self.speed = page, max(0.2, speed)

    def _go(self, x, y):
        self.p.mouse.move(x, y, steps=max(2, int(10 / self.speed)))

    def click(self, x, y, button='left'):
        self._go(x, y); self.p.mouse.down(button=button); time.sleep(0.03 / self.speed); self.p.mouse.up(button=button)
        time.sleep(0.06 / self.speed)

    def drag(self, x1, y1, x2, y2):
        self._go(x1, y1); self.p.mouse.down(); time.sleep(0.05 / self.speed)
        self.p.mouse.move(x2, y2, steps=max(4, int(16 / self.speed))); time.sleep(0.04 / self.speed)
        self.p.mouse.up(); time.sleep(0.12 / self.speed)


def center(page, elem_id, dy=None):
    r = page.evaluate('id => OCC.rect ? OCC.rect(id) : (b => b && {x: b.left, y: b.top, w: b.width, h: b.height})(document.getElementById(id)?.getBoundingClientRect())', elem_id)
    if not r:
        raise RuntimeError(f'{elem_id} is not on the page')
    return r['x'] + r['w'] / 2, r['y'] + (r['h'] / 2 if dy is None else dy)


# ---- Minesweeper --------------------------------------------------------------------------------------------------
def play_minesweeper(args):
    query = f'?level={args.level}' + (f'&seed={args.seed}' if args.seed is not None else '')
    pw, browser, page = open_page('minesweeper.html', query, args, 760 if args.level != 'expert' else 1000, 640)
    m, t0, clicks, guesses = Mouse(page, args.speed), time.time(), 0, 0
    try:
        for attempt in range(1, args.tries + 1):
            if attempt > 1:
                time.sleep(1.2 / args.speed)
                m.click(*center(page, 'face'))
            while True:
                s = page.evaluate('OCC.state()')
                if s['status'] in ('won', 'lost'):
                    break
                board = [[v if v != 9 else mines.UNKNOWN for v in row] for row in s['cells']]
                moves, why = mines.next_moves(board, s['mines'])
                if why == 'done' or not moves:
                    break
                guesses += why == 'guess'
                for act, r, c in moves:
                    x, y = center(page, f'c-{r}-{c}')
                    m.click(x, y, 'right' if act == 'flag' else 'left'); clicks += 1
            if s['status'] == 'won':
                time.sleep(1.5 / args.speed)
                return result(game='minesweeper', version='classic', result='won', tries=attempt, clicks=clicks, guesses=guesses,
                              seconds=round(time.time() - t0, 1), level=args.level)
        return result(game='minesweeper', version='classic', result='lost', tries=args.tries, clicks=clicks, guesses=guesses,
                      seconds=round(time.time() - t0, 1), level=args.level, note='every try ended on a forced guess')
    finally:
        browser.close(); pw.stop()


# ---- Solitaire ----------------------------------------------------------------------------------------------------
def to_view(s):
    tab = [[((c['card']['r'], c['card']['s']) if c['card'] else None, c['up']) for c in p] for p in s['tableau']]
    top = s['waste'][0] if s['waste'] else None
    waste = [None] * max(0, s['wasteCount'] - 1) + ([(top['r'], top['s'])] if top else [])
    return {'tableau': tab, 'foundation': dict(s['foundation']), 'stock': s['stock'], 'waste': waste}


def card_id(card):
    return f'k-{card[0]}-{card[1]}'


def play_solitaire(args):
    query = f'?seed={args.seed}' if args.seed is not None else ''
    pw, browser, page = open_page('solitaire.html', query, args, 640, 680)
    m, brain, t0, n, stuck = Mouse(page, args.speed), klondike.Brain(), time.time(), 0, 0
    try:
        while True:
            s = page.evaluate('OCC.state()')
            if s['status'] == 'won':
                time.sleep(4 / args.speed)                                    # the bouncing cards
                return result(game='solitaire', version='classic', result='won', moves=n, deal=s['seed'], seconds=round(time.time() - t0, 1))
            v = to_view(s)
            mv = brain.next_move(v)
            if mv[0] == 'stuck':
                return result(game='solitaire', version='classic', result='stuck', moves=n, deal=s['seed'], seconds=round(time.time() - t0, 1),
                              note='no useful moves left; not every deal can be won')
            before = s['moves']
            if mv[0] in ('draw', 'recycle'):
                m.click(*center(page, 'stock'))
            else:
                src = mv[1]
                if src == 'waste':
                    card = v['waste'][-1]
                else:
                    count = 1 if mv[0] == 'foundation' else mv[2]
                    card = v['tableau'][src][-count][0]
                x1, y1 = center(page, card_id(card), dy=10)                   # hold the visible top edge of the card
                if mv[0] == 'foundation':
                    x2, y2 = center(page, f'f-{card[1]}')
                else:
                    dst = v['tableau'][mv[3]]
                    x2, y2 = center(page, card_id(dst[-1][0]), dy=40) if dst else center(page, f't-{mv[3]}')
                m.drag(x1, y1, x2, y2)
            n += 1
            if page.evaluate('OCC.state().moves') == before:
                stuck += 1
                if stuck >= 3:
                    return result(game='solitaire', version='classic', result='failed', moves=n, note=f'the page refused the move {mv}')
            else:
                stuck = 0
    finally:
        browser.close(); pw.stop()


# ---- main ---------------------------------------------------------------------------------------------------------
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('game', choices=['minesweeper', 'solitaire', 'skifree', 'capture'])
    ap.add_argument('--level', default='intermediate', choices=['beginner', 'intermediate', 'expert'])
    ap.add_argument('--tries', type=int, default=5)
    ap.add_argument('--seed', type=int)
    ap.add_argument('--speed', type=float, default=1.0)
    ap.add_argument('--seconds', type=int, default=30)
    ap.add_argument('--exe')
    ap.add_argument('--aumid'); ap.add_argument('--title'); ap.add_argument('--out')
    ap.add_argument('--browser')
    ap.add_argument('--headless', action='store_true')
    args = ap.parse_args()
    try:
        if args.game == 'minesweeper':
            play_minesweeper(args)
        elif args.game == 'solitaire':
            play_solitaire(args)
        elif args.game == 'skifree':
            import winplay
            result(game='skifree', version='original', **winplay.play_skifree(args.exe, args.seconds))
        else:
            import winplay
            result(game=args.title, version='store', **winplay.capture_app(args.aumid, args.title, args.out))
    except Exception as e:
        result(game=args.game, result='failed', note=f'{type(e).__name__}: {e}')
        sys.exit(1)


if __name__ == '__main__':
    main()
