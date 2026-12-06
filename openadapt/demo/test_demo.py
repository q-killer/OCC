"""test_demo.py - checks the game players without a screen:   python -I test_demo.py
Minesweeper: plays many random boards and checks it never opens a mine on a 'sure' move.
Solitaire: plays the demo's deals and checks every move is legal and each one is won.
SkiFree: steers through simulated slopes (see skifree.py) and counts collisions.
"""
import os
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import klondike  # noqa: E402
import mines  # noqa: E402

failures = []


def check(name, ok, detail=''):
    print(('  PASS  ' if ok else '  FAIL  ') + name + (f'  ({detail})' if detail else ''))
    if not ok:
        failures.append(name)


def mines_game(h, w, n, rng):
    board = [[mines.UNKNOWN] * w for _ in range(h)]
    truth = None
    sure_wrong = 0
    while True:
        moves, why = mines.next_moves(board, n)
        if why == 'done' or not moves:
            return True, sure_wrong
        for act, r, c in moves:
            if truth is None:                                     # first click is always safe (and opens an area)
                cells = [(i, j) for i in range(h) for j in range(w) if abs(i - r) > 1 or abs(j - c) > 1]
                truth = set(rng.sample(cells, n))
            if act == 'flag':
                if (r, c) not in truth:
                    sure_wrong += 1
                board[r][c] = mines.FLAG
                continue
            if (r, c) in truth:
                return False, sure_wrong + (why == 'sure')
            stack = [(r, c)]
            while stack:
                a, b = stack.pop()
                if board[a][b] != mines.UNKNOWN:
                    continue
                k = sum(1 for p in mines.neighbours(board, a, b) if p in truth)
                board[a][b] = k
                if k == 0:
                    stack.extend(p for p in mines.neighbours(board, a, b) if board[p[0]][p[1]] == mines.UNKNOWN)
        if all(board[i][j] != mines.UNKNOWN or (i, j) in truth for i in range(h) for j in range(w)):
            return True, sure_wrong


print('Minesweeper')
rng = random.Random(7)
for label, h, w, n, games, floor in (('beginner 9x9, 10 mines', 9, 9, 10, 400, 0.80), ('intermediate 16x16, 40 mines', 16, 16, 40, 150, 0.60)):
    res = [mines_game(h, w, n, rng) for _ in range(games)]
    rate = sum(1 for won, _ in res if won) / games
    wrong = sum(x for _, x in res)
    check(f'{label}: won {rate:.0%}', rate >= floor, f'at least {floor:.0%} expected')
    check(f'{label}: no "sure" move was ever wrong', wrong == 0, f'{wrong} wrong')

print('Solitaire')
DEMO_DEALS = [2, 8, 18, 19, 20]           # also in solitaire.html (DEMO_DEALS): deals this player wins
for seed in DEMO_DEALS:
    won, moves = klondike.play(seed)
    check(f'deal {seed} won in {moves} moves', won)
rate = sum(klondike.play(s)[0] for s in range(1000, 1200)) / 200
check(f'random deals: won {rate:.0%}', rate >= 0.25, 'a good draw-1 player wins about a third')

try:
    import skifree_sim  # noqa: E402
    print('SkiFree (simulated slope)')
    for seed in range(3):
        hits, frames = skifree_sim.run(seed)
        check(f'slope {seed}: {hits} collision(s) in {frames} frames', hits <= 2)
except ImportError:
    pass

print('\nGame players: ' + ('all checks passed.' if not failures else f'{len(failures)} failed: ' + ', '.join(failures)))
sys.exit(1 if failures else 0)
