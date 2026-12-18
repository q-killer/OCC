"""mock_ollama.py - a stand-in for Ollama on 127.0.0.1, for testing model choice on a PC with no graphics card.

  python mock_ollama.py PORT LOG        (run by gpu-fallback-test.ps1; nothing leaves this computer)

Lists a few installed models with their sizes, says every loaded model sits on the processor (/api/ps size_vram 0),
answers every chat with "done", and writes the model each chat asked for to LOG, one line each.
"""
import json, sys, http.server

TAGS = [{'name': 'gemma4:12b', 'size': 9_600_000_000}, {'name': 'qwen3-vl:8b', 'size': 6_100_000_000},
        {'name': 'gemma4:e4b', 'size': 9_600_000_000}, {'name': 'bonsai-2:4b', 'size': 2_600_000_000},
        {'name': 'lfm3:1.7b', 'size': 1_200_000_000}]
loaded = {'name': ''}


class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass

    def send(self, obj):
        b = json.dumps(obj).encode()
        self.send_response(200); self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(b))); self.end_headers(); self.wfile.write(b)

    def do_GET(self):
        if self.path.startswith('/api/ps'):
            return self.send({'models': [{'name': loaded['name'], 'model': loaded['name'], 'size': 9_600_000_000, 'size_vram': 0}] if loaded['name'] else []})
        self.send({'models': TAGS})

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get('Content-Length') or 0)) or b'{}')
        if self.path.startswith('/api/show'): return self.send({'capabilities': ['completion']})
        loaded['name'] = body.get('model', '')
        with open(sys.argv[2], 'a', encoding='utf-8') as f: f.write(loaded['name'] + '\n')
        dec = {'action': 'done', 'text': 'Nothing needed doing.', 'target': 0, 'path': '', 'task': '', 'params': [], 'choices': [],
               'enter': False, 'risk': 'none', 'thinking': 'a test'}
        self.send({'message': {'content': json.dumps(dec)}, 'done_reason': 'stop', 'eval_count': 40,
                   'eval_duration': 10_000_000_000, 'prompt_eval_count': 900})


http.server.ThreadingHTTPServer(('127.0.0.1', int(sys.argv[1])), H).serve_forever()
