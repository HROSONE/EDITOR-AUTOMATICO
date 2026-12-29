"""Usa o app como uma pessoa usaria, pelo que aparece na tela."""
import html, json, re, subprocess, sys, time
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
            if find('Show roots') and find('No items'):
                print('recentes vazio, abrindo a lista de lugares')
                for place in ('Audio$', 'Downloads$'):
                    if touch('Show roots') and touch(place) and find(name): return tap(name)
            time.sleep(1)
        print('não achei, tentando de novo', shown()); back(); time.sleep(3)
    fail(f'{button} não abriu a escolha de arquivo')
def back(): sh('input keyevent 4'); time.sleep(2)
def launch(): sh(f'am force-stop {app}'); sh(f'am start -W -n {app}/.MainActivity'); wait('Seus projetos|Importar vídeo'); time.sleep(4)
def ok(m): print('OK:', m, flush=True)
adb('root'); time.sleep(3); adb('wait-for-device')
sh('wm size 720x1560'); sh('wm density 280'); time.sleep(20)
for f, t in [('narracao teste.m4a', '/sdcard/Download/'), ('video_teste.mp4', '/sdcard/Movies/'), ('narracao errada.m4a', '/sdcard/Download/'), ('video_errado.mp4', '/sdcard/Movies/')]: adb('push', f'{d}/{f}', t)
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
    tap('Analisar e editar'); t = time.time(); wait(r'\d+ legendas', 1200, err); ok(f'0.8.0 analisou o vídeo em {time.time()-t:.0f} s')
    before = [x for x in shown() if re.search(r'legendas$|cortes$|a menos$', x)]; print(before)
    old = project()

    # 2. Atualiza e abre o projeto antigo.
    print(adb('install', '-r', f'{d}/novo.apk')); launch()
    tap('video_teste.*'); tap('Gerar legendas automaticamente'); wait(r'\d+ legendas')
    after = [x for x in shown() if re.search(r'legendas$|cortes$|a menos$', x)]; assert before == after, (before, after); ok('projeto antigo abriu igual')
    tap('Aplicar cortes', scroll=True); wait('Vídeo final', 300, err); ok('o vídeo antigo gera o MP4 na versão nova')
    back(); back()

    # 3. Vídeo novo, do zero, na versão nova: tem que sair igual ao da 0.8.0.
    pick('Importar vídeo', 'video_teste.*'); tap('Gerar legendas automaticamente'); tap('Analisar e editar')
    wait(r'\d+ legendas', 1200, err); new = project()
    assert new['timeline'] == old['timeline'], (new['timeline'], old['timeline'])
    key = 'cues' if 'cues' in old else next(k for k in old if 'cue' in k.lower() or 'legend' in k.lower())
    texts = lambda p: [w.get('t') or w['text'] for c in p[key] for w in (c.get('words') or [c])]
    print('antes:', ' '.join(texts(old))); print('agora:', ' '.join(texts(new)))
    import difflib
    said = open(f'{d}/texto.txt').read() if __import__('os').path.exists(f'{d}/texto.txt') else 'Um homem segurou um espirro e rasgou a própria garganta. Ele tapou o nariz, fechou a boca e a pressão não teve para onde ir. Os médicos disseram que isso é raro, mas pode acontecer com qualquer pessoa. Ele sentiu um estalo no pescoço e a voz mudou na mesma hora.'
    clean = lambda ws: [re.sub(r'\W', '', w.lower()) for w in ws]
    right = lambda p: sum(m.size for m in difflib.SequenceMatcher(None, clean(said.split()), clean(texts(p)), False).get_matching_blocks())
    print('palavras certas: antes', right(old), 'agora', right(new), 'de', len(said.split()))
    assert right(new) >= right(old) * .8, 'o texto piorou'
    print(json.dumps(new[key][0], ensure_ascii=False))
    ok('vídeo do zero: cortes iguais e o texto não piorou')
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
    b = find('00:00$')[1]; sh(f'input tap {b[0]-56} {(b[1]+b[3])//2}'); pos = []
    for _ in range(25):
        time.sleep(1); pos = [x for x in shown() if re.fullmatch(r'\d\d:\d\d', x)]
        if pos and pos[0] != '00:00': break
    print(pos); assert pos and pos[0] != '00:00'; ok('toca no app')
    tap('Leve', scroll=True); tap('Transcrever', scroll=True); t = time.time(); wait('Copiar transcrição', 1200, err); ok(f'transcreveu em {time.time()-t:.0f} s')
    print(next(x for x in shown() if re.match(r'\d\d:\d\d,\d\d - ', x)))
    tap('Copiar transcrição'); wait('Transcrição copiada', 10); ok('copiou')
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
    back(); launch(); tap('narracao teste.*'); wait('Tinha .* e ficou com', 20); ok('reabriu a narração pronta')
    tap('Rápido', scroll=True); time.sleep(6); print(wait('Tinha .* e ficou com', 60, err)); ok('trocou o ritmo')
    tap('Compartilhar'); time.sleep(4); print(shown()[:8]); print(sh('dumpsys activity activities | grep -i -m2 resumed'))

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

def repete_audio():
    print(adb('install', '-r', f'{d}/velho.apk')); launch()
    pick('Subir narração', 'narracao errada.*'); before = wait('Tinha .* e ficou com', 120, err)
    print(adb('install', '-r', f'{d}/novo.apk')); launch(); tap('narracao errada.*')
    assert wait('Tinha .* e ficou com', 20) == before; ok(f'a narração salva na 0.8.0 abriu igual: {before}')
    first = project('narracao'); assert first.get('retakes') is None
    tap('Leve', scroll=True); scroll_top(); tap('Procurar repetições', scroll=True); t = time.time()
    end = time.time() + 900
    while project('narracao').get('retakes') is None:
        if time.time() > end: fail('não terminou')
        time.sleep(3)
    ok(f'procurou e transcreveu em {time.time()-t:.0f} s'); time.sleep(6)
    cut = conferir(project('narracao')); scroll_top(); print(seen('Tinha .* e ficou com')); print(seen('Tirei 1 frase')); print(seen('Cortada( na dúvida)?. Ficou'))
    tap('Ouvir', scroll=True); wait('Parar', 6); wait('Ouvir', 15); ok('ouviu só o trecho')
    tap('Manter$'); time.sleep(8); seen('Mantida. Depois vem'); n = project('narracao')
    kept = sum(r['endMs'] - r['startMs'] for r in n['timeline']['keepRanges']); assert kept > cut + 700, (kept, cut)
    mine = n['retakes'][0]['cues'][0]['text']; assert mine in [c['text'] for c in n['cues']]; ok('manter trouxe de volta o som e o texto')
    tap('Tirar$'); time.sleep(8); assert conferir(project('narracao')) == cut; ok('tirar de novo deu no mesmo')
    path = project('narracao')['finishedPath']; adb('pull', path, f'{d}/pronta.m4a')
    seconds = float(subprocess.run(['ffprobe', '-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', f'{d}/pronta.m4a'], capture_output=True, text=True).stdout)
    assert abs(seconds * 1000 - cut) < 80, (seconds, cut); ok(f'o áudio pronto tem {seconds} s, igual ao plano')
    scroll_top(); tap('Rápido', scroll=True); time.sleep(8); conferir(project('narracao')); ok('continua cortada em outro ritmo')
    launch(); tap('narracao errada.*'); seen('Tirei 1 frase'); ok('reabriu com a escolha')

def repete_video():
    print(adb('install', '-r', f'{d}/novo.apk')); launch()
    pick('Importar vídeo', 'video_errado.*'); tap('Gerar legendas automaticamente'); tap('Leve', scroll=True)
    scroll_top(); tap('Analisar e editar', scroll=True); t = time.time(); wait(r'\d+ legendas', 1200, err); ok(f'analisou em {time.time()-t:.0f} s')
    cut = conferir(project()); print(seen('Tirei 1 frase')); tap('Manter$', scroll=True); time.sleep(3); n = project()
    kept = sum(r['endMs'] - r['startMs'] for r in n['timeline']['keepRanges']); assert kept > cut + 700, (kept, cut)
    tap('Tirar$'); time.sleep(3); assert conferir(project()) == cut; ok('manter e tirar no vídeo')
    tap('Aplicar cortes', scroll=True); wait('Vídeo final', 300, err); ok('gerou o MP4')
    out = sh(f"ls -t /data/data/{app}/files/automatic_editor/*/*.mp4").split('\n')[0].strip(); print(out); adb('pull', out, f'{d}/pronto.mp4')
    seconds = float(subprocess.run(['ffprobe', '-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', f'{d}/pronto.mp4'], capture_output=True, text=True).stdout)
    print(seconds, cut); assert abs(seconds * 1000 - cut) < 200; ok('o vídeo pronto dura o que o plano diz')

globals()[part]()
print('TUDO CERTO')
