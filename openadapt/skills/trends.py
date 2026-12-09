"""
trends.py - Google Trends, both ways: what's trending in a place, and where a term is hot.
    trends.py now   [--geo US-IN | --geo Indiana] [--hours 24] [--top 25]      trending searches in a place right now
    trends.py where "air fryer" [--geo US] [--by state|metro|city|country] [--when 12m]
                                                                                 where a term (or up to 5, comma-separated) is searched most
    trends.py related "air fryer" [--geo US-IN] [--when 12m]                     top and rising searches that go with a term
    trends.py over-time "air fryer,instant pot" [--geo US] [--when 5y]           interest over time (0-100, one shared scale)
    trends.py place "Chicago"                                                    find a place's Trends code (US-IL, US-IL-602 ...)
  Uses trendspy (MIT, github.com/sdil87/trendspy): plain HTTPS to trends.google.com, the same requests the Trends
  website makes. No browser, no account, no server, nothing listening. Numbers are Google's relative interest
  (0-100 within the request), not search counts; "volume" on trending searches is Google's rounded estimate.
  Prints readable lines, then one JSON line (the last line) for OCC.
"""
import argparse, html, json, re, sys, time

WHEN = {'1h': 'now 1-H', '4h': 'now 4-H', '1d': 'now 1-d', '7d': 'now 7-d', '30d': 'today 1-m', '90d': 'today 3-m',
        '12m': 'today 12-m', '1y': 'today 12-m', '5y': 'today 5-y', 'all': 'all'}
BY = {'state': 'REGION', 'region': 'REGION', 'metro': 'DMA', 'dma': 'DMA', 'city': 'CITY', 'country': 'COUNTRY'}
CODE = re.compile(r'^[A-Za-z]{2}(-[A-Za-z0-9]{1,3}){0,2}$')


def out(obj):
    print(json.dumps(obj, ensure_ascii=False, default=str))


def fail(msg, code=1):
    print(msg, file=sys.stderr)
    out({'ok': False, 'error': msg})
    sys.exit(code)


def client():
    try:
        from trendspy import Trends
    except ImportError:
        fail("trendspy isn't installed in the kit Python: python -m pip install trendspy", 3)
    return Trends(request_delay=1.0)


def call(fn, *a, **k):
    """Google answers 429 when asked too fast: wait and try again, twice, then say so plainly."""
    for wait in (0, 20, 60):
        if wait:
            print(f'Google Trends asked us to slow down; waiting {wait}s ...', file=sys.stderr)
            time.sleep(wait)
        try:
            return fn(*a, **k)
        except Exception as e:
            s = f'{type(e).__name__}: {e}'
            if '429' in s or 'Quota' in s or 'TooManyRequests' in s:
                last = s
                continue
            fail(f'Google Trends request failed: {s[:300]}')
    fail('Google Trends kept refusing (too many requests from this connection). Try again in a few minutes.', 4)


def resolve_geo(tr, geo):
    """'' = worldwide. A code (US, US-IN, US-IL-602) is used as is; a name is looked up."""
    geo = (geo or '').strip()
    if not geo or geo.lower() in ('world', 'worldwide', 'global'):
        return '', 'the whole world'
    if CODE.match(geo) and (len(geo) == 2 or '-' in geo):
        return geo.upper(), geo.upper()
    hits = call(tr.geo, find=geo) or []
    if not hits:
        fail(f'No Google Trends place matches "{geo}". Try a code like US-IN, or: trends.py place "{geo}"')
    exact = [h for h in hits if str(h.get('name', '')).lower() == geo.lower()]
    best = (exact or sorted(hits, key=lambda h: len(str(h.get('id', '')))))[0]
    if len(hits) > 1 and not exact:
        print(f'"{geo}" matched {len(hits)} places; using {best["name"]} ({best["id"]}). Others: '
              + ', '.join(f'{h["name"]} ({h["id"]})' for h in hits[1:6]), file=sys.stderr)
    return str(best['id']), f'{best["name"]} ({best["id"]})'


def terms_of(s):
    t = [x.strip() for x in (s or '').split(',') if x.strip()]
    if not t:
        fail('Give a search term (or up to 5, comma-separated).')
    if len(t) > 5:
        fail('Google Trends compares at most 5 terms at once.')
    return t


def when_of(s):
    s = (s or '12m').strip()
    return WHEN.get(s.lower(), s)


def records(df, limit=None):
    if df is None or getattr(df, 'empty', True):
        return []
    df = df.reset_index() if df.index.name else df
    rows = json.loads(df.to_json(orient='records', date_format='iso'))
    return rows[:limit] if limit else rows


def vol_num(v):
    """Google's volume: 50000 or '2000+' (RSS). As a number for sorting."""
    if isinstance(v, (int, float)):
        return int(v)
    m = re.match(r'([\d,]+)', str(v or ''))
    return int(m.group(1).replace(',', '')) if m else 0


def cmd_now(tr, a):
    code, label = resolve_geo(tr, a.geo or 'US')
    if not code:
        fail('Trending-now needs a country or region (US, US-IN, GB ...); worldwide isn\'t offered by Google.')
    hours = max(1, min(int(a.hours), 191))
    rows, source = [], 'trending-now'
    try:   # the Trending Now page's own data: volume, growth, start time, related terms (Google changes it now and then)
        items = list(tr.trending_now(geo=code, hours=hours))
        for k in items:
            rows.append({'term': k.keyword, 'volume': k.volume, 'growth_pct': k.volume_growth_pct,
                         'active': not k.is_trend_finished, 'hours_ago': round(k.hours_since_started(), 1),
                         'related': list(k.trend_keywords or [])[:6], 'topics': k.topic_names[:3]})
    except Exception as e:
        print(f'(Trending Now data unavailable: {type(e).__name__}; using Google\'s trending RSS feed, about the last 24h)', file=sys.stderr)
    if not rows:
        source, hours = 'rss', 24
        for k in call(tr.trending_now_by_rss, geo=code):
            started = getattr(k, 'started', None)
            rows.append({'term': k.keyword, 'volume': getattr(k, 'volume', None), 'active': True,
                         **({'hours_ago': round((time.time() - started) / 3600, 1)} if started else {}),
                         'related': list(getattr(k, 'trend_keywords', None) or [])[:6],
                         'news': [html.unescape(n.title) for n in (getattr(k, 'news', None) or [])[:2] if getattr(n, 'title', None)]})
    total = len(rows)
    rows.sort(key=lambda r: vol_num(r.get('volume')), reverse=True)
    rows = rows[:a.top]
    print(f'Trending searches in {label}, last {hours}h ({total} total, top {len(rows)} by volume):')
    for i, r in enumerate(rows, 1):
        v = r.get('volume')
        vol = f'{v:,}+' if isinstance(v, int) and v else (str(v) if v else '?')
        extra = f', started {r["hours_ago"]}h ago' if 'hours_ago' in r else ''
        tags = r.get('topics') or r.get('news') or []
        print(f'{i:>3}. {r["term"]}  -  {vol} searches{"" if r["active"] else " (cooling)"}{extra}'
              + (f'  [{"; ".join(tags)}]' if tags else ''))
    out({'ok': True, 'mode': 'now', 'geo': code, 'place': label, 'hours': hours, 'source': source, 'total': total, 'trends': rows})


def cmd_where(tr, a):
    terms = terms_of(a.term)
    code, label = resolve_geo(tr, a.geo)
    by = (a.by or ('country' if not code else 'state')).lower()
    if by not in BY:
        fail('--by is one of: state, metro, city, country')
    df = call(tr.interest_by_region, terms if len(terms) > 1 else terms[0], timeframe=when_of(a.when), geo=code,
              resolution=BY[by], inc_low_vol=a.low or by == 'city')   # Google lists cities only with low-volume places on
    rows = records(df)
    key = terms[0] if terms[0] in (rows[0] if rows else {}) else None
    if rows and not key:   # trendspy names value columns after the request's bullets; fall back to the first number
        key = next((c for c, v in rows[0].items() if isinstance(v, (int, float)) and c not in ('lat', 'lng')), None)
    if key:
        rows.sort(key=lambda r: r.get(key) or 0, reverse=True)
    rows = [r for r in rows if any((r.get(t) or 0) > 0 for t in r if t not in ('geoName', 'geoCode', 'lat', 'lng'))]
    print(f'Where {" vs ".join(terms)} is searched most, by {by}, in {label}, {a.when or "12m"} (0-100, 100 = highest share):')
    for i, r in enumerate(rows[:a.top], 1):
        vals = ', '.join(f'{c} {r[c]}' for c in r if c not in ('geoName', 'geoCode', 'lat', 'lng'))
        print(f'{i:>3}. {r.get("geoName")}' + (f' ({r["geoCode"]})' if r.get('geoCode') else '') + f'  {vals}')
    if not rows:
        print('  (Google has too little data for this term at that level. Try a wider place, --by state, or --low.)')
    out({'ok': True, 'mode': 'where', 'terms': terms, 'geo': code, 'place': label, 'by': by, 'when': a.when or '12m',
         'regions': rows[:max(a.top, 50)]})


def cmd_related(tr, a):
    term = terms_of(a.term)[0]
    code, label = resolve_geo(tr, a.geo)
    try:   # Google rations related queries per referer; trendspy's documented way round it is to ask as from google.com
        res = tr.related_queries(term, timeframe=when_of(a.when), geo=code, headers={'referer': 'https://www.google.com/'})
    except Exception:
        res = call(tr.related_queries, term, timeframe=when_of(a.when), geo=code)
    top, rising = records(res.get('top'), a.top), records(res.get('rising'), a.top)
    print(f'Searches that go with "{term}" in {label}, {a.when or "12m"}:')
    print('  Top:    ' + ('; '.join(f'{r.get("query")} ({r.get("value")})' for r in top) or '(none)'))
    print('  Rising: ' + ('; '.join(f'{r.get("query")} ({r.get("formattedValue") or (f'+{r["value"]:,}%' if isinstance(r.get('value'), int) else r.get('value'))})' for r in rising) or '(none)'))
    out({'ok': True, 'mode': 'related', 'term': term, 'geo': code, 'place': label, 'when': a.when or '12m',
         'top': top, 'rising': rising})


def cmd_over_time(tr, a):
    terms = terms_of(a.term)
    code, label = resolve_geo(tr, a.geo)
    df = call(tr.interest_over_time, terms, timeframe=when_of(a.when or '5y'), geo=code)
    rows = records(df)
    cols = [t for t in terms if rows and t in rows[0]]
    print(f'Interest over time in {label}, {a.when or "5y"} ({len(rows)} points, 0-100 on one scale):')
    for t in cols:
        vals = [r[t] for r in rows if isinstance(r.get(t), (int, float))]
        if vals:
            peak = max(rows, key=lambda r: r.get(t) or 0)
            date = next((v for k, v in peak.items() if 'date' in k.lower() or 'time' in k.lower()), '')
            print(f'  {t}: now {vals[-1]}, average {round(sum(vals) / len(vals), 1)}, peak {max(vals)} at {str(date)[:10]}')
    out({'ok': True, 'mode': 'over-time', 'terms': terms, 'geo': code, 'place': label, 'when': a.when or '5y',
         'points': rows})


def cmd_place(tr, a):
    hits = call(tr.geo, find=a.term) or []
    for h in hits[:25]:
        print(f'  {h.get("name")}  ->  {h.get("id")}')
    if not hits:
        print(f'  No place matches "{a.term}".')
    out({'ok': True, 'mode': 'place', 'find': a.term, 'places': hits[:25]})


def main():
    p = argparse.ArgumentParser(description='Google Trends: what is trending where, and where a term is trending.')
    p.add_argument('mode', choices=['now', 'where', 'related', 'over-time', 'place'])
    p.add_argument('term', nargs='?', default='')
    p.add_argument('--geo', default='', help='US, US-IN, US-IL-602, or a place name ("Indiana", "Chicago"); blank = worldwide (now: US)')
    p.add_argument('--by', default='', help='where: state, metro, city or country')
    p.add_argument('--when', default='', help='1h 4h 1d 7d 30d 90d 12m 5y all, or "2026-01-01 2026-06-30"')
    p.add_argument('--hours', default=24, type=int, help='now: look-back window, 1-191 hours')
    p.add_argument('--top', default=25, type=int)
    p.add_argument('--low', action='store_true', help='where: include places with little data')
    a = p.parse_args()
    if a.mode != 'now' and not a.term.strip():
        fail(f'{a.mode} needs a search term (or a place name for "place").')
    tr = client()
    {'now': cmd_now, 'where': cmd_where, 'related': cmd_related, 'over-time': cmd_over_time, 'place': cmd_place}[a.mode](tr, a)


if __name__ == '__main__':
    main()
