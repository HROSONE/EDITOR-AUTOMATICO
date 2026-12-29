"""Responde como a documentação do Gemini, com palavras inventadas. Só para o teste."""
import base64, json, subprocess, sys, tempfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
KEY = 'chave-de-teste-1234'; log = open(sys.argv[1], 'a', buffering=1)
WORDS = ('o gato preto caiu da escada. depois um carro passou na rua. a menina riu bem alto. veio uma explosão enorme. '
         'todo mundo correu para casa. ninguém sabia o que fazer. o vento ficou forte. e a noite chegou devagar.').split()
OTHER = ('meu cachorro achou um osso. ele pulou o muro do vizinho. o dono ficou bravo demais. então chamaram a polícia. '
         'ninguém acreditou naquela história. o osso era de dinossauro. hoje está num museu. fim da aventura.').split()
heard = []
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def say(self, code, body):
        b = json.dumps(body).encode(); self.send_response(code); self.send_header('Content-Length', str(len(b))); self.end_headers(); self.wfile.write(b)
    def ok(self):
        if self.headers.get('x-goog-api-key') == KEY and KEY not in self.path: return True
        log.write('chave errada\n'); self.say(400, {'error': {'status': 'INVALID_ARGUMENT', 'details': [{'reason': 'API_KEY_INVALID'}]}})
    def do_GET(self):
        if self.ok(): log.write(f'GET {self.path}\n'); self.say(200, {'models': []})
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        if not self.ok(): return
        parts = body['contents'][0]['parts']; blobs = [p['inlineData'] for p in parts if 'inlineData' in p]
        if 'audioTranscriptionConfig' in body['generationConfig']:
            raw = base64.b64decode(blobs[0]['data'])
            with tempfile.NamedTemporaryFile() as f:
                f.write(raw); f.flush()
                sec = float(subprocess.run(['ffprobe', '-v', 'error', '-show_entries', 'stream=duration', '-of', 'csv=p=0', f.name], capture_output=True, text=True).stdout.split()[0])
            log.write(f"SOM {blobs[0]['mimeType']} {len(raw)} bytes {sec:.1f} s\n")
            heard.append(1); some = WORDS if len(heard) % 2 else OTHER; n = int(sec / .45); words = [{'word': some[i], 'startOffset': f'{i*.45:.3f}s', 'endOffset': f'{i*.45+.4:.3f}s'} for i in range(min(n, len(some)))]
            return self.say(200, {'candidates': [{'content': {'parts': [{'text': ' '.join(w['word'] for w in words), 'audioTranscription': {'words': words}}]}}]})
        asked = ' '.join(p.get('text', '') for p in parts)
        if 'O ESTILO DELA' in asked:
            mine = asked.split('"""')[1].strip(); log.write(f'ESTILO {mine} | FALA {asked.split(chr(34)*3)[3].strip()[:300]}\n')
            fast = 'rapidos' in mine
            plan = {'ritmo': 'rapido', 'tirar': [{'de': 1, 'ate': 6}], 'pausas': [], 'imagem': 'agitado', 'movimentos': ['zoomIn', 'zoomOut', 'punch'], 'destaques': [{'palavra': 12, 'movimento': 'punch'}], 'transicoes': ['flash']} if fast else \
                {'ritmo': 'semCortes', 'tirar': [], 'pausas': [], 'imagem': 'parado', 'movimentos': ['zoomIn'], 'destaques': [], 'transicoes': []}
            return self.say(200, {'candidates': [{'content': {'parts': [{'text': json.dumps(plan)}]}}]})
        log.write(f"FOTOS {len(blobs)} {sum(len(b['data']) for b in blobs)}\n")
        self.say(200, {'candidates': [{'content': {'parts': [{'text': json.dumps([{'foto': i + 1, 'box_2d': [150, 150, 350, 350]} for i in range(len(blobs))])}]}}]})
ThreadingHTTPServer(('0.0.0.0', 8123), H).serve_forever()
