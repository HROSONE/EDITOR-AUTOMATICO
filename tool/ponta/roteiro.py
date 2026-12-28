"""Usa o app como uma pessoa usaria, pelo que aparece na tela."""
import base64, html, json, re, subprocess, sys, time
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
def shown(): return [t for t, _, _ in nodes() if t]
def find(p):
    for t, b, e in nodes():
        if e and re.match(p, t, re.S): return t, b
def fail(m):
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
    for _ in range(4):
        tap(button); end = time.time() + 15
        while time.time() < end:
            if find(name): return tap(name)
            if find('Show roots') and find('No items'):
                print('recentes vazio, abrindo a lista de lugares'); tap('Show roots'); print(shown())
                tap('Audio$'); time.sleep(2); print('em Áudio:', shown())
                tap('Show roots'); tap('Downloads$'); return tap(name)
            time.sleep(1)
    fail(f'{button} não abriu a escolha de arquivo')
def foto(name):
    raw = subprocess.run(['adb', 'exec-out', 'screencap', '-p'], capture_output=True).stdout
    jpg = subprocess.run(['ffmpeg', '-v', 'error', '-i', '-', '-vf', 'scale=400:-1', '-q:v', '6', '-f', 'mjpeg', '-'], input=raw, capture_output=True).stdout
    print(f'FOTO {name}', base64.b64encode(jpg).decode(), flush=True)
def back(): sh('input keyevent 4'); time.sleep(2)
def launch(): sh(f'am force-stop {app}'); sh(f'am start -W -n {app}/.MainActivity'); wait('Seus projetos|Importar vídeo'); time.sleep(4)
def ok(m): print('OK:', m, flush=True)
adb('root'); time.sleep(3); adb('wait-for-device')
sh('wm size 720x1560'); sh('wm density 280'); time.sleep(20)
for f, t in [('narracao teste.m4a', '/sdcard/Download/'), ('video_teste.mp4', '/sdcard/Movies/')]: adb('push', f'{d}/{f}', t)
sh('content call --uri content://media --method scan_volume --arg external_primary')
err = r'Não foi|Não conse|Falhou|Exception|parou'

for _ in range(30):
    if '1 received' in sh('ping -c 1 -W 2 huggingface.co'): break
    time.sleep(2)
else: print('sem ping; sigo mesmo assim', sh('ping -c 1 huggingface.co 2>&1'))
def project(kind='project_state'):
    p = sh(f'ls -t /data/data/{app}/files/automatic_editor/*/{kind}.json').split('\n')[0].strip()
    return json.loads(sh(f"cat '{p}'"))

def video():
    # 1. Versão que está no celular dele: um projeto de vídeo analisado.
    print(adb('install', '-r', f'{d}/velho.apk')); launch()
    pick('Importar vídeo', 'video_teste.*'); tap('Gerar legendas automaticamente'); tap('Leve')
    tap('Analisar e editar'); t = time.time(); wait(r'\d+ legendas', 1200, err); ok(f'0.6.0 analisou o vídeo em {time.time()-t:.0f} s')
    before = [x for x in shown() if re.search(r'legendas$|cortes$|a menos$', x)]; print(before)
    old = project()

    # 2. Atualiza e abre o projeto antigo.
    print(adb('install', '-r', f'{d}/novo.apk')); launch()
    tap('video_teste.*'); tap('Gerar legendas automaticamente'); wait(r'\d+ legendas')
    after = [x for x in shown() if re.search(r'legendas$|cortes$|a menos$', x)]; assert before == after, (before, after); ok('projeto antigo abriu igual')
    tap('Aplicar cortes', scroll=True); wait('Vídeo final', 300, err); ok('o vídeo antigo gera o MP4 na versão nova')
    back(); back()

    # 3. Vídeo novo, do zero, na versão nova: tem que sair igual ao da 0.6.0.
    pick('Importar vídeo', 'video_teste.*'); tap('Gerar legendas automaticamente'); tap('Analisar e editar')
    wait(r'\d+ legendas', 1200, err); new = project()
    assert new['timeline'] == old['timeline'], (new['timeline'], old['timeline'])
    key = 'cues' if 'cues' in old else next(k for k in old if 'cue' in k.lower() or 'legend' in k.lower())
    assert new[key] == old[key]; ok('vídeo do zero: cortes e legendas iguais aos da 0.6.0')
    back(); back()

def narracao():
    print(adb('install', '-r', f'{d}/novo.apk')); launch()
    tap('Subir narração'); wait('Recent|Large|.*items', 30); back(); wait('Não achou o áudio', 8); ok('avisa onde achar o áudio')
    time.sleep(9)
    # 4. A narração.
    pick('Subir narração', 'narracao teste.*'); t = time.time()
    line = wait('Tinha .* e ficou com', 120, err); ok(f'{line} ({time.time()-t:.0f} s)')
    tap('Salvar'); print(shown()); tap('(?i)(save|salvar)$', 30); wait('Narração salva', 20)
    files = sh("find /sdcard/ -name '*pronta*.m4a'").strip(); print(files); assert files
    adb('pull', files.split('\n')[0].strip(), f'{d}/salva.m4a')
    seconds = float(subprocess.run(['ffprobe', '-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', f'{d}/salva.m4a'], capture_output=True, text=True).stdout)
    n = project('narracao'); keep = [(r['startMs'], r['endMs']) for r in n['timeline']['keepRanges']]
    assert abs(seconds * 1000 - sum(b - a for a, b in keep)) < 60; ok(f'arquivo salvo toca {seconds} s, igual ao plano'); print(keep)
    foto('pronta'); b = find('Salvar')[1]; print([x for x in nodes() if x[1][1] < b[3]])
    time.sleep(4); sh(f'input tap 74 {b[1]-63}'); time.sleep(3); foto('tocando')
    print('hora na tela:', [x for x in shown() if re.search(r'\d\d:\d\d', x)])
    audio = sh('dumpsys audio'); live = [l.strip() for l in audio.splitlines() if 'AudioPlaybackConfiguration' in l and 'state:started' in l]
    print(live[:3]); assert live; ok('toca no app')
    tap('Leve', scroll=True); tap('Transcrever', scroll=True); t = time.time(); wait('Copiar transcrição', 1200, err); ok(f'transcreveu em {time.time()-t:.0f} s')
    print(next(x for x in shown() if re.match(r'\d\d:\d\d,\d\d - ', x)))
    tap('Copiar transcrição'); wait('Transcrição copiada', 10); ok('copiou'); foto('transcricao')
    tap('Por palavra'); text = next(x for x in shown() if re.match(r'\d\d:\d\d,\d\d  ', x))
    def out(ms):
        total = 0
        for a, b in keep:
            if ms <= a: return total
            if ms <= b: return total + ms - a
            total += b - a
        return total
    norm = lambda w: re.sub(r'\W', '', w.lower()); got = []
    for l in text.split('\n'):
        m = re.match(r'(\d+):(\d+),(\d+)  (.*)', l); got.append((norm(m[4]), (int(m[1]) * 60 + int(m[2])) * 1000 + int(m[3]) * 10))
    import difflib
    true = [(norm(w['palavra']), out(w['novo'])) for w in json.load(open(f'{d}/palavras.json'))]
    off = []
    for tag, a1, a2, b1, b2 in difflib.SequenceMatcher(None, [x[0] for x in got], [x[0] for x in true]).get_opcodes():
        if tag == 'equal': off += [got[a1 + i][1] - true[b1 + i][1] for i in range(a2 - a1)]
    off = sorted(off, key=abs); print(len(off), 'de', len(true), 'palavras certas; erro da hora: metade até', abs(off[len(off)//2]), 'ms, 90% até', abs(off[int(len(off)*.9)]), 'ms, pior', off[-1])
    print(text[:600]); back(); launch(); foto('inicio'); tap('narracao teste.*'); wait('Tinha .* e ficou com', 20); ok('reabriu a narração pronta')
    tap('Rápido', scroll=True); time.sleep(6); print(wait('Tinha .* e ficou com', 60, err)); ok('trocou o ritmo')
    tap('Compartilhar'); time.sleep(4); foto('compartilhar'); print(shown()[:12]); print(sh('dumpsys activity activities | grep -i -m2 resumed'))

globals()[part]()
print('TUDO CERTO')
