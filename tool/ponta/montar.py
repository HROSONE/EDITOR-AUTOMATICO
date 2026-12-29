"""Usa o app como uma pessoa usaria, pelo que aparece na tela."""
import glob, html, json, os, re, subprocess, sys, time
d, part = sys.argv[1], 'montar'; app = 'com.example.editor_automatico'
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
def launch(): sh(f'am force-stop {app}'); sh(f'am start -W -n {app}/.MainActivity'); wait('.*Compartilhar app'); time.sleep(4)
def install(which):
    r = subprocess.run(['adb', 'install', '-r', f'{d}/{which}.apk'], capture_output=True, text=True); print(which, r.stdout, r.stderr)
    assert 'Success' in r.stdout, f'{which} não instalou'

def ok(m): print('OK:', m, flush=True)
def gallery(name):
    for _ in range(6):
        tap('Criar vídeo'); wait('Show roots', 60); end = time.time() + 15
        while time.time() < end:
            if find(name): return
            time.sleep(2)
        print('a lista do emulador abriu vazia, tentando de novo'); back(); time.sleep(8)
    fail(f'a galeria não mostrou {name}')
err = r'Não foi|Não conse|Falhou|Exception|parou'
def project(kind='project_state'):
    p = sh(f'ls -t /data/data/{app}/files/automatic_editor/*/{kind}.json').split('\n')[0].strip()
    return json.loads(sh(f"cat '{p}'"))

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
def export():
    tap('Salvar vídeo'); t = time.time(); time.sleep(2); photo('salvando'); wait('Vídeo pronto', 900, err); print(f'vídeo feito em {time.time()-t:.0f} s')
    time.sleep(3); photo('video-pronto')
    out = sh(f"ls -t /data/data/{app}/files/automatic_editor/*/pronto/*.mp4").split('\n')[0].strip(); print(out)
    adb('pull', out, f'{d}/{part}.mp4'); subprocess.run(['cp', f'{d}/{part}.mp4', f'{d}/telas/'])
    print(subprocess.run(['ffprobe', '-v', 'error', '-show_entries', 'stream=codec_name,width,height,r_frame_rate,nb_frames,duration', '-of', 'compact', f'{d}/{part}.mp4'], capture_output=True, text=True).stdout)
    return f'{d}/{part}.mp4'


def hold(p):
    r = find(p)
    if not r: fail(f'não achei para segurar: {p}')
    b = r[1]; x, y = (b[0]+b[2])//2, (b[1]+b[3])//2; sh(f'input swipe {x} {y} {x} {y} 1200'); time.sleep(1.5)

adb('root'); time.sleep(3); adb('wait-for-device')
sh('wm size 720x1560'); sh('wm density 280'); time.sleep(20)
for f in ('cena um', 'cena dois'): adb('push', f'{d}/{f}.mp4', '/sdcard/Movies/')
sh('content call --uri content://media --method scan_volume --arg external_primary'); time.sleep(8)
install('editor-automatico'); adb('logcat', '-c'); launch(); photo('00-inicio')
gallery('cena um.*'); hold('cena um.*'); tap('cena dois.*'); tap('(?i)(select|selecionar|open)$'); wait('Salvar vídeo', 60)
until(lambda: len(studio()['clips']) == 2, 240, 'os dois vídeos'); time.sleep(4); photo('01-barra'); print(shown())
ids = lambda p: [c['media'] for c in p['clips']]
whole = [length(c['keep']) for c in studio()['clips']]

# 1. Sem chave: a lista, desmarcando a legenda.
tap('Montar ou cortar'); wait('O que você quer fazer', 10); photo('02-tesoura'); tap('Montar tudo'); time.sleep(1); photo('03-lista'); print(shown())
wait('Enxergar o vídeo\\nToque para pôr', 10); tap('Legenda\\nSai'); photo('04-sem-legenda'); t = time.time(); tap('Montar meu vídeo'); time.sleep(1); photo('05-montando'); print(shown())
until(lambda: studio()['clips'][0].get('moves'), 240, 'montou sem chave'); p = studio(); print(f'montou em {time.time()-t:.0f} s'); photo('06-montado')
def look(p):
    for c in p['clips']: print(length(c['keep']), len(c['keep']), 'cortes', [(m['kind'], m['span']['startMs'], round(m['x'], 2), round(m['y'], 2)) for m in c.get('moves', [])], c.get('join'))
    print([(s['id'], media(p, s)['name'], s['startMs'], length(s['keep'])) for s in p['sounds']])
look(p)
assert all(length(c['keep']) < w - 1000 for c, w in zip(p['clips'], whole)), 'não cortou'
kinds = [m['kind'] for c in p['clips'] for m in c['moves']]; assert all(a != b for a, b in zip(kinds, kinds[1:])), kinds
assert p['clips'][0]['join'] and not p['captions'] and p['sounds'] and all(s['effect'] for s in p['sounds']); ok('montou sem chave: cortes, zoom, transição e efeitos')
assert os.path.getsize(f'{d}/gemini.txt') == 0, 'falou com o Gemini sem chave'
time.sleep(5); tap('Desfazer'); until(lambda: not studio()['clips'][0].get('moves') and not studio()['sounds'], 30, 'desfez'); assert [length(c['keep']) for c in studio()['clips']] == whole; ok('um toque desfaz tudo')

# 2. A engrenagem e a chave.
launch(); photo('07-inicio'); tap('Ajustes'); wait('Chave do Gemini', 10); photo('08-ajustes')
def key(text):
    box = None
    for t, b, e in nodes():
        if re.search('Cole a sua chave', t) or t.startswith('chave-'): box = b
    if not box:
        x = sh('cat /sdcard/ui.xml'); m = re.search(r'<node [^>]*class="android.widget.EditText"[^>]*bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', x); box = list(map(int, m.groups()))
    sh(f'input tap {box[0]+60} {(box[1]+box[3])//2}'); time.sleep(2); sh('input keyevent 123; ' + 'input keyevent 67; ' * 30); sh(f'input text {text}'); time.sleep(1)
    if 'mInputShown=true' in sh('dumpsys input_method'): back()
    tap('Salvar chave', scroll=True)
key('chave-errada'); wait('.*não aceitou a chave', 30); photo('09-chave-errada'); ok('avisa quando a chave está errada')
key('chave-de-teste-1234'); wait('.*Chave salva e funcionando', 30); photo('10-chave-salva'); print(shown()); ok('chave salva')
back(); wait('.*Compartilhar app', 30)
print(sh(f'ls -l /data/data/{app}/no_backup; ls -R /data/data/{app} | grep -i gemini'))
assert not any('chave-de-teste' in l and ' flutter ' in l for l in adb('logcat', '-d').splitlines()), 'a chave apareceu no registro'

# 3. Com a chave: avisa duas vezes, escuta e olha.
tap('Vídeo de .*|cena .*'); wait('Salvar vídeo', 60); time.sleep(4)
tap('Montar ou cortar'); tap('Montar tudo'); time.sleep(1); tap('Legenda\\nSai'); tap('Tirar frases repetidas'); wait('Enxergar o vídeo\\nO Gemini diz', 10); photo('11-lista-com-chave'); tap('Montar meu vídeo')
wait('Usar o Gemini para escutar', 20); photo('12-aviso-som'); tap('Usar o Gemini$'); wait('Usar o Gemini para enxergar', 20); photo('13-aviso-fotos'); t = time.time(); tap('Usar o Gemini$'); time.sleep(1); photo('14-montando')
until(lambda: studio()['clips'][0].get('moves') and studio()['captions'], 240, 'montou com a chave'); print(f'montou em {time.time()-t:.0f} s'); time.sleep(1); photo('15-montado'); print(shown()); p = studio(); look(p)
print(open(f'{d}/gemini.txt').read()); g = open(f'{d}/gemini.txt').read()
assert 'SOM audio/flac' in g and 'FOTOS' in g
assert sum(m['x'] < .4 for c in p['clips'] for m in c['moves']) > 0, 'o zoom não foi para onde o Gemini disse'
said = json.dumps(p['heard'], ensure_ascii=False); print(said[:400]); assert 'gato' in said and 'cachorro' in said
ok('com a chave: escutou, olhou e pôs o zoom no lugar'); time.sleep(5)

# 4. O keyframe e os dois painéis do fim da barra.
line = next(b for t, b, _ in nodes() if re.match(r'Vídeo 1$', t)); y = (line[1] + line[3]) // 2
sh(f'input tap {min(line[0]+60, 600)} {y}'); wait('Dividir$', 10); photo('16-video-tocado'); tap('Keyframe'); time.sleep(1); photo('17-keyframe')
until(lambda: any(c.get('points') for c in studio()['clips']), 20, 'o ponto ficou'); ok('keyframe marcado'); tap('Desfazer'); back(); time.sleep(1)
y = next((b[1] + b[3]) // 2 for t, b, _ in nodes() if t.startswith('Montar ou cortar'))
for _ in range(3): sh(f'input swipe 620 {y} 100 {y} 300')
time.sleep(1); photo('18-fim-da-barra'); tap('Zoom e giro'); time.sleep(1); photo('19-zoom'); print(shown()); tap('Pronto$|Fechar'); time.sleep(1)
tap('Transição'); time.sleep(1); photo('20-transicao'); print(shown()); tap('Pronto$|Fechar'); time.sleep(1)

# 5. Guardado, e o vídeo sai do tamanho certo.
p = studio(); launch(); tap('Vídeo de .*|cena .*'); wait('Salvar vídeo', 60); time.sleep(5); photo('21-reaberto')
assert json.dumps(studio()['clips']) == json.dumps(p['clips']); ok('reabriu igual')
tap('Tocar$'); time.sleep(3); photo('22-tocando'); wait('Tocar$', 90)
file = export(); total = sum(length(c['keep']) for c in p['clips']); got = seconds(file) * 1000; print(total, got); assert abs(got - total) < 150
for i, at in enumerate([.1, .3, .5, .7, .9]):
    subprocess.run(['ffmpeg', '-v', 'error', '-y', '-ss', f'{got*at/1000:.2f}', '-i', file, '-frames:v', '1', f'{d}/telas/montar-quadro{i}.png'])
raw = subprocess.run(['ffmpeg', '-v', 'error', '-i', file, '-vf', 'scale=90:160:flags=area', '-pix_fmt', 'gray', '-f', 'rawvideo', '-'], capture_output=True).stdout
dark = []
for n in range(len(raw) // 14400):
    f = raw[n*14400:(n+1)*14400]; side = lambda x: max(f[x::90])
    if max(side(30), side(45), side(60)) > 60 and min(side(0), side(89)) < 30: dark.append(n)
print('quadros:', len(raw) // 14400, 'com beirada preta:', dark[:40]); assert not dark, 'beirada preta no vídeo salvo'; ok('nenhuma beirada preta')
print('TUDO CERTO')
