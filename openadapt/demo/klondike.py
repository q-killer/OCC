"""klondike.py - plays Klondike solitaire (draw 1) with the priorities a good player uses.

State (what's visible on the table):
    tableau     7 piles, each a list of (card, face_up); card = (rank 1-13, suit 'S' 'H' 'D' 'C'); last item = top
    foundation  {suit: highest rank there, 0 if empty}
    stock       number of face-down cards left to draw
    waste       list of cards, last = top (only the top is needed)
Brain().next_move(state) returns one move:
    ('foundation', src)              src = 'waste' or pile index
    ('move', src, count, dst)        src = 'waste' or pile index; the top `count` cards go onto pile dst
    ('draw',) / ('recycle',)         turn a card from the stock / put the waste back
    ('stuck',)                       nothing useful left; the deal is lost
Not every deal can be won; a good player wins roughly a third to half of draw-1 games.
"""
RED = {'H', 'D'}


def red(card):
    return card[1] in RED


def fits_on(card, target):
    """Can `card` go on tableau card `target`? One lower, other colour."""
    return target[0] == card[0] + 1 and red(target) != red(card)


def to_foundation_ok(card, foundation):
    return foundation.get(card[1], 0) == card[0] - 1


def safe_for_foundation(card, foundation):
    """Moving it up can never block anything: low cards, or both other-colour piles are close behind."""
    if card[0] <= 2:
        return True
    other = [s for s in 'SHDC' if (s in RED) != (card[1] in RED)]
    return all(foundation.get(s, 0) >= card[0] - 1 for s in other)


def face_up_run(pile):
    i = len(pile)
    while i > 0 and pile[i - 1][1]:
        i -= 1
    return i          # index of the first face-up card


class Brain:
    def __init__(self):
        self.draws_since_progress = 0
        self.seen = set()

    def _key(self, s):
        return (tuple(tuple(p) for p in s['tableau']), tuple(sorted(s['foundation'].items())), s['stock'],
                tuple(s['waste'][-1:]), len(s['waste']))

    def next_move(self, s):
        mv = self._choose(s)
        if mv[0] in ('draw', 'recycle'):
            self.draws_since_progress += 1
            if self.draws_since_progress > s['stock'] + len(s['waste']) + 2:
                return ('stuck',)
        else:
            self.draws_since_progress = 0
        return mv

    def _choose(self, s):
        tab, fnd, waste = s['tableau'], s['foundation'], s['waste']
        hidden = [face_up_run(p) for p in tab]          # face-down cards under each pile's face-up run
        top = waste[-1] if waste else None

        # 1. Safe foundation moves; ones that uncover a face-down card first.
        cands = []
        for i, p in enumerate(tab):
            if p and to_foundation_ok(p[-1][0], fnd) and safe_for_foundation(p[-1][0], fnd):
                cands.append((-(len(p) == hidden[i] + 1 and hidden[i] > 0), i))
        if cands:
            return ('foundation', min(cands)[1])
        if top and to_foundation_ok(top, fnd) and safe_for_foundation(top, fnd):
            return ('foundation', 'waste')

        # 2. Move a whole face-up run to uncover a face-down card (most face-down first) or to empty a pile for a king.
        best = None
        for i, p in enumerate(tab):
            h = hidden[i]
            if h >= len(p):
                continue
            base = p[h][0]
            if h == 0 and base[0] == 13:
                continue                                    # a king already at the bottom: nothing to gain
            for j, q in enumerate(tab):
                if j == i:
                    continue
                if (q and fits_on(base, q[-1][0])) or (not q and base[0] == 13 and h > 0):
                    score = (h, -j)
                    if best is None or score > best[0]:
                        best = (score, ('move', i, len(p) - h, j))
        if best:
            return best[1]

        # 3. Any foundation move that uncovers a face-down card.
        for i, p in enumerate(tab):
            if p and to_foundation_ok(p[-1][0], fnd) and len(p) == hidden[i] + 1 and hidden[i] > 0:
                return ('foundation', i)

        # 4. The waste card onto the table (a king onto an empty pile), or up to the foundation.
        if top:
            for j, q in enumerate(tab):
                if q and fits_on(top, q[-1][0]):
                    return ('move', 'waste', 1, j)
            if top[0] == 13:
                for j, q in enumerate(tab):
                    if not q:
                        return ('move', 'waste', 1, j)
            if to_foundation_ok(top, fnd):
                return ('foundation', 'waste')

        # 5. Part of a run, if that lets the waste card play right after (e.g. move a 6 to free a 7 for the waste 6).
        if top:
            for i, p in enumerate(tab):
                h = hidden[i]
                for k in range(h + 1, len(p)):
                    if fits_on(top, p[k - 1][0]) and red(p[k][0]) == red(top):
                        for j, q in enumerate(tab):
                            if j != i and q and fits_on(p[k][0], q[-1][0]):
                                key = ('part', self._key(s))
                                if key not in self.seen:
                                    self.seen.add(key)
                                    return ('move', i, len(p) - k, j)

        # 6. Remaining foundation moves from the table (they can open space).
        for i, p in enumerate(tab):
            if p and to_foundation_ok(p[-1][0], fnd):
                key = ('f', i, self._key(s))
                if key not in self.seen:
                    self.seen.add(key)
                    return ('foundation', i)

        # 7. Turn a card.
        if s['stock'] > 0:
            return ('draw',)
        if waste:
            return ('recycle',)
        return ('stuck',)


# ---- a reference game, for tests and for checking which deals the bundled page shows ----------------------
def mulberry32(seed):
    """Same generator as the bundled solitaire.html, so a seed gives the same deal in both."""
    a = seed & 0xFFFFFFFF

    def rnd():
        nonlocal a
        a = (a + 0x6D2B79F5) & 0xFFFFFFFF
        t = a
        t = ((t ^ (t >> 15)) * (t | 1)) & 0xFFFFFFFF
        t ^= (t + (((t ^ (t >> 7)) * (t | 61)) & 0xFFFFFFFF)) & 0xFFFFFFFF
        return ((t ^ (t >> 14)) & 0xFFFFFFFF) / 4294967296
    return rnd


def deal(seed):
    deck = [(r, s) for s in 'SHDC' for r in range(1, 14)]
    rnd = mulberry32(seed)
    for i in range(len(deck) - 1, 0, -1):
        j = int(rnd() * (i + 1))
        deck[i], deck[j] = deck[j], deck[i]
    tab = []
    for i in range(7):
        pile = [[deck.pop(), False] for _ in range(i + 1)]
        pile[-1][1] = True
        tab.append(pile)
    return {'tableau': tab, 'foundation': {s: 0 for s in 'SHDC'}, 'stock': deck[::-1], 'waste': []}


def view(g):
    return {'tableau': [[(c, up) for c, up in p] for p in g['tableau']], 'foundation': dict(g['foundation']),
            'stock': len(g['stock']), 'waste': list(g['waste'])}


def apply(g, mv):
    tab = g['tableau']
    if mv[0] == 'draw':
        g['waste'].append(g['stock'].pop(0))
    elif mv[0] == 'recycle':
        g['stock'] = g['waste'][:]; g['waste'] = []
    elif mv[0] == 'foundation':
        card = g['waste'].pop() if mv[1] == 'waste' else tab[mv[1]].pop()[0]
        assert to_foundation_ok(card, g['foundation']), (card, g['foundation'])
        g['foundation'][card[1]] = card[0]
    elif mv[0] == 'move':
        _, src, n, dst = mv
        cards = [[g['waste'].pop(), True]] if src == 'waste' else tab[src][-n:]
        if src != 'waste':
            del tab[src][-n:]
        base = cards[0][0]
        assert cards[0][1] and ((tab[dst] and fits_on(base, tab[dst][-1][0])) or (not tab[dst] and base[0] == 13)), mv
        tab[dst].extend(cards)
    if mv[0] in ('foundation', 'move') and mv[1] != 'waste' and tab[mv[1]] and not tab[mv[1]][-1][1]:
        tab[mv[1]][-1][1] = True                                   # turn up the card underneath
    return g


def play(seed, limit=2000):
    g, b = deal(seed), Brain()
    for n in range(limit):
        if sum(g['foundation'].values()) == 52:
            return True, n
        mv = b.next_move(view(g))
        if mv[0] == 'stuck':
            return False, n
        apply(g, mv)
    return False, limit
