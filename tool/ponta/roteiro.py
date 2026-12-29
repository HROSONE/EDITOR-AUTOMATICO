"""Usa o app como uma pessoa usaria, pelo que aparece na tela."""
import glob, html, json, os, re, subprocess, sys, time
d, part = sys.argv[1:3]; app = 'com.example.editor_automatico'
def adb(*a, **k): return subprocess.run(['adb', *a], capture_output=True, text=True, errors='replace', **k).stdout
def sh(c): return adb('shell', c)
def nodes():
    sh('rm -f /sdcard/ui.xml; uiautomator dump /sdcard/ui.xml'); x = sh('cat /sdcard/ui.xml'); r = []
    for n in re.findall(r'<node [^>]*>', x):
        g = lambda k: html.unescape((re.search(k + r'="([^"]*)"', n) or [0, ''])[1])
        b = list(map(int, re.findall(r'\d+', g('bounds'))))
        r.append((g('text') or g('content-desc'), b, g('enabled') == 'true'))
    return r
_nodes = nodes
def nodes():
    r = _nodes()
    if any("isn't responding" in t for t, _, _ in r):
        for t, b, _ in r:
            if t == 'Wait': print('o Android travou, esperando'); sh(f'input tap {(b[0]+b[2])//2} {(b[1]+b[3])//2}'); time.sleep(5)
        r = _nodes()
    return r
def shown(): return [t for t, _, _ in nodes() if t]
def find(p):
    for t, b, e in nodes():
        if e and re.match(p, t, re.S): return t, b
def photo(name):
    png = subprocess.run(['adb', 'exec-out', 'screencap', '-p'], capture_output=True).stdout
    open(f'{d}/telas/{part}-{name}.png', 'wb').write(png)
def fail(m):
    photo('falha')
    print('FALHOU:', m); print('\n'.join(repr(t) for t in shown()))
    for _ in range(4): sh('input swipe 360 1200 30 300 300')
    time.sleep(2); print('-- mais abaixo --'); print('\n'.join(repr(t) for t in shown())); print(sh('ping -c 1 huggingface.co')[:300]); print(sh(f'ls -laR /data/data/{app}/files | tail -40'))
    print('\n'.join(l for l in adb('logcat', '-d').splitlines() if re.search(r' [EF] AndroidRuntime| flutter |FATAL|FilePicker|ANR in', l))[-6000:]); sys.exit(1)
def wait(p, sec=60, bad=None):
    end = time.time() + sec
    while time.time() < end:
        for t in shown():
            if re.match(p, t, re.S): return t
            if bad and re.search(bad, t): fail(t)
        time.sleep(1)
    fail(f'não apareceu: {p}')
def tap(p, sec=40, scroll=False):
    end = time.time() + sec
    while time.time() < end:
        r = find(p)
        if r and r[1][3] - r[1][1] > 8:
            b = r[1]; sh(f'input tap {(b[0]+b[2])//2} {(b[1]+b[3])//2}'); print('toquei:', r[0].split(chr(10))[0]); time.sleep(1.5); return
        if scroll: sh('input swipe 360 1200 30 700 400')
        time.sleep(1)
    fail(f'não achei para tocar: {p}')
def pick(button, name):
    # Um celular simulado lento às vezes perde o toque: tenta de novo se nada abriu.
    def touch(p, sec=15):
        end = time.time() + sec
        while time.time() < end:
            r = find(p)
            if r: b = r[1]; sh(f'input tap {(b[0]+b[2])//2} {(b[1]+b[3])//2}'); print('toquei:', p); time.sleep(2); return True
            time.sleep(1)
    for _ in range(5):
        tap(button, 90); end = time.time() + 25
        while time.time() < end:
            if find(name): return tap(name)
            if find('Show roots') and re.search('video', name) and time.time() > end - 17:
                if touch('Show roots') and touch('Recent$') and find(name): return tap(name)
            if find('Show roots') and find('No items'):
                print('recentes vazio, abrindo a lista de lugares')
                for place in ('Downloads$', 'Audio$'):
                    if touch('Show roots') and touch(place) and find(name): return tap(name)
            time.sleep(1)
        print('não achei, tentando de novo', shown()); back(); time.sleep(3)
    fail(f'{button} não abriu a escolha de arquivo')
def back(): sh('input keyevent 4'); time.sleep(2)
def launch(): sh(f'am force-stop {app}'); sh(f'am start -W -n {app}/.MainActivity'); wait('Seus projetos|Importar vídeo'); time.sleep(4)
def install(which):
    r = subprocess.run(['adb', 'install', '-r', f'{d}/{which}.apk'], capture_output=True, text=True); print(which, r.stdout, r.stderr)
    assert 'Success' in r.stdout, f'{which} não instalou'
def gallery(name):
    for _ in range(6):
        tap('Criar vídeo'); wait('Show roots', 60); end = time.time() + 15
        while time.time() < end:
            if find(name): return
            time.sleep(2)
        print('a lista do emulador abriu vazia, tentando de novo'); back(); time.sleep(8)
    fail(f'a galeria não mostrou {name}')
def ok(m): print('OK:', m, flush=True)
adb('root'); time.sleep(3); adb('wait-for-device')
sh('wm size 720x1560'); sh('wm density 280'); time.sleep(20)
for f, t in [('narracao teste.m4a', '/sdcard/Download/'), ('musica teste.m4a', '/sdcard/Download/'), ('video_teste.mp4', '/sdcard/Movies/'), ('video_errado.mp4', '/sdcard/Movies/'),
             ('camada.png', '/sdcard/Pictures/'), ('foto tres.jpg', '/sdcard/Pictures/'), ('cena dois.mp4', '/sdcard/Movies/'), ('cena um.mp4', '/sdcard/Movies/')]: adb('push', f'{d}/{f}', t)
sh('content call --uri content://media --method scan_volume --arg external_primary')
for _ in range(40):
    listed = sh('content query --uri content://media/external/file --projection _display_name')
    if all(x in listed for x in ('cena um.mp4', 'cena dois.mp4', 'camada.png', 'foto tres.jpg', 'narracao teste')): break
    time.sleep(3); sh('content call --uri content://media --method scan_volume --arg external_primary')
else: print('a galeria do emulador não listou tudo', listed)
err = r'Não foi|Não conse|Falhou|Exception|parou'

for _ in range(30):
    if '1 received' in sh('ping -c 1 -W 2 huggingface.co'): break
    time.sleep(2)
else: print('sem ping; sigo mesmo assim', sh('ping -c 1 huggingface.co 2>&1'))
def project(kind='project_state'):
    p = sh(f'ls -t /data/data/{app}/files/automatic_editor/*/{kind}.json').split('\n')[0].strip()
    return json.loads(sh(f"cat '{p}'"))

def conferir(n):
    tries = json.load(open(f'{d}/erros.json')); keep = [(r['startMs'], r['endMs']) for r in n['timeline']['keepRanges']]
    print('erros:', tries); print('repetições:', json.dumps(n['retakes'], ensure_ascii=False)); print('fica:', keep)
    print('ouviu:', ' | '.join(f"{c['startMs']} {c['text']}" for c in n['cues']))
    assert len(n['retakes']) == len(tries) == 1 and n['retakes'][0]['removed']
    a, b = [x * 1000 for x in tries[0]]
    assert not any(s < b - 200 and e > a + 100 for s, e in keep), 'sobrou da tentativa'
    text = ' '.join(c['text'] for c in n['cues']); print(text)
    assert len(re.findall(r'\bele (?:es)?t', text.lower())) == 1 and re.search(r'muito\W+(?:\w+\W+)?muito', text, re.I)
    return sum(e - s for s, e in keep)

def scroll_top():
    for _ in range(6): sh('input swipe 360 500 360 1300 200')
    time.sleep(1)

def seen(p, tries=14):
    for _ in range(tries):
        for t in shown():
            if re.search(p, t, re.S): return t
        sh('input swipe 360 1100 30 700 400'); time.sleep(1)
    fail(f'não achei na tela: {p}')


def seconds(path): return float(subprocess.run(['ffprobe', '-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', path], capture_output=True, text=True).stdout)
def studio(): return project('studio')
def until(test, sec, what):
    end = time.time() + sec
    while time.time() < end:
        try:
            if test(): return
        except (json.JSONDecodeError, KeyError): pass
        for t in shown():
            if re.search(err, t): fail(t)
        time.sleep(2)
    fail(f'não aconteceu: {what}')
def length(keep): return sum(r['endMs'] - r['startMs'] for r in keep)
def media(p, item): return next(m for m in p['media'] if m['id'] == item['media'])
def hold(p):
    r = find(p)
    if not r: fail(f'não achei para segurar: {p}')
    b = r[1]; x, y = (b[0]+b[2])//2, (b[1]+b[3])//2; sh(f'input swipe {x} {y} {x} {y} 1200'); time.sleep(1.5)
def panel_done(): tap('Pronto$'); time.sleep(1)
def loose():
    if find('Dividir$'): back()
def frame(path, at, w, h):
    r = subprocess.run(['ffmpeg', '-v', 'error', '-ss', f'{at:.3f}', '-i', path, '-frames:v', '1', '-vf', f'scale={w}:{h}', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-'], capture_output=True)
    assert len(r.stdout) == w * h * 3, r.stderr
    return r.stdout
def color(raw, w, x, y): i = (y * w + x) * 3; return tuple(raw[i:i+3])
def near(a, b, by=28): return all(abs(p - q) <= by for p, q in zip(a, b))
def export():
    tap('Salvar vídeo'); t = time.time(); time.sleep(2); photo('salvando'); wait('Vídeo pronto', 900, err); print(f'vídeo feito em {time.time()-t:.0f} s')
    time.sleep(3); photo('video-pronto')
    out = sh(f"ls -t /data/data/{app}/files/automatic_editor/*/pronto/*.mp4").split('\n')[0].strip(); print(out)
    adb('pull', out, f'{d}/{part}.mp4'); subprocess.run(['cp', f'{d}/{part}.mp4', f'{d}/telas/'])
    print(subprocess.run(['ffprobe', '-v', 'error', '-show_entries', 'stream=codec_name,width,height,r_frame_rate,nb_frames,duration', '-of', 'compact', f'{d}/{part}.mp4'], capture_output=True, text=True).stdout)
    return f'{d}/{part}.mp4'

def novo():
    install('novo'); launch(); photo('inicio')
    # Três coisas da galeria, na ordem tocada.
    gallery('cena um.*'); photo('galeria'); hold('cena um.*'); tap('cena dois.*'); tap('foto tres.*'); photo('galeria-marcada')
    tap('(?i)(select|selecionar|open)$'); wait('Salvar vídeo', 60)
    until(lambda: len(studio()['clips']) == 3, 240, 'três clipes'); p = studio()
    names = [media(p, c)['name'] for c in p['clips']]; print(names, [length(c['keep']) for c in p['clips']], [(m['width'], m['height']) for m in p['media']])
    assert (media(p, p['clips'][0])['width'] or 0) < media(p, p['clips'][0])['height'], 'o vídeo em pé entrou deitado'
    ok('três itens da galeria na linha do tempo'); time.sleep(5); photo('linha')
    assert names == ['cena um.mp4', 'cena dois.mp4', 'foto tres.jpg'], 'fora da ordem marcada'
    # Toca de verdade.
    clock = lambda: next((x for x in shown() if re.match(r'\d+:\d\d\s*/', x)), None); print(clock())
    tap('Tocar$'); time.sleep(4); photo('tocando'); tap('Pausar$', 10); now = clock(); print(now); assert now and not now.startswith('0:00'), now; ok('a prévia toca')
    # Andar com o dedo.
    line = next(b for t, b, _ in nodes() if t.startswith('Vídeo ')); y = (line[1] + line[3]) // 2
    sh(f'input swipe 200 {y} 700 {y} 300'); time.sleep(1); sh(f'input swipe 200 {y} 700 {y} 300'); time.sleep(2); back_to = clock(); print('voltou para', back_to)
    # A narração.
    tap('Música ou voz'); wait('Narração', 10); photo('musica-ou-voz'); tap('Narração')
    end = time.time() + 40
    while time.time() < end and not find('narracao teste.*'):
        if find('Unknown$'): tap('Unknown$')
        elif find('Show roots') and (find('No items') or find('Audio$')):
            tap('Show roots'); tap('Downloads$')
        time.sleep(2)
    tap('narracao teste.*'); until(lambda: len(studio()['sounds']) == 1, 60, 'a narração entrou')
    wait('Cortar narração', 60); time.sleep(6); photo('narracao'); raw = length(studio()['sounds'][0]['keep'])
    tap('Cortar narração'); until(lambda: len(studio()['sounds'][0]['keep']) > 1, 120, 'cortou'); wait('Pausas cortadas', 20)
    cut = length(studio()['sounds'][0]['keep']); print('narração', raw, '->', cut); assert cut < raw - 3000; photo('narracao-cortada'); ok('um toque cortou a narração')
    panel_done(); loose()
    # A legenda da narração.
    tap('Legenda$'); wait('O texto sai do que é falado na narração', 10); tap('Leve', scroll=True); sh('input swipe 30 1100 30 1500 300'); time.sleep(1)
    tap('Criar legenda', scroll=True); t = time.time(); time.sleep(5); photo('escutando'); wait('Jeito de aparecer', 1200, err); ok(f'legenda em {time.time()-t:.0f} s'); time.sleep(3); photo('legenda')
    p = studio(); print(json.dumps(p, ensure_ascii=False)[:3000]); panel_done()
    # Uma imagem por cima.
    tap('Camada$'); wait('Show roots', 40); time.sleep(3)
    if not find('camada.*'): tap('Show roots'); tap('Recent$'); time.sleep(3)
    tap('camada.*'); until(lambda: len(studio()['layers']) == 1, 60, 'a camada entrou'); time.sleep(3); photo('camada'); ok('camada por cima'); loose(); time.sleep(1); photo('tudo')
    p = studio(); total = max([sum(length(c['keep']) for c in p['clips'])] + [x['startMs'] + length(x['keep']) for x in p['sounds']]); file = export(); got = seconds(file) * 1000
    print('plano', total, 'pronto', got); assert abs(got - total) < 120; ok('o vídeo pronto tem o tamanho certo')
    edge = subprocess.run(['ffmpeg', '-v', 'error', '-ss', '1', '-i', file, '-frames:v', '1', '-vf', 'format=rgb24,crop=16:1:iw-16:500', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-'], capture_output=True).stdout
    print('borda direita no arquivo', [tuple(edge[i:i+3]) for i in range(0, 48, 3)]); assert len(edge) == 48 and all(edge[i] > edge[i+1] + 40 for i in range(0, 48, 3)), 'fio verde no arquivo'
    size = subprocess.run(['ffprobe', '-v', 'error', '-select_streams', 'v', '-show_entries', 'stream=width,height', '-of', 'csv=p=0', file], capture_output=True, text=True).stdout.strip().split(',')
    assert int(size[0]) < int(size[1]), size
    a = length(p['clips'][0]['keep']) / 1000; b = a + length(p['clips'][1]['keep']) / 1000; W, H = 180, 320; layer = p['layers'][0]
    lay = (layer['startMs'] / 1000, (layer['startMs'] + length(layer['keep'])) / 1000); print('camada', layer)
    src = frame(f'{d}/cena um.mp4', .5, W, H); one = frame(file, a - .5, W, H)
    print('topo e base', color(src, W, 20, 20), color(one, W, 20, 20), color(src, W, 20, 300), color(one, W, 20, 300))
    assert near(color(src, W, 20, 20), color(one, W, 20, 20)) and near(color(src, W, 20, 300), color(one, W, 20, 300))
    mid = (int(layer['x'] * W), int(layer['y'] * H)); at = (lay[0] + min(lay[1], total / 1000)) / 2
    inside = color(frame(file, at, W, H), W, *mid); print('camada na tela', inside); assert near(inside, (240, 192, 32)), 'a camada não está no vídeo'
    two = color(frame(file, a + 2.5, W, H), W, 20, 175 if not lay[0] < a + 2.5 < lay[1] else 135); three = frame(file, b + 1.5, W, H); print('cena 2', two, 'foto', color(three, W, 20, 70), color(three, W, 20, 250))
    assert near(two, (32, 128, 64), 34) and near(color(three, W, 20, 250), (32, 64, 160), 34); ok('as cenas, a foto e a camada estão nos lugares certos')
    back(); time.sleep(2); wait('Salvar vídeo', 20); back(); wait('Seus projetos', 20); time.sleep(3); photo('inicio-com-projeto')
    before = studio(); launch(); tap('Vídeo de .*'); wait('Salvar vídeo', 40); time.sleep(5); photo('reaberto'); assert studio() == before; ok('fechou, abriu e está igual')

def fala():
    """Um vídeo com a própria fala: pausas, frase repetida e legenda dele mesmo."""
    install('novo'); launch()
    gallery('video_errado.*'); tap('video_errado.*'); wait('Salvar vídeo', 60); until(lambda: len(studio()['clips']) == 1, 120, 'o vídeo entrou')
    tap('Legenda$'); wait('O texto sai do que é falado no vídeo', 10); tap('Leve', scroll=True); panel_done()
    raw = length(studio()['clips'][0]['keep'])
    tap('Corte automático'); wait('Pausas cortadas', 180, err); photo('cortado'); cut = length(studio()['clips'][0]['keep']); print(raw, '->', cut); assert cut < raw - 2000; ok('cortou as pausas do vídeo')
    tap('Tirar frases repetidas', scroll=True); t = time.time(); time.sleep(5); photo('escutando')
    until(lambda: any(h.get('retakes') is not None for h in studio()['heard'].values()), 1200, 'ouviu'); ok(f'ouviu em {time.time()-t:.0f} s'); time.sleep(4); photo('repetidas')
    p = studio(); keep = [(r['startMs'], r['endMs']) for r in p['clips'][0]['keep']]; [heard] = p['heard'].values(); print(json.dumps(heard, ensure_ascii=False)[:2500]); print(keep)
    [(a, b)] = [[x * 1000 for x in t] for t in json.load(open(f'{d}/erros.json'))]
    assert len(heard['retakes']) == 1 and heard['retakes'][0]['removed'] and not any(s < b - 200 and e > a + 100 for s, e in keep); ok('a frase repetida saiu do vídeo')
    seen('Tirei 1 frase'); tap('Manter$', scroll=True); time.sleep(3); assert length(studio()['clips'][0]['keep']) > sum(e - s for s, e in keep) + 700
    tap('Tirar$'); time.sleep(3); assert length(studio()['clips'][0]['keep']) == sum(e - s for s, e in keep); ok('manter e tirar')
    panel_done(); loose(); tap('Legenda$'); tap('Criar legenda', scroll=True); wait('Jeito de aparecer', 900, err); tap('Karaokê', scroll=True); time.sleep(3); photo('legenda'); panel_done()
    file = export(); got = seconds(file) * 1000; want = length(studio()['clips'][0]['keep']); print(got, want); assert abs(got - want) < 150; ok('o vídeo pronto dura o que o plano diz')

def antigo():
    """Quem atualiza da 0.10.0 encontra os projetos como deixou."""
    install('velho'); launch()
    pick('Subir narração', 'narracao teste.*'); before = wait('Tinha .* e ficou com', 120, err); back(); time.sleep(2)
    pick('Importar vídeo', 'video_teste.*'); tap('Gerar legendas automaticamente'); tap('Leve', scroll=True); scroll_top()
    tap('Analisar e editar', scroll=True); wait(r'\d+ legendas', 1200, err); old = project(); count = [x for x in shown() if re.search(r'legendas$|cortes$|a menos$', x)]; print(count)
    install('novo'); launch(); time.sleep(5); photo('inicio'); print(shown()); assert find('Criar vídeo'), 'não abriu a versão nova'
    tap('narracao teste'); assert wait('Tinha .* e ficou com', 20) == before; ok('a narração antiga abriu igual'); back(); time.sleep(2)
    tap('video_teste'); tap('Gerar legendas automaticamente'); wait(r'\d+ legendas'); assert [x for x in shown() if re.search(r'legendas$|cortes$|a menos$', x)] == count and project() == old; ok('o vídeo antigo abriu igual')
    tap('Aplicar cortes', scroll=True); time.sleep(20); seen('Vídeo final', 60); ok('o vídeo antigo fica pronto na versão nova')
    res = sh(f'find /data/data/{app}/files/automatic_editor -name "*.ass" | xargs grep PlayRes'); print(res)
    x, y = (int(re.search(f'PlayRes{k}: *(\\d+)', res)[1]) for k in 'XY'); assert x < y, 'a legenda saiu na medida de vídeo deitado'; ok('legenda na medida do vídeo em pé')
    print(adb('logcat', '-d', '-s', 'flutter')[-3000:]); photo('antigo-pronto'); back(); back(); time.sleep(2)
    launch(); pick('Só áudio', 'narracao teste.*'); wait('Tinha .* e ficou com', 120, err); ok('só áudio continua funcionando')

globals()[part]()
print('TUDO CERTO')
