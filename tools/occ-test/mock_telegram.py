"""mock_telegram.py - (tools/occ-test) a stand-in for api.telegram.org on 127.0.0.1, for testing OCC's Telegram connect. Written by Claude.
Knows one bot token. getUpdates returns a "/start <code>" message once tap.txt (written by the test, like a phone
tapping Start) holds the text. Several messages: one per line as "<update id> <sender> <text>", sender "jon" (the owner)
or any other name (a stranger); updates below the asked offset are left out, like Telegram. A text of "!cb:<data>" is a
button press (callback_query) instead. Also stands in for Ollama (/api/tags, /api/chat): a message mentioning
"marketplace", "seller", "clean up", "test page", "weekly report" or "new trick" comes back as a task (see below),
"two people" as something to tell the run in progress, "companion pass" as a fact to remember,
anything else as an answer; every chat request is logged to llm.jsonl. Every call is logged to calls.jsonl; sendMessage texts to sent.jsonl."""
import json, os, re, sys, time
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
HERE = os.path.dirname(os.path.abspath(__file__))
STATE = sys.argv[2] if len(sys.argv) > 2 else HERE
TOKEN = '123456789:AAH4kTESTtokenTESTtokenTESTtokenXYZ'   # 35 after the colon, like BotFather's
def log(name, obj):
    with open(os.path.join(STATE, name), 'a', encoding='utf-8') as f: f.write(json.dumps(obj) + '\n')
class H(BaseHTTPRequestHandler):
    mid = 100
    def log_message(self, *a): pass
    def reply(self, code, obj):
        b = json.dumps(obj).encode(); self.send_response(code)
        self.send_header('Content-Type', 'application/json'); self.send_header('Content-Length', str(len(b))); self.end_headers(); self.wfile.write(b)
    def do_POST(self):
        n = int(self.headers.get('Content-Length') or 0); raw = self.rfile.read(n) if n else b''
        try: body = json.loads(raw or b'{}')
        except Exception: body = {'_raw': raw.decode('utf-8', 'replace')}
        if self.path.startswith('/api/'):                       # the stand-in model engine
            if self.path.startswith('/api/tags'): return self.reply(200, {'models': [{'name': 'mock-model:latest'}]})
            if self.path.startswith('/api/chat'):
                log('llm.jsonl', body); user = (body.get('messages') or [{}])[-1].get('content', '')
                new = user.lower().rsplit('from the owner:', 1)[-1]
                def task(t, cons=False, saved='', reply='On it.'): return {'kind': 'task', 'reply': reply, 'task': t, 'consequential': cons, 'saved_task': saved, 'values': [], 'remember': []}
                if 'two people' in new: out = {'kind': 'tell_run', 'reply': 'Got it.', 'task': 'The trip is for two people', 'consequential': False, 'saved_task': '', 'values': [], 'remember': ['The trip is for two people']}
                elif 'companion pass' in new: out = {'kind': 'answer', 'reply': 'Noted.', 'task': '', 'consequential': False, 'saved_task': '', 'values': [], 'remember': ['Lisa has an Alaska Airlines companion pass']}
                elif 'seller' in new: out = task('Message the seller of the 2008 Prius on Facebook Marketplace to ask if it is still available', True)
                elif 'marketplace' in new: out = task('Search Facebook Marketplace for a 2008 Prius with leather seats', reply='I will look on Facebook Marketplace.')
                elif 'clean up' in new: out = task('Delete the old installers in Downloads')        # the model misses it; the words don't
                elif 'test page' in new: out = task('Check the test page', saved='learned-test')
                elif 'weekly report' in new: out = task('Send the weekly report', True, saved='learned-send')
                elif 'new trick' in new: out = task('Do the new trick', saved='learned-new')
                else: out = {'kind': 'answer', 'reply': 'Mock answer: ' + new.strip()[:60], 'task': '', 'consequential': False, 'saved_task': '', 'values': [], 'remember': []}
                return self.reply(200, {'model': body.get('model'), 'message': {'role': 'assistant', 'content': json.dumps(out)}, 'done': True, 'done_reason': 'stop'})
            return self.reply(404, {'error': 'not found'})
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
                    frm = {'id': uidn, 'is_bot': False, 'first_name': first, 'username': user}
                    chat = {'id': uidn, 'type': 'private', 'first_name': first}
                    if text.startswith('!cb:'):
                        ups.append({'update_id': uid, 'callback_query': {'id': f'cb{uid}', 'from': frm, 'data': text[4:],
                                    'message': {'message_id': 9000 + uid, 'date': int(time.time()), 'chat': chat, 'text': '(buttons)'}}})
                    else:
                        ups.append({'update_id': uid, 'message': {'message_id': uid, 'date': int(time.time()), 'text': text, 'chat': chat, 'from': frm}})
            return self.reply(200, {'ok': True, 'result': ups})
        if method == 'sendMessage':
            H.mid += 1; body['_message_id'] = H.mid
            log('sent.jsonl', body); return self.reply(200, {'ok': True, 'result': {'message_id': H.mid}})
        if method in ('editMessageReplyMarkup', 'answerCallbackQuery', 'sendChatAction'):
            log('edits.jsonl', {'method': method, **body}); return self.reply(200, {'ok': True, 'result': True})
        return self.reply(200, {'ok': True, 'result': True})
    do_GET = do_POST
port = int(sys.argv[1]) if len(sys.argv) > 1 else 18765
ThreadingHTTPServer(('127.0.0.1', port), H).serve_forever()
