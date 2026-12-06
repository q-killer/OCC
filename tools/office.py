"""office.py - read, search, fill, assemble, convert and create PDF, Word, Excel, PowerPoint and other office files.

Runs on the kit's own Python (tools\\office.ps1 finds it); the libraries come from tools\\setup-office.ps1: pypdf,
pdfplumber (+pdfminer.six, pypdfium2), python-docx, openpyxl, python-pptx, xlrd, fpdf2 - all open source, from PyPI.
Reads never change a file. Anything that writes makes a NEW file (--out, or "<name> (edited).<ext>" next to the
original); an existing file is never overwritten unless --force is given.

  info     FILE                         type, pages/sheets/slides, text layer?, form fields, metadata
  text     FILE [--pages 1-3] [--ocr auto|always|never]   plain text (PDF, DOCX, XLSX/XLS/CSV, PPTX, HTML, EML,
                                        TXT, images). Scanned PDFs and images are read with Windows' own OCR.
  find     FILE PATTERN [--regex]       every match with where it is (page, paragraph, sheet!cell, slide)
  value    FILE LABEL                   the value next to a label ("Invoice No: 123" -> 123; Excel: the cell right of
                                        or below the label) - for comparing a field on screen with a document
  tables   FILE [--csv DIR]             tables from DOCX, XLSX/CSV and PDF (ruled or aligned tables)
  fields   FILE                         fillable PDF form fields, or {{placeholders}} in DOCX/PPTX/XLSX
  fill     FILE --set NAME=VALUE ...    fill PDF form fields, {{placeholders}}, or Excel cells (Sheet1!B4=12)
  replace  FILE OLD NEW [--regex]       replace text in DOCX/PPTX/XLSX keeping formatting
  merge    OUT.pdf FILE.pdf ...         join PDFs        split FILE.pdf --pages 1-3,7 [--each]   rotate FILE.pdf 90
  images   FILE.pdf [--pages ..] [--dpi 150]   each page as a PNG (for looking at, or OCR)
  to-pdf   FILE                         DOCX/XLSX/PPTX/ODT/RTF/DOC... to PDF with Microsoft Office if installed, else
                                        LibreOffice (tools\\get.bat extras/libreoffice); TXT/MD/CSV to PDF built in
  convert  FILE --to FORMAT             docx md html txt pdf xlsx csv odt ... (Office/LibreOffice/pandoc as needed)
  new      OUT.docx|.xlsx|.pdf|.pptx --from FILE.md|.txt|.csv   create a document from text, Markdown-lite or CSV
  compare  FILE1 FILE2                  what text differs between two documents of any type
Add --json for machine-readable output. Exit codes: 0 ok, 1 not found / differences, 2 error.
"""
import argparse, csv, difflib, email, email.policy, html.parser, io, json, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
WIN = os.name == 'nt'
DOCX, XLSX, PPTX = ('.docx', '.docm', '.dotx'), ('.xlsx', '.xlsm', '.xltx'), ('.pptx', '.pptm')
IMAGES = ('.png', '.jpg', '.jpeg', '.tif', '.tiff', '.bmp', '.gif')
TEXTISH = ('.txt', '.md', '.log', '.json', '.xml', '.ini', '.cfg', '.yaml', '.yml', '.ps1', '.py', '.bat', '.sql')


class Fail(Exception):
    pass


def need(module, pip_name=None):
    try:
        return __import__(module)
    except ImportError:
        raise Fail(f'{pip_name or module} is not installed in the kit\'s Python: run tools\\setup-office.ps1 once (online, no admin).')


def ext(path): return os.path.splitext(path)[1].lower()


def new_name(path, suffix='edited', new_ext=None, out=None, force=False):
    if out:
        target = out
    else:
        base, e = os.path.splitext(path)
        target = f'{base} ({suffix}){new_ext or e}'
    if os.path.exists(target) and not force:
        raise Fail(f'{target} already exists: give --out <new file> or --force to replace it.')
    return target


def page_list(spec, count):
    """'1-3,7' -> [0,1,2,6] (1-based in, 0-based out); empty = all."""
    if not spec: return list(range(count))
    out = []
    for part in spec.split(','):
        part = part.strip()
        if not part: continue
        if '-' in part:
            a, b = part.split('-', 1)
            a = int(a) if a else 1; b = int(b) if b else count
            out += list(range(a - 1, min(b, count)))
        else:
            n = int(part)
            if 1 <= n <= count: out.append(n - 1)
    return out


# ---- OCR (Windows' own engine, through tools\ocr-image.ps1) ---------------------------------------------------
def ocr_images(paths):
    if not WIN: raise Fail('OCR uses Windows\' own text recognition: run this on Windows.')
    ps = os.path.join(os.environ.get('SystemRoot', r'C:\Windows'), r'System32\WindowsPowerShell\v1.0\powershell.exe')
    r = subprocess.run([ps, '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', os.path.join(HERE, 'ocr-image.ps1'), '-Json'] + list(paths),
                       capture_output=True, text=True, encoding='utf-8', errors='replace', creationflags=0x08000000)
    if r.returncode != 0: raise Fail('OCR failed: ' + (r.stderr or r.stdout).strip()[-400:])
    return [x.get('text', '') for x in json.loads(r.stdout or '[]')]


def pdf_page_images(path, pages, dpi=200, outdir=None):
    pdfium = need('pypdfium2')
    doc = pdfium.PdfDocument(path)
    outdir = outdir or tempfile.mkdtemp(prefix='occ-pdf-')
    files = []
    for i in page_list(pages, len(doc)):
        img = doc[i].render(scale=dpi / 72).to_pil()
        f = os.path.join(outdir, f'page{i + 1:03d}.png'); img.save(f); files.append((i + 1, f))
    doc.close()
    return files


# ---- reading -------------------------------------------------------------------------------------------------
class _Html(html.parser.HTMLParser):
    def __init__(self): super().__init__(); self.out, self.skip = [], 0
    def handle_starttag(self, t, a):
        if t in ('script', 'style'): self.skip += 1
        if t in ('br', 'p', 'div', 'tr', 'li', 'h1', 'h2', 'h3', 'h4', 'table'): self.out.append('\n')
    def handle_endtag(self, t):
        if t in ('script', 'style'): self.skip = max(0, self.skip - 1)
        if t in ('td', 'th'): self.out.append('\t')
    def handle_data(self, d):
        if not self.skip: self.out.append(d)


def read_text_file(path):
    for enc in ('utf-8-sig', 'utf-16', 'cp1252'):
        try:
            with open(path, encoding=enc) as f: return f.read()
        except (UnicodeError, UnicodeDecodeError): continue
    with open(path, encoding='latin-1') as f: return f.read()


def units(path, pages=None, ocr='auto'):
    """The document as a list of (where, text) pieces: pages, paragraphs, cells, slides."""
    e = ext(path)
    if not os.path.exists(path): raise Fail(f'{path} not found.')
    if e == '.pdf':
        plumber = need('pdfplumber')
        out, empty = [], []
        with plumber.open(path) as pdf:
            for i in page_list(pages, len(pdf.pages)):
                t = pdf.pages[i].extract_text() or ''
                out.append((f'page {i + 1}', t))
                if len(t.strip()) < 20: empty.append(i)
        if ocr == 'always' or (ocr == 'auto' and empty and len(empty) * 2 >= len(out)):
            todo = [i for i in (range(len(out)) if ocr == 'always' else empty)]
            idx = [int(out[k][0].split()[1]) for k in todo] if ocr == 'always' else [i + 1 for i in empty]
            imgs = pdf_page_images(path, ','.join(str(n) for n in idx))
            texts = ocr_images([f for _, f in imgs])
            got = {n: t for (n, _), t in zip(imgs, texts)}
            out = [(w, (got.get(int(w.split()[1])) + ' [OCR]') if int(w.split()[1]) in got else t) for w, t in out]
        return out
    if e in DOCX:
        docx = need('docx', 'python-docx')
        d = docx.Document(path)
        out = []
        for n, p in enumerate(d.paragraphs, 1):
            if p.text.strip(): out.append((f'paragraph {n}', p.text))
        for t, tbl in enumerate(d.tables, 1):
            for r, row in enumerate(tbl.rows, 1):
                cells = [c.text.strip() for c in row.cells]
                out.append((f'table {t} row {r}', '\t'.join(cells)))
        for s, sec in enumerate(d.sections, 1):
            for kind, part in (('header', sec.header), ('footer', sec.footer)):
                txt = '\n'.join(p.text for p in part.paragraphs if p.text.strip())
                if txt: out.append((f'{kind} {s}', txt))
        return out
    if e in XLSX:
        openpyxl = need('openpyxl')
        wb = openpyxl.load_workbook(path, data_only=True, read_only=True)
        out = []
        for ws in wb.worksheets:
            for row in ws.iter_rows():
                vals = [(c.coordinate, c.value) for c in row if getattr(c, 'value', None) not in (None, '')]
                if vals: out.append((f'{ws.title}!{vals[0][0]}', '\t'.join(str(v) for _, v in vals)))
        wb.close()
        return out
    if e == '.xls':
        xlrd = need('xlrd')
        wb = xlrd.open_workbook(path)
        out = []
        for sh in wb.sheets():
            for r in range(sh.nrows):
                vals = [str(v) for v in sh.row_values(r) if v not in ('', None)]
                if vals: out.append((f'{sh.name}!row {r + 1}', '\t'.join(vals)))
        return out
    if e in ('.csv', '.tsv'):
        txt = read_text_file(path)
        dialect = csv.excel_tab if e == '.tsv' else csv.excel
        return [(f'row {n}', '\t'.join(r)) for n, r in enumerate(csv.reader(io.StringIO(txt), dialect), 1) if any(x.strip() for x in r)]
    if e in PPTX:
        pptx = need('pptx', 'python-pptx')
        prs = pptx.Presentation(path)
        out = []
        for n, slide in enumerate(prs.slides, 1):
            parts = [sh.text_frame.text for sh in slide.shapes if sh.has_text_frame and sh.text_frame.text.strip()]
            for sh in slide.shapes:
                if getattr(sh, 'has_table', False) and sh.has_table:
                    parts += ['\t'.join(c.text for c in row.cells) for row in sh.table.rows]
            if slide.has_notes_slide and slide.notes_slide.notes_text_frame.text.strip():
                parts.append('Notes: ' + slide.notes_slide.notes_text_frame.text)
            out.append((f'slide {n}', '\n'.join(parts)))
        return out
    if e in ('.html', '.htm'):
        p = _Html(); p.feed(read_text_file(path))
        return [('page', re.sub(r'\n\s*\n+', '\n\n', ''.join(p.out)).strip())]
    if e == '.eml':
        with open(path, 'rb') as f: m = email.message_from_binary_file(f, policy=email.policy.default)
        body = m.get_body(preferencelist=('plain', 'html'))
        text = body.get_content() if body else ''
        if body and body.get_content_type() == 'text/html':
            p = _Html(); p.feed(text); text = ''.join(p.out)
        head = '\n'.join(f'{k}: {m[k]}' for k in ('From', 'To', 'Cc', 'Date', 'Subject') if m[k])
        att = [a.get_filename() for a in m.iter_attachments() if a.get_filename()]
        return [('headers', head), ('body', text.strip())] + ([('attachments', ', '.join(att))] if att else [])
    if e in IMAGES:
        return [('image', ocr_images([path])[0] + ' [OCR]')]
    if e in TEXTISH or e == '':
        return [('file', read_text_file(path))]
    if e in ('.doc', '.rtf', '.odt', '.ods', '.odp', '.ppt', '.msg'):
        raise Fail(f'{e} files: convert first (office.py convert FILE --to docx/xlsx/pdf, needs Microsoft Office or LibreOffice). '
                   + ('Outlook .msg: save it as .eml or PDF from Outlook.' if e == '.msg' else ''))
    raise Fail(f'Don\'t know how to read {e} files.')


def full_text(path, pages=None, ocr='auto'):
    return '\n\n'.join(t for _, t in units(path, pages, ocr) if t)


# ---- info -------------------------------------------------------------------------------------------------------
def info(path):
    e = ext(path); r = {'file': os.path.abspath(path), 'bytes': os.path.getsize(path), 'type': e.lstrip('.')}
    if e == '.pdf':
        pypdf = need('pypdf')
        rd = pypdf.PdfReader(path)
        r['encrypted'] = rd.is_encrypted
        if rd.is_encrypted:
            try: rd.decrypt('')
            except Exception: pass
        r['pages'] = len(rd.pages)
        meta = rd.metadata or {}
        r['metadata'] = {k.lstrip('/'): str(v) for k, v in meta.items()} if meta else {}
        sample = ''.join((rd.pages[i].extract_text() or '') for i in range(min(3, len(rd.pages))))
        r['text_layer'] = len(sample.strip()) > 20
        r['form_fields'] = len(rd.get_fields() or {})
    elif e in DOCX:
        d = need('docx', 'python-docx').Document(path)
        cp = d.core_properties
        r.update(paragraphs=len(d.paragraphs), tables=len(d.tables), sections=len(d.sections),
                 metadata={k: str(getattr(cp, k)) for k in ('title', 'author', 'last_modified_by', 'created', 'modified') if getattr(cp, k)})
        r['placeholders'] = sorted(set(re.findall(r'\{\{\s*([\w .-]+?)\s*\}\}', full_text(path))))
    elif e in XLSX:
        wb = need('openpyxl').load_workbook(path, read_only=True)
        r['sheets'] = {ws.title: ws.dimensions for ws in wb.worksheets}; wb.close()
    elif e in PPTX:
        prs = need('pptx', 'python-pptx').Presentation(path)
        r['slides'] = len(prs.slides)
    else:
        r['pieces'] = len(units(path))
    return r


# ---- find / value / compare ------------------------------------------------------------------------------------
def find(path, pattern, regex=False, pages=None, ocr='auto'):
    rx = re.compile(pattern if regex else re.escape(pattern), re.I)
    hits = []
    for where, text in units(path, pages, ocr):
        for line in text.splitlines():
            for m in rx.finditer(line):
                hits.append({'where': where, 'match': m.group(0), 'line': line.strip()[:300]})
    return hits


def value(path, label, pages=None, ocr='auto'):
    """The value that goes with a label. Excel: the cell right of the label, else below it. Text: after the label
    on the same line (after ':' or spaces), else the next non-empty line."""
    e = ext(path); lab = label.strip().rstrip(':').lower()
    found = []
    if e in XLSX:
        wb = need('openpyxl').load_workbook(path, data_only=True)
        for ws in wb.worksheets:
            for row in ws.iter_rows():
                for c in row:
                    if isinstance(c.value, str) and c.value.strip().rstrip(':').lower() == lab:
                        for rr, cc in ((c.row, c.column + 1), (c.row + 1, c.column)):
                            v = ws.cell(rr, cc).value
                            if v not in (None, ''):
                                found.append({'where': f'{ws.title}!{ws.cell(rr, cc).coordinate}', 'value': v}); break
        return found
    rx = re.compile(r'(?<![\w])' + re.escape(label.strip().rstrip(':')) + r'\s*[:#.\-]?\s*(.*)$', re.I)
    for where, text in units(path, pages, ocr):
        lines = text.splitlines()
        for i, line in enumerate(lines):
            m = rx.search(line)
            if not m: continue
            v = m.group(1).strip().split('\t')[0].strip()
            if not v:
                cells = line.split('\t')                        # table row: label cell, value in the next cell
                for k, cell in enumerate(cells):
                    if cell.strip().rstrip(':').lower() == lab and k + 1 < len(cells) and cells[k + 1].strip():
                        v = cells[k + 1].strip(); break
            if not v:
                nxt = next((l.strip() for l in lines[i + 1:] if l.strip()), '')
                v = nxt
            if v: found.append({'where': where, 'value': v, 'line': line.strip()[:300]})
    return found


def compare(a, b, ocr='auto'):
    ta = [l.rstrip() for l in full_text(a, ocr=ocr).splitlines() if l.strip()]
    tb = [l.rstrip() for l in full_text(b, ocr=ocr).splitlines() if l.strip()]
    return list(difflib.unified_diff(ta, tb, fromfile=os.path.basename(a), tofile=os.path.basename(b), lineterm='', n=1))


# ---- tables -------------------------------------------------------------------------------------------------------
def tables(path, pages=None):
    e = ext(path); out = []
    if e == '.pdf':
        plumber = need('pdfplumber')
        with plumber.open(path) as pdf:
            for i in page_list(pages, len(pdf.pages)):
                pg = pdf.pages[i]
                found = pg.extract_tables() or pg.extract_tables({'vertical_strategy': 'text', 'horizontal_strategy': 'text'})
                for n, t in enumerate(found, 1):
                    rows = [[(c or '').strip() for c in r] for r in t if any((c or '').strip() for c in r)]
                    if rows: out.append({'where': f'page {i + 1} table {n}', 'rows': rows})
    elif e in DOCX:
        d = need('docx', 'python-docx').Document(path)
        for n, t in enumerate(d.tables, 1):
            out.append({'where': f'table {n}', 'rows': [[c.text.strip() for c in r.cells] for r in t.rows]})
    elif e in XLSX:
        wb = need('openpyxl').load_workbook(path, data_only=True, read_only=True)
        for ws in wb.worksheets:
            rows = [['' if v is None else str(v) for v in r] for r in ws.iter_rows(values_only=True)]
            rows = [r for r in rows if any(x.strip() for x in r)]
            if rows: out.append({'where': ws.title, 'rows': rows})
        wb.close()
    elif e in ('.csv', '.tsv', '.xls'):
        rows = [t.split('\t') for _, t in units(path)]
        out.append({'where': os.path.basename(path), 'rows': rows})
    elif e in PPTX:
        prs = need('pptx', 'python-pptx').Presentation(path)
        for s, slide in enumerate(prs.slides, 1):
            for sh in slide.shapes:
                if getattr(sh, 'has_table', False) and sh.has_table:
                    out.append({'where': f'slide {s}', 'rows': [[c.text for c in r.cells] for r in sh.table.rows]})
    else:
        raise Fail(f'No tables in {e} files.')
    return out


# ---- fields / fill / replace ------------------------------------------------------------------------------------
PH = re.compile(r'\{\{\s*([\w .-]+?)\s*\}\}')


def fields(path):
    e = ext(path)
    if e == '.pdf':
        rd = need('pypdf').PdfReader(path)
        fs = rd.get_fields() or {}
        return [{'name': k, 'type': str(v.get('/FT', '')).lstrip('/'), 'value': str(v.get('/V', '')),
                 'options': [str(o) for o in (v.get('/_States_') or [])]} for k, v in fs.items()]
    return [{'name': n, 'type': 'placeholder'} for n in sorted(set(PH.findall(full_text(path))))]


def _replace_runs(runs, finder, repl):
    """Replace in a paragraph's runs, even when a match spans runs; the replacement takes the first run's formatting."""
    count = 0
    pos = 0
    while True:
        full = ''.join(r.text for r in runs)
        m = finder(full, pos)
        if not m: return count
        s, e_, new = m
        acc, first, last = 0, None, None
        bounds = []
        for k, r in enumerate(runs):
            bounds.append((acc, acc + len(r.text))); acc += len(r.text)
        for k, (a, b) in enumerate(bounds):
            if first is None and a <= s < b: first = k
            if a < e_ <= b: last = k; break
        if first is None or last is None: return count
        fa, la = bounds[first][0], bounds[last][0]
        if first == last:
            t = runs[first].text; runs[first].text = t[:s - fa] + new + t[e_ - fa:]
        else:
            runs[first].text = runs[first].text[:s - fa] + new
            for k in range(first + 1, last): runs[k].text = ''
            runs[last].text = runs[last].text[e_ - la:]
        count += 1
        pos = s + len(new)


def _finder(old, new, regex):
    if isinstance(old, dict):                       # placeholders: {{name}} -> value
        def f(text, pos):
            m = PH.search(text, pos)
            while m and m.group(1).strip() not in old: m = PH.search(text, m.end())
            return (m.start(), m.end(), str(old[m.group(1).strip()])) if m else None
        return f
    rx = re.compile(old if regex else re.escape(old))
    def f(text, pos):
        m = rx.search(text, pos)
        return (m.start(), m.end(), m.expand(new) if regex else new) if m and m.end() > m.start() else None
    return f


def _docx_paragraphs(d):
    def from_cells(tables):
        for t in tables:
            for row in t.rows:
                for c in row.cells:
                    yield from c.paragraphs
                    yield from from_cells(c.tables)
    yield from d.paragraphs
    yield from from_cells(d.tables)
    for sec in d.sections:
        for part in (sec.header, sec.footer, sec.first_page_header, sec.first_page_footer):
            try:
                yield from part.paragraphs; yield from from_cells(part.tables)
            except Exception: pass


def replace(path, old, new, regex=False, out=None, force=False):
    e = ext(path); f = _finder(old, new, regex); n = 0
    target = new_name(path, out=out, force=force)
    if e in DOCX:
        d = need('docx', 'python-docx').Document(path)
        seen = []                                   # the XML elements themselves (ids of temporary proxies get reused)
        for p in _docx_paragraphs(d):
            if any(p._p is x for x in seen): continue
            seen.append(p._p); n += _replace_runs(p.runs, f, None)
        d.save(target)
    elif e in PPTX:
        prs = need('pptx', 'python-pptx').Presentation(path)
        for slide in prs.slides:
            for sh in slide.shapes:
                frames = [sh.text_frame] if sh.has_text_frame else []
                if getattr(sh, 'has_table', False) and sh.has_table:
                    frames += [c.text_frame for row in sh.table.rows for c in row.cells]
                for tf in frames:
                    for p in tf.paragraphs: n += _replace_runs(p.runs, f, None)
        prs.save(target)
    elif e in XLSX:
        openpyxl = need('openpyxl')
        wb = openpyxl.load_workbook(path, keep_vba=e == '.xlsm')
        for ws in wb.worksheets:
            for row in ws.iter_rows():
                for c in row:
                    if isinstance(c.value, str) and not c.value.startswith('='):
                        v, pos, k = c.value, 0, 0
                        while True:
                            m = f(v, pos)
                            if not m: break
                            v = v[:m[0]] + m[2] + v[m[1]:]; pos = m[0] + len(m[2]); k += 1
                        if k: c.value = v; n += k
        wb.save(target)
    else:
        raise Fail(f'replace works on DOCX, PPTX and XLSX ({e} given). PDFs: use fill for form fields, or convert.')
    return {'replaced': n, 'out': target}


def fill(path, sets, out=None, force=False):
    vals = {}
    for s in sets:
        if '=' not in s: raise Fail(f'--set needs NAME=VALUE ({s!r}).')
        k, v = s.split('=', 1); vals[k.strip()] = v
    e = ext(path)
    if e == '.pdf':
        pypdf = need('pypdf')
        rd = pypdf.PdfReader(path)
        known = rd.get_fields() or {}
        missing = [k for k in vals if k not in known]
        if missing: raise Fail(f'No such form field(s): {", ".join(missing)}. Fields: {", ".join(list(known)[:40])}')
        w = pypdf.PdfWriter(clone_from=rd)
        for page in w.pages:
            w.update_page_form_field_values(page, vals, auto_regenerate=False)
        w.set_need_appearances_writer(True)
        target = new_name(path, 'filled', out=out, force=force)
        with open(target, 'wb') as fh: w.write(fh)
        return {'filled': len(vals), 'out': target}
    if e in XLSX and all(re.match(r"^([^!]+!)?\$?[A-Z]{1,3}\$?\d+$", k, re.I) for k in vals):
        openpyxl = need('openpyxl')
        wb = openpyxl.load_workbook(path, keep_vba=e == '.xlsm')
        for k, v in vals.items():
            sheet, cell = (k.split('!', 1) if '!' in k else (None, k))
            ws = wb[sheet.strip("'")] if sheet else wb.active
            try: v2 = int(v) if re.fullmatch(r'-?\d+', v) else float(v) if re.fullmatch(r'-?\d*\.\d+', v) else v
            except ValueError: v2 = v
            ws[cell.replace('$', '')] = v2
        target = new_name(path, 'filled', out=out, force=force)
        wb.save(target)
        return {'filled': len(vals), 'out': target}
    r = replace(path, vals, None, out=out or new_name(path, 'filled', force=force), force=True)
    return {'filled': r['replaced'], 'out': r['out']}


# ---- PDF assembly ---------------------------------------------------------------------------------------------
def merge(out, files, force=False):
    pypdf = need('pypdf')
    if os.path.exists(out) and not force: raise Fail(f'{out} already exists (use --force).')
    w = pypdf.PdfWriter()
    for f in files: w.append(f)
    with open(out, 'wb') as fh: w.write(fh)
    return {'out': out, 'pages': len(w.pages)}


def split(path, pages=None, each=False, out=None, force=False):
    pypdf = need('pypdf')
    rd = pypdf.PdfReader(path)
    sel = page_list(pages, len(rd.pages))
    base = os.path.splitext(out or path)[0]
    outs = []
    groups = [[i] for i in sel] if each else [sel]
    for g in groups:
        w = pypdf.PdfWriter()
        for i in g: w.add_page(rd.pages[i])
        name = out if (out and not each) else f'{base} (page {g[0] + 1}).pdf' if each else f'{base} (pages {pages}).pdf'
        if os.path.exists(name) and not force: raise Fail(f'{name} already exists (use --force).')
        with open(name, 'wb') as fh: w.write(fh)
        outs.append(name)
    return {'out': outs}


def rotate(path, degrees, pages=None, out=None, force=False):
    pypdf = need('pypdf')
    rd = pypdf.PdfReader(path); w = pypdf.PdfWriter(clone_from=rd)
    for i in page_list(pages, len(w.pages)): w.pages[i].rotate(int(degrees))
    target = new_name(path, 'rotated', out=out, force=force)
    with open(target, 'wb') as fh: w.write(fh)
    return {'out': target}


# ---- conversion ----------------------------------------------------------------------------------------------------
def find_soffice():
    cands = [shutil.which('soffice'), shutil.which('soffice.exe')]
    for root in (os.environ.get('ProgramFiles', r'C:\Program Files'), os.environ.get('ProgramFiles(x86)', r'C:\Program Files (x86)')):
        cands.append(os.path.join(root, 'LibreOffice', 'program', 'soffice.exe'))
    scoop = os.environ.get('SCOOP') or os.path.join(os.path.expanduser('~'), 'scoop')
    cands.append(os.path.join(scoop, 'apps', 'libreoffice', 'current', 'LibreOffice', 'program', 'soffice.exe'))
    cands += ['/usr/bin/soffice', '/Applications/LibreOffice.app/Contents/MacOS/soffice']
    return next((c for c in cands if c and os.path.exists(c)), None)


def office_com(path, target):
    """Microsoft Office (if installed) through tools\\office-com.ps1: Word, Excel, PowerPoint save as PDF."""
    if not WIN: return False
    ps = os.path.join(os.environ.get('SystemRoot', r'C:\Windows'), r'System32\WindowsPowerShell\v1.0\powershell.exe')
    r = subprocess.run([ps, '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', os.path.join(HERE, 'office-com.ps1'),
                        '-In', os.path.abspath(path), '-Out', os.path.abspath(target)],
                       capture_output=True, text=True, creationflags=0x08000000)
    return r.returncode == 0 and os.path.exists(target)


def text_to_pdf(src, target):
    fpdf = need('fpdf', 'fpdf2')
    pdf = fpdf.FPDF(format='Letter'); pdf.set_auto_page_break(True, margin=15); pdf.add_page()
    def latin(s): return s.encode('latin-1', 'replace').decode('latin-1')
    NL = {'new_x': 'LMARGIN', 'new_y': 'NEXT'}                  # back to the left margin after each block
    e = ext(src)
    if e in ('.csv', '.tsv'):
        rows = [t.split('\t') for _, t in units(src)]
        pdf.set_font('Helvetica', size=9)
        with pdf.table() as tbl:
            for r in rows:
                row = tbl.row()
                for c in r: row.cell(latin(c))
    else:
        lines = read_text_file(src).splitlines(); i = 0
        while i < len(lines):
            line = lines[i]
            if line.strip().startswith('|'):                       # a Markdown table -> a real table
                rows = []
                while i < len(lines) and lines[i].strip().startswith('|'):
                    cells = [c.strip() for c in lines[i].strip().strip('|').split('|')]
                    if not all(re.fullmatch(r':?-{2,}:?', c) for c in cells): rows.append(cells)
                    i += 1
                pdf.set_font('Helvetica', size=10)
                with pdf.table() as tbl:
                    for r in rows:
                        row = tbl.row()
                        for c in r: row.cell(latin(c))
                pdf.ln(3); continue
            i += 1
            m = re.match(r'^(#{1,3})\s+(.*)', line)
            if m:
                pdf.set_font('Helvetica', 'B', {1: 18, 2: 14, 3: 12}[len(m.group(1))]); pdf.multi_cell(0, 9, latin(m.group(2)), **NL); pdf.ln(1)
            elif re.match(r'^\s*[-*]\s+', line):
                pdf.set_font('Helvetica', size=11); pdf.multi_cell(0, 6, latin('  - ' + re.sub(r'^\s*[-*]\s+', '', line)), **NL)
            elif line.strip():
                pdf.set_font('Helvetica', size=11); pdf.multi_cell(0, 6, latin(line), **NL)
            else:
                pdf.ln(4)
    pdf.output(target)


def to_pdf(path, out=None, force=False):
    target = new_name(path, None, '.pdf', out, force) if out else os.path.splitext(path)[0] + '.pdf'
    if os.path.exists(target) and not force and not out: raise Fail(f'{target} already exists (use --out or --force).')
    e = ext(path)
    if e in ('.txt', '.md', '.csv', '.tsv', '.log'):
        text_to_pdf(path, target); return {'out': target, 'by': 'built in (fpdf2)'}
    if office_com(path, target): return {'out': target, 'by': 'Microsoft Office'}
    so = find_soffice()
    if so:
        outdir = tempfile.mkdtemp(prefix='occ-conv-')
        subprocess.run([so, '--headless', '--convert-to', 'pdf', '--outdir', outdir, os.path.abspath(path)], capture_output=True, timeout=300)
        made = os.path.join(outdir, os.path.splitext(os.path.basename(path))[0] + '.pdf')
        if os.path.exists(made): shutil.move(made, target); return {'out': target, 'by': 'LibreOffice'}
    raise Fail('Converting this to PDF needs Microsoft Office or LibreOffice on this PC. LibreOffice, no admin: tools\\get.bat extras/libreoffice')


def convert(path, fmt, out=None, force=False):
    fmt = fmt.lower().lstrip('.'); e = ext(path)
    target = out or os.path.splitext(path)[0] + '.' + fmt
    if os.path.exists(target) and not force: raise Fail(f'{target} already exists (use --out or --force).')
    if fmt == 'pdf': return to_pdf(path, out=target, force=True)
    if fmt == 'txt':
        with open(target, 'w', encoding='utf-8') as f: f.write(full_text(path))
        return {'out': target, 'by': 'office.py'}
    if fmt == 'csv' and e in XLSX + ('.xls',):
        with open(target, 'w', newline='', encoding='utf-8-sig') as f:
            w = csv.writer(f)
            for t in tables(path)[:1]: w.writerows(t['rows'])
        return {'out': target, 'by': 'office.py (first sheet)'}
    if fmt == 'xlsx' and e in ('.csv', '.tsv', '.xls'):
        openpyxl = need('openpyxl'); wb = openpyxl.Workbook(); ws = wb.active
        for t in tables(path):
            for r in t['rows']: ws.append([_num(c) for c in r])
        wb.save(target); return {'out': target, 'by': 'office.py'}
    pandoc = shutil.which('pandoc')
    pandoc_in = {'.docx': 'docx', '.md': 'markdown', '.html': 'html', '.htm': 'html', '.odt': 'odt', '.rtf': 'rtf', '.epub': 'epub', '.txt': 'markdown'}
    if pandoc and e in pandoc_in and fmt in ('docx', 'md', 'html', 'odt', 'rtf', 'epub'):
        r = subprocess.run([pandoc, path, '-f', pandoc_in[e], '-t', {'md': 'gfm'}.get(fmt, fmt), '-o', target], capture_output=True, text=True)
        if r.returncode == 0: return {'out': target, 'by': 'pandoc'}
    so = find_soffice()
    if so:
        outdir = tempfile.mkdtemp(prefix='occ-conv-')
        subprocess.run([so, '--headless', '--convert-to', fmt, '--outdir', outdir, os.path.abspath(path)], capture_output=True, timeout=300)
        made = os.path.join(outdir, os.path.splitext(os.path.basename(path))[0] + '.' + fmt)
        if os.path.exists(made): shutil.move(made, target); return {'out': target, 'by': 'LibreOffice'}
    raise Fail(f'{e} to {fmt} needs ' + ('pandoc (tools\\get.bat pandoc) or ' if fmt in ('docx', 'md', 'html', 'odt') else '')
               + 'LibreOffice (tools\\get.bat extras/libreoffice) on this PC.')


def _num(s):
    s = str(s).strip()
    if re.fullmatch(r'-?\d+', s): return int(s)
    if re.fullmatch(r'-?\d*\.\d+', s): return float(s)
    return s


def new_doc(target, src, force=False):
    if os.path.exists(target) and not force: raise Fail(f'{target} already exists (use --force).')
    e = ext(target)
    lines = read_text_file(src).splitlines() if ext(src) not in ('.csv', '.tsv') else None
    if e == '.pdf':
        text_to_pdf(src, target)
    elif e in DOCX:
        docx = need('docx', 'python-docx'); d = docx.Document()
        if lines is None:
            rows = [t.split('\t') for _, t in units(src)]
            tbl = d.add_table(rows=0, cols=max(len(r) for r in rows)); tbl.style = 'Table Grid'
            for r in rows:
                cells = tbl.add_row().cells
                for k, c in enumerate(r): cells[k].text = c
        else:
            i = 0
            while i < len(lines):
                line = lines[i]
                m = re.match(r'^(#{1,4})\s+(.*)', line)
                if m: d.add_heading(m.group(2), level=len(m.group(1)))
                elif re.match(r'^\s*[-*]\s+', line): d.add_paragraph(re.sub(r'^\s*[-*]\s+', '', line), style='List Bullet')
                elif re.match(r'^\s*\d+[.)]\s+', line): d.add_paragraph(re.sub(r'^\s*\d+[.)]\s+', '', line), style='List Number')
                elif line.strip().startswith('|'):
                    rows = []
                    while i < len(lines) and lines[i].strip().startswith('|'):
                        cells = [c.strip() for c in lines[i].strip().strip('|').split('|')]
                        if not all(re.fullmatch(r':?-{2,}:?', c) for c in cells): rows.append(cells)
                        i += 1
                    tbl = d.add_table(rows=0, cols=max(len(r) for r in rows)); tbl.style = 'Table Grid'
                    for r in rows:
                        cells = tbl.add_row().cells
                        for k, c in enumerate(r): cells[k].text = c
                    continue
                elif line.strip(): d.add_paragraph(line)
                i += 1
        d.save(target)
    elif e in XLSX:
        openpyxl = need('openpyxl'); wb = openpyxl.Workbook(); ws = wb.active
        rows = [t.split('\t') for _, t in units(src)] if lines is None else [[l] for l in lines]
        for r in rows: ws.append([_num(c) for c in r])
        wb.save(target)
    elif e in PPTX:
        pptx = need('pptx', 'python-pptx'); prs = pptx.Presentation()
        slide = None
        for line in lines or []:
            m = re.match(r'^#{1,2}\s+(.*)', line)
            if m:
                slide = prs.slides.add_slide(prs.slide_layouts[1]); slide.shapes.title.text = m.group(1)
                body = slide.placeholders[1].text_frame; body.text = ''
            elif line.strip() and slide is not None:
                cells = [c.strip() for c in line.strip().strip('|').split('|')] if line.strip().startswith('|') else None
                if cells and all(re.fullmatch(r':?-{2,}:?', c) for c in cells): continue      # a Markdown table's --- row
                p = body.add_paragraph() if body.text else body.paragraphs[0]
                p.text = '   '.join(cells) if cells else re.sub(r'^\s*[-*]\s+', '', line)
        prs.save(target)
    else:
        raise Fail(f'new makes .docx, .xlsx, .pptx or .pdf ({e} given).')
    return {'out': target}


# ---- command line -----------------------------------------------------------------------------------------------
def main(argv=None):
    ap = argparse.ArgumentParser(prog='office.py', description=__doc__.split('\n')[0], formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('cmd'); ap.add_argument('args', nargs='*')
    ap.add_argument('--pages'); ap.add_argument('--ocr', default='auto', choices=('auto', 'always', 'never'))
    ap.add_argument('--regex', action='store_true'); ap.add_argument('--json', action='store_true')
    ap.add_argument('--set', action='append', default=[]); ap.add_argument('--out'); ap.add_argument('--force', action='store_true')
    ap.add_argument('--to'); ap.add_argument('--from', dest='src'); ap.add_argument('--csv'); ap.add_argument('--each', action='store_true')
    ap.add_argument('--dpi', type=int, default=150)
    a = ap.parse_args(argv)
    A = a.args
    def arg(i, what):
        if len(A) <= i: raise Fail(f'{a.cmd} needs {what}.')
        return A[i]
    c = a.cmd.lower()
    if c in ('help', '-h'): print(__doc__); return 0
    if c == 'text':
        if a.json: res = [{'where': w, 'text': t} for w, t in units(arg(0, 'a file'), a.pages, a.ocr)]
        else: print(full_text(arg(0, 'a file'), a.pages, a.ocr)); return 0
    elif c == 'info': res = info(arg(0, 'a file'))
    elif c == 'find': res = find(arg(0, 'a file'), arg(1, 'what to find'), a.regex, a.pages, a.ocr)
    elif c == 'value': res = value(arg(0, 'a file'), arg(1, 'a label'), a.pages, a.ocr)
    elif c == 'compare': res = compare(arg(0, 'two files'), arg(1, 'two files'), a.ocr)
    elif c == 'tables':
        res = tables(arg(0, 'a file'), a.pages)
        if a.csv:
            os.makedirs(a.csv, exist_ok=True)
            for n, t in enumerate(res, 1):
                with open(os.path.join(a.csv, f'table{n:02d}.csv'), 'w', newline='', encoding='utf-8-sig') as f: csv.writer(f).writerows(t['rows'])
    elif c == 'fields': res = fields(arg(0, 'a file'))
    elif c == 'fill': res = fill(arg(0, 'a file'), a.set, a.out, a.force)
    elif c == 'replace': res = replace(arg(0, 'a file'), arg(1, 'the old text'), arg(2, 'the new text'), a.regex, a.out, a.force)
    elif c == 'merge': res = merge(arg(0, 'the output PDF'), A[1:] or [arg(1, 'PDFs to join')], a.force)
    elif c == 'split': res = split(arg(0, 'a PDF'), a.pages, a.each, a.out, a.force)
    elif c == 'rotate': res = rotate(arg(0, 'a PDF'), arg(1, 'degrees (90, 180, 270)'), a.pages, a.out, a.force)
    elif c == 'images':
        outdir = a.out or os.path.splitext(arg(0, 'a PDF'))[0] + ' (pages)'
        os.makedirs(outdir, exist_ok=True)
        res = {'images': [f for _, f in pdf_page_images(A[0], a.pages, a.dpi, outdir)]}
    elif c == 'to-pdf': res = to_pdf(arg(0, 'a file'), a.out, a.force)
    elif c == 'convert': res = convert(arg(0, 'a file'), a.to or arg(1, '--to FORMAT'), a.out, a.force)
    elif c == 'new': res = new_doc(arg(0, 'the file to make'), a.src or arg(1, '--from FILE'), a.force)
    else: raise Fail(f'Unknown command {a.cmd!r}. office.py help lists them.')
    if a.json or not isinstance(res, list):
        print(json.dumps(res, indent=1, default=str, ensure_ascii=False))
    else:
        if c == 'compare':
            print('\n'.join(res) if res else 'No differences in the text.')
        elif c == 'tables':
            for t in res:
                print(f"== {t['where']}"); print('\n'.join('\t'.join(r) for r in t['rows'])); print()
        else:
            for r in res: print('  '.join(f'{k}: {v}' for k, v in r.items()))
            if not res: print('Nothing found.')
    return 1 if (isinstance(res, list) and not res and c in ('find', 'value')) or (c == 'compare' and res) else 0


if __name__ == '__main__':
    try:
        sys.stdout.reconfigure(encoding='utf-8', errors='replace')
        sys.exit(main())
    except Fail as e:
        print(f'office.py: {e}', file=sys.stderr); sys.exit(2)
    except Exception as e:
        print(f'office.py: {type(e).__name__}: {e}', file=sys.stderr); sys.exit(2)
