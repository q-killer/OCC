"""mock_telegram.py - (tools/occ-test) a stand-in for api.telegram.org on 127.0.0.1, for testing OCC's Telegram connect. Written by Claude.
Knows one bot token. getUpdates returns a "/start <code>" message once tap.txt (written by the test, like a phone
tapping Start) holds the text. Several messages: one per line as "<update id> <sender> <text>", sender "jon" (the owner)
or any other name (a stranger); updates below the asked offset are left out, like Telegram. Every call is logged to calls.jsonl; sendMessage texts to sent.jsonl."""
import json, os, re, sys, time
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
HERE = os.path.dirname(os.path.abspath(__file__))
STATE = sys.argv[2] if len(sys.argv) > 2 else HERE
TOKEN = '123456789:AAH4kTESTtokenTESTtokenTESTtokenXYZ'   # 35 after the colon, like BotFather's
def log(name, obj):
    with open(os.path.join(STATE, name), 'a', encoding='utf-8') as f: f.write(json.dumps(obj) + '\n')
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def reply(self, code, obj):
        b = json.dumps(obj).encode(); self.send_response(code)
        self.send_header('Content-Type', 'application/json'); self.send_header('Content-Length', str(len(b))); self.end_headers(); self.wfile.write(b)
    def do_POST(self):
        n = int(self.headers.get('Content-Length') or 0); raw = self.rfile.read(n) if n else b''
        try: body = json.loads(raw or b'{}')
        except Exception: body = {'_raw': raw.decode('utf-8', 'replace')}
        parts = self.path.strip('/').split('/')
        tok, method = (parts[0][3:] if parts and parts[0].startswith('bot') else ''), (parts[1] if len(parts) > 1 else '')
        log('calls.jsonl', {'t': time.strftime('%H:%M:%S'), 'method': method, 'token_ok': tok == TOKEN, 'body': body})
        if tok != TOKEN: return self.reply(401, {'ok': False, 'error_code': 401, 'description': 'Unauthorized'})
        if method == 'getMe': return self.reply(200, {'ok': True, 'result': {'id': 123456789, 'is_bot': True, 'first_name': 'OCC Test', 'username': 'occ_test_bot'}})
        if method == 'getUpdates':
            off = int(body.get('offset') or 0); tap = os.path.join(STATE, 'tap.txt'); ups = []
            if os.path.exists(tap):
                raw = open(tap, encoding='utf-8-sig').read().strip()   # -sig: a byte-order mark is not part of the message
                lines = [l for l in raw.splitlines() if l.strip()]
                multi = lines and all(re.match(r'^\d+ \w+ ', l) for l in lines)
                for l in (lines if multi else [raw]):
                    uid, who, text = (int(l.split(' ', 2)[0]), l.split(' ', 2)[1], l.split(' ', 2)[2]) if multi else (1001, 'jon', l)
                    if uid < off: continue
                    uidn, first, user = (555000111, 'Jon', 'jon_test') if who == 'jon' else (777000000 + len(who), who.title(), who)
                    ups.append({'update_id': uid, 'message': {'message_id': uid, 'date': int(time.time()), 'text': text,
                                'chat': {'id': uidn, 'type': 'private', 'first_name': first},
                                'from': {'id': uidn, 'is_bot': False, 'first_name': first, 'username': user}}})
            return self.reply(200, {'ok': True, 'result': ups})
        if method == 'sendMessage':
            log('sent.jsonl', body); return self.reply(200, {'ok': True, 'result': {'message_id': 8}})
        return self.reply(200, {'ok': True, 'result': True})
    do_GET = do_POST
port = int(sys.argv[1]) if len(sys.argv) > 1 else 18765
ThreadingHTTPServer(('127.0.0.1', port), H).serve_forever()
