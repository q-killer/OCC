"""sheet_review.py - find the facts in a spreadsheet that a careful reviewer would point out. Read-only.

    python sheet_review.py <file.xlsx|.xlsm|.csv|.tsv> <out folder>        -> prints JSON facts, writes a marked-up copy
    python sheet_review.py --fetch <url> <out folder>                       -> downloads a Google Sheet (or a direct
                                                                              file link) with YOUR browser's sign-in

Everything here is computed, not guessed: formula errors, numbers typed over formulas, totals that don't add up,
numbers stored as text, duplicate rows, blanks, outliers. Each finding carries its cell address. The model only
writes the plain-language review from these facts (review-sheet.ps1). The original file is never changed: the
marked-up copy (yellow cells with a comment each) is a new file in the out folder.
"""
import csv
import datetime as dt
import json
import os
import re
import statistics
import sys

MAX_ROWS = 200_000
ERRORS = {'#REF!', '#DIV/0!', '#N/A', '#VALUE!', '#NAME?', '#NUM!', '#NULL!', '#SPILL!', '#CALC!'}
TOTAL_WORDS = re.compile(r'^\s*(grand\s+)?(total|sum|subtotal)s?\b', re.I)
NUMLIKE = re.compile(r'^\s*[-+(]?\s*[$€£]?\s*\d[\d,]*(\.\d+)?\s*\)?\s*%?\s*$')


def col_letter(i):
    s = ''
    i += 1
    while i:
        i, r = divmod(i - 1, 26)
        s = chr(65 + r) + s
    return s


def load(path):
    """-> list of sheets: {name, values[r][c], formulas[r][c] (or None)}"""
    ext = os.path.splitext(path)[1].lower()
    if ext in ('.csv', '.tsv', '.txt'):
        with open(path, newline='', encoding='utf-8-sig', errors='replace') as f:
            sample = f.read(4096); f.seek(0)
            try:
                dialect = csv.Sniffer().sniff(sample, delimiters=',;\t|')
            except csv.Error:
                dialect = csv.excel_tab if ext == '.tsv' else csv.excel
            rows = [r for _, r in zip(range(MAX_ROWS), csv.reader(f, dialect))]
        conv = [[to_number(v) for v in r] for r in rows]
        return [{'name': os.path.basename(path), 'values': conv, 'formulas': None}], 'csv'
    import openpyxl
    wb_v = openpyxl.load_workbook(path, data_only=True, read_only=True)
    wb_f = openpyxl.load_workbook(path, data_only=False, read_only=True)
    sheets = []
    for ws in wb_v.worksheets:
        vals = [list(r) for _, r in zip(range(MAX_ROWS), ws.iter_rows(values_only=True))]
        fws = wb_f[ws.title]
        forms = [[(v if isinstance(v, str) and v.startswith('=') else None) for v in r] for _, r in zip(range(MAX_ROWS), fws.iter_rows(values_only=True))]
        sheets.append({'name': ws.title, 'values': vals, 'formulas': forms})
    return sheets, 'xlsx'


def to_number(v):
    """CSV text -> number where it is one. Leading zeros (ZIP codes, IDs) stay text; (123) is -123."""
    t = (v or '').strip()
    if not t:
        return None
    if not NUMLIKE.match(t) or (len(t) > 1 and t[0] == '0' and t[1] != '.'):
        return v
    neg = t.startswith('(') and t.endswith(')')
    t = t.strip('()').replace(',', '').replace('$', '').replace('€', '').replace('£', '').replace('%', '').strip()
    try:
        x = float(t)
    except ValueError:
        return v
    x = -x if neg else x
    return int(x) if x.is_integer() and '.' not in t else x


def is_num(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def review_sheet(sh):
    V = sh['values']
    F = sh['formulas']
    width = max((len(r) for r in V), default=0)
    V = [list(r) + [None] * (width - len(r)) for r in V]
    if F:
        F = [list(r) + [None] * (width - len(r)) for r in F]
    findings = []

    def add(kind, r, c, msg):
        findings.append({'kind': kind, 'cell': f'{col_letter(c)}{r + 1}', 'row': r, 'col': c, 'note': msg})

    nonempty = [i for i, r in enumerate(V) if any(v not in (None, '') for v in r)]
    if not nonempty:
        return {'name': sh['name'], 'rows': 0, 'cols': 0, 'empty': True, 'findings': [], 'columns': []}
    # header: the first row (of the first 10) that is mostly text and about as wide as the data under it
    filled_n = lambda i: sum(v not in (None, '') for v in V[i])
    widest = max(filled_n(i) for i in nonempty[:15])
    hdr = nonempty[0]
    for i in nonempty[:10]:
        cells = [v for v in V[i] if v not in (None, '')]
        if cells and sum(isinstance(v, str) for v in cells) >= 0.6 * len(cells) and len(cells) >= 0.5 * widest:
            hdr = i
            break
    names = [str(v).strip() if v not in (None, '') else col_letter(c) for c, v in enumerate(V[hdr])]
    data = [i for i in nonempty if i > hdr]

    # formula errors and values that look like errors
    for r in range(len(V)):
        for c in range(width):
            v = V[r][c]
            if isinstance(v, str) and v.strip() in ERRORS:
                add('error', r, c, f'shows {v.strip()}' + (f' (formula {F[r][c]})' if F and F[r][c] else ''))

    totals_rows = {r for r in data if any(isinstance(x, str) and TOTAL_WORDS.match(x) for x in V[r][:3])}
    columns = []
    for c in range(width):
        vals = [(r, V[r][c]) for r in data]
        filled = [(r, v) for r, v in vals if v not in (None, '')]
        info = {'name': names[c], 'letter': col_letter(c), 'index': c, 'filled': len(filled), 'blank': len(vals) - len(filled)}
        nums = [(r, v) for r, v in filled if is_num(v)]
        texts = [(r, v) for r, v in filled if isinstance(v, str)]
        dates = [(r, v) for r, v in filled if isinstance(v, (dt.datetime, dt.date))]
        if filled:
            kind = 'number' if len(nums) >= 0.8 * len(filled) else 'date' if len(dates) >= 0.8 * len(filled) else 'text' if len(texts) >= 0.8 * len(filled) else 'mixed'
            info['type'] = kind
            if kind == 'number':
                for r, v in texts:
                    if NUMLIKE.match(v):
                        add('text-number', r, c, f'"{v}" is a number stored as text (it won\'t add up in totals)')
                    elif v.strip() not in ERRORS and r not in totals_rows:
                        add('odd-value', r, c, f'"{v[:40]}" in a column of numbers')
                body = [(r, v) for r, v in nums if r not in totals_rows]
                if len(body) >= 8:
                    xs = sorted(v for _, v in body)
                    q1, q3 = xs[len(xs) // 4], xs[(3 * len(xs)) // 4]
                    iqr = q3 - q1
                    if iqr > 0:
                        lo, hi = q1 - 3 * iqr, q3 + 3 * iqr
                        for r, v in body:
                            if v < lo or v > hi:
                                add('outlier', r, c, f'{v:g} is far outside the usual range ({q1:g} to {q3:g})')
                    info.update(min=xs[0], max=xs[-1], mean=round(statistics.fmean(xs), 4))
                neg = [(r, v) for r, v in body if v < 0]
                if 0 < len(neg) <= max(2, 0.05 * len(body)) and len(body) >= 8:
                    for r, v in neg:
                        add('negative', r, c, f'{v:g} is negative in a column that is otherwise positive')
            if kind == 'date':
                today = dt.datetime.now()
                for r, v in dates:
                    d = v if isinstance(v, dt.datetime) else dt.datetime(v.year, v.month, v.day)
                    if d.year < 1990 or d > today + dt.timedelta(days=3 * 365):
                        add('date', r, c, f'date {d.date()} looks wrong')
            for r, v in texts:
                if v != v.strip() and v.strip():
                    add('spaces', r, c, f'"{v}" has extra spaces at the start or end (lookups and matching can fail)')
            # a typed number among formulas: the classic "someone overwrote the formula"
            if F:
                fcells = [r for r in data if F[r][c]]
                if len(fcells) >= 3 and len(fcells) >= 0.6 * len(filled):
                    for r, v in filled:
                        if not F[r][c] and is_num(v) and r not in totals_rows:
                            add('overwritten', r, c, f'{v:g} is typed in, but the rest of "{names[c]}" is calculated by formulas')
        else:
            info['type'] = 'empty'
        columns.append(info)

    # total rows that don't add up (sum of the numbers above, back to the previous total or the header)
    prev = hdr
    for r in data:
        if r in totals_rows:
            for c in range(width):
                v = V[r][c]
                if not is_num(v):
                    continue
                above = [V[k][c] for k in data if prev < k < r and is_num(V[k][c])]
                if len(above) >= 2:
                    s = sum(above)
                    if abs(s - v) > max(0.01, 1e-6 * abs(s)):
                        add('total', r, c, f'total shows {v:g} but the {len(above)} numbers above add up to {s:g}')
            prev = r

    # exact duplicate rows
    seen = {}
    for r in data:
        key = tuple(V[r])
        if key in seen and any(v not in (None, '') for v in key):
            add('duplicate', r, 0, f'row {r + 1} is an exact copy of row {seen[key] + 1}')
        else:
            seen.setdefault(key, r)

    # blank cells inside otherwise full columns
    for info in columns:
        c = info['index']
        if info['type'] == 'empty' or not data:
            continue
        if 0 < info['blank'] <= max(3, 0.05 * len(data)) and info['filled'] >= 10:
            for r in data:
                if r not in totals_rows and V[r][c] in (None, '') and any(v not in (None, '') for v in V[r]):
                    add('blank', r, c, f'"{info["name"]}" is empty here, but filled in almost every other row')

    return {'name': sh['name'], 'rows': len(data), 'cols': width, 'header_row': hdr + 1, 'columns': columns, 'findings': findings,
            'sample': [[('' if v is None else str(v))[:30] for v in V[r][:12]] for r in [hdr] + data[:5]]}


def mark_up(src, out_dir, sheets):
    """A copy with every finding highlighted and commented. Never touches the original."""
    import openpyxl
    from openpyxl.comments import Comment
    from openpyxl.styles import PatternFill
    wb = openpyxl.load_workbook(src)               # keeps formulas
    fill = PatternFill('solid', fgColor='FFF2A8')
    n = 0
    for s in sheets:
        if s['name'] not in wb.sheetnames:
            continue
        ws = wb[s['name']]
        notes = {}
        for f in s['findings']:
            notes.setdefault(f['cell'], []).append(f['note'])
        for cell, ns in notes.items():
            ws[cell].fill = fill
            ws[cell].comment = Comment('Open Cruise Control review:\n- ' + '\n- '.join(ns), 'OCC')
            n += 1
    base = os.path.splitext(os.path.basename(src))[0]
    out = os.path.join(out_dir, f'{base} - reviewed.xlsx')
    wb.save(out)
    return out, n


def fetch(url, out_dir):
    """Download a shared sheet by its link (Google Sheets, OneDrive/SharePoint or a direct link). Works for links that
    anyone with the link can open; for a sheet behind a sign-in, download it in your browser and give the file instead."""
    import urllib.request
    m = re.search(r'docs\.google\.com/spreadsheets/d/([A-Za-z0-9_-]+)', url)
    target = f'https://docs.google.com/spreadsheets/d/{m.group(1)}/export?format=xlsx' if m else url
    if not m and re.search(r'sharepoint\.com|1drv\.ms|onedrive\.live\.com', url) and 'download=1' not in url:
        target = url + ('&' if '?' in url else '?') + 'download=1'
    req = urllib.request.Request(target, headers={'User-Agent': 'Mozilla/5.0 (Open Cruise Control sheet review)'})
    try:
        with urllib.request.urlopen(req, timeout=120) as r:
            body, ctype, cd = r.read(), r.headers.get('content-type', ''), r.headers.get('content-disposition', '')
    except Exception as e:
        raise SystemExit(f"Couldn't download it ({e}). If the sheet needs a sign-in, download it in your browser and give the file instead.")
    if 'text/html' in ctype or body[:2] != b'PK' and 'csv' not in ctype:
        raise SystemExit('That link gave a web page, not a spreadsheet: it probably needs a sign-in. Download it in your browser '
                         '(File > Download > .xlsx) and give the file instead.')
    fn = re.search(r'filename\*?=(?:UTF-8\'\')?"?([^";]+)', cd)
    ext = '.csv' if 'csv' in ctype else '.xlsx'
    base = re.sub(r'[^\w .-]', '_', (fn.group(1) if fn else 'downloaded-sheet'))
    if not os.path.splitext(base)[1]:
        base += ext
    path = os.path.join(out_dir, base)
    with open(path, 'wb') as f:
        f.write(body)
    return path


def main():
    a = sys.argv[1:]
    if a and a[0] == '--fetch':
        os.makedirs(a[2], exist_ok=True)
        print(json.dumps({'file': fetch(a[1], a[2])}))
        return
    src, out_dir = a[0], a[1]
    os.makedirs(out_dir, exist_ok=True)
    sheets, kind = load(src)
    res = [review_sheet(s) for s in sheets]
    marked, n = (None, 0)
    if kind == 'xlsx' and any(r['findings'] for r in res):
        try:
            marked, n = mark_up(src, out_dir, res)
        except Exception as e:
            marked = f'(could not write the marked-up copy: {e})'
    for r in res:                                   # keep the facts compact for the model
        r['findings_total'] = len(r['findings'])
        r['findings'] = r['findings'][:60]
    print(json.dumps({'file': src, 'sheets': res, 'marked_copy': marked, 'marked_cells': n}, default=str))


if __name__ == '__main__':
    main()
