"""mines.py - Minesweeper by deduction, the way a careful person plays.

Board: list of rows; each cell is
    UNKNOWN (-1)   not opened yet
    FLAG    (-2)   marked as a mine
    0..8           opened, with that many mines around it
next_moves(board, mines_total) returns [(action, row, col), ...] with action 'open' or 'flag', plus a reason:
    'sure'   every move follows from the numbers (single-cell and pair rules, then exact counting of the edge)
    'guess'  nothing is certain; one open on the cell least likely to be a mine
"""
from itertools import combinations

UNKNOWN, FLAG = -1, -2


def neighbours(board, r, c):
    h, w = len(board), len(board[0])
    for dr in (-1, 0, 1):
        for dc in (-1, 0, 1):
            if (dr or dc) and 0 <= r + dr < h and 0 <= c + dc < w:
                yield r + dr, c + dc


def constraints(board):
    """Each opened number with closed neighbours -> (frozenset of closed cells, mines still among them)."""
    out = []
    for r, row in enumerate(board):
        for c, v in enumerate(row):
            if v < 1:
                continue
            unknown = frozenset(p for p in neighbours(board, r, c) if board[p[0]][p[1]] == UNKNOWN)
            flags = sum(1 for p in neighbours(board, r, c) if board[p[0]][p[1]] == FLAG)
            if unknown:
                out.append((unknown, v - flags))
    return out


def _simple(cons):
    safe, mines = set(), set()
    for cells, need in cons:
        if need == 0:
            safe |= cells
        elif need == len(cells):
            mines |= cells
    # Pair rule: if A's cells are inside B's, B minus A holds exactly needB - needA mines.
    uniq = list(set(cons))
    for (a, na), (b, nb) in combinations(uniq, 2):
        for (s, ns), (t, nt) in (((a, na), (b, nb)), ((b, nb), (a, na))):
            if s < t:
                rest, k = t - s, nt - ns
                if k == 0:
                    safe |= rest
                elif k == len(rest):
                    mines |= rest
    return safe - mines, mines


def _edge_odds(cons, limit=22):
    """Exact count over every way the mines can sit on the edge cells (if the edge is small enough).
    Returns {cell: fraction of solutions with a mine there}, or None if too big."""
    edge = sorted(set().union(*[c for c, _ in cons])) if cons else []
    if not edge or len(edge) > limit:
        return None
    index = {p: i for i, p in enumerate(edge)}
    cs = [([index[p] for p in cells], need) for cells, need in cons]
    by_cell = [[] for _ in edge]
    for k, (cells, _) in enumerate(cs):
        for i in cells:
            by_cell[i].append(k)
    assign = [None] * len(edge)
    hits = [0] * len(edge)
    total = [0]

    def ok(i):
        for k in by_cell[i]:
            cells, need = cs[k]
            m = sum(1 for j in cells if assign[j] == 1)
            u = sum(1 for j in cells if assign[j] is None)
            if m > need or m + u < need:
                return False
        return True

    def go(i):
        if i == len(edge):
            total[0] += 1
            for j, v in enumerate(assign):
                hits[j] += v
            return
        for v in (0, 1):
            assign[i] = v
            if ok(i):
                go(i + 1)
        assign[i] = None

    go(0)
    if not total[0]:
        return None
    return {p: hits[index[p]] / total[0] for p in edge}


def next_moves(board, mines_total=None):
    h, w = len(board), len(board[0])
    closed = [(r, c) for r in range(h) for c in range(w) if board[r][c] == UNKNOWN]
    if not closed:
        return [], 'done'
    if all(board[r][c] in (UNKNOWN, FLAG) for r in range(h) for c in range(w)):
        return [('open', h // 2, w // 2)], 'first'          # first click: the middle (first clicks are safe)
    cons = constraints(board)
    safe, mines = _simple(cons)
    if safe or mines:
        return [('flag', r, c) for r, c in sorted(mines)] + [('open', r, c) for r, c in sorted(safe)], 'sure'
    odds = _edge_odds(cons)
    if odds:
        sure_safe = [p for p, v in odds.items() if v == 0]
        sure_mine = [p for p, v in odds.items() if v == 1]
        if sure_safe or sure_mine:
            return [('flag', r, c) for r, c in sorted(sure_mine)] + [('open', r, c) for r, c in sorted(sure_safe)], 'sure'
    # A guess: the edge cell least likely to be a mine, or an inside cell if the general odds are better.
    flags = sum(1 for row in board for v in row if v == FLAG)
    edge_cells = set(odds) if odds else set().union(*[c for c, _ in cons]) if cons else set()
    inside = [p for p in closed if p not in edge_cells]
    best, best_p = None, 2.0
    if odds:
        best, best_p = min(odds.items(), key=lambda kv: kv[1])
    elif cons:
        for cells, need in cons:
            p = need / len(cells)
            for cell in cells:
                if p < best_p:
                    best, best_p = cell, p
    if inside and mines_total is not None:
        expected_edge = sum(odds.values()) if odds else 0
        left = max(0.0, mines_total - flags - expected_edge)
        p_in = left / len(inside)
        if p_in < best_p:
            corners = [p for p in inside if p[0] in (0, h - 1) and p[1] in (0, w - 1)]   # corners open up more often
            best, best_p = (corners or inside)[0], p_in
    if best is None:
        best = closed[0]
    return [('open', best[0], best[1])], 'guess'
