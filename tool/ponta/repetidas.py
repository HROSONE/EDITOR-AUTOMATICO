"""Usa o app como uma pessoa usaria, pelo que aparece na tela."""
import glob, html, json, os, re, subprocess, sys, time
d, part = sys.argv[1], 'repetidas'; app = 'com.example.editor_automatico'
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


adb('root'); time.sleep(3); adb('wait-for-device')
sh('wm size 720x1560'); sh('wm density 280'); time.sleep(20)
adb('push', f'{d}/fala.mp4', '/sdcard/Movies/')
sh('content call --uri content://media --method scan_volume --arg external_primary'); time.sleep(8)
install('editor-automatico'); adb('logcat', '-c'); launch()
gallery('fala.*'); tap('fala.*'); wait('Salvar vídeo', 60)
until(lambda: len(studio()['clips']) == 1, 200, 'o vídeo entrou'); time.sleep(4)
# Quem escreve a legenda é o Grande; a busca tem que usar o Leve.
tap('Legenda$'); time.sleep(2); print(shown()); tap('Grande.*', scroll=True); photo('0-modelo'); tap('Pronto$'); time.sleep(1)
tap('Corte automático'); time.sleep(1); photo('1-painel'); tap('Tirar frases repetidas'); start = time.time(); time.sleep(3); photo('2-comecou'); print(shown()); tap('Pronto$')
last = ''
def bar():
    global last
    for t in shown():
        if re.search(r'Procurando frases repetidas|Escrevendo a legenda|Escutando a fala|Baixando', t) and t != last: last = t; print(f'{time.time()-start:.0f} s:', repr(t), flush=True)
    return last
end = time.time() + 900
while 'Escutando a fala, parte 2' not in bar():
    if time.time() > end: fail('não chegou na segunda parte')
    time.sleep(2)
photo('3-escutando'); print(shown())
# Continua editando: anda, divide e apaga o fim.
line = next(b for t, b, _ in nodes() if re.match(r'Vídeo \d+$', t)); y = (line[1] + line[3]) // 2
sh(f'input swipe 600 {y} 100 {y} 500'); time.sleep(2); sh(f'input tap 360 {y}'); time.sleep(2); photo('4-editando'); print(shown())
tap('Dividir'); until(lambda: len(studio()['clips']) == 2, 30, 'dividiu enquanto escuta'); ok('dividiu com a busca andando'); photo('5-dividido')
def heard(): return next(iter(studio()['heard'].values()))
end = time.time() + 1500
while not heard().get('retakes'):
    bar()
    if time.time() > end: fail('não achou as repetidas')
    time.sleep(3)
photo('6-pronto'); h = heard(); print(f'busca toda em {time.time()-start:.0f} s, com o download'); print('rascunho:', h.get('draft')); assert h.get('draft') is True
for r in h['retakes']: print('  tirou', r['startMs'], r['endMs'], ' '.join(c['text'] for c in r['cues']), '>>', r['again'])
p = studio(); print([length(c['keep']) for c in p['clips']]); assert len(p['clips']) == 2 and all(len(c['keep']) > 1 for c in p['clips']); ok('os dois pedaços foram cortados')
time.sleep(3); launch(); tap('Vídeo de .*'); wait('Salvar vídeo', 40); time.sleep(3); assert heard().get('draft') is True; ok('fechou e abriu igual')
tap('Legenda$'); time.sleep(1); tap('Criar legenda'); start = time.time(); tap('Pronto$')
end = time.time() + 2400
while heard().get('draft'):
    bar()
    if time.time() > end: fail('não escreveu a legenda')
    time.sleep(3)
time.sleep(2); photo('7-legenda'); h = heard(); print(f'legenda em {time.time()-start:.0f} s, com o download'); print(' '.join(c['text'] for c in h['cues'])); assert studio()['captions'] and len(h['retakes']) >= 3
print(sh(f'find /data/data/{app} -name "ggml*" | xargs ls -l')); print('TUDO CERTO')
