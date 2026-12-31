"""Usa o app como uma pessoa usaria, pelo que aparece na tela."""
import glob, html, json, os, re, subprocess, sys, time
d, part = sys.argv[1], 'voz'; app = 'com.example.editor_automatico'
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
def gallery():
    for _ in range(4):
        tap('Criar vídeo'); end = time.time() + 40
        while time.time() < end:
            if find(r'(Photo|Video|Media).*taken.*'): tap(r'(Photo|Video|Media).*taken.*'); return tap('Add.*', 20)
            time.sleep(1)
        print('a galeria não mostrou o vídeo', shown()); back(); time.sleep(5)
    fail('a galeria não mostrou o vídeo')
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



from xml.sax.saxutils import escape
adb('root'); time.sleep(3); adb('wait-for-device')
sh('wm size 720x1560'); sh('wm density 280'); time.sleep(20)
adb('push', f'{d}/cena um.mp4', '/sdcard/Movies/')
sh('content call --uri content://media --method scan_volume --arg external_primary'); time.sleep(8)
home = f'/data/data/{app}'
def state():
    return {p: sh(f"cat '{p}'") for p in sh(f'ls {home}/files/automatic_editor/*/studio.json').split()}
def write(text):
    """Escreve no rascunho, porque o teclado do adb não tem acento."""
    sh(f'am force-stop {app}'); path = f'{home}/shared_prefs/FlutterSharedPreferences.xml'
    xml = re.sub(r'\s*<string name="flutter.narrador">.*?</string>', '', sh(f'cat {path}'), flags=re.S)
    draft = json.dumps({'texto': text, 'voz': 'faber', 'jeito': 'normal', 'altura': 'grave'}, ensure_ascii=False)
    xml = xml.replace('</map>', f'<string name="flutter.narrador">{escape(draft)}</string>\n</map>'); assert 'narrador' in xml, xml
    open(f'{d}/p.xml', 'w').write(xml); adb('push', f'{d}/p.xml', '/data/local/tmp/p.xml'); sh(f'cat /data/local/tmp/p.xml > {path}')
def open_voice(): tap('Só áudio.*'); tap('Escrever e o app fala.*'); wait('Escrever narração', 15); time.sleep(2)

# 1. A versão publicada, com um projeto, recebe só a atualização pequena.
install('antigo'); adb('logcat', '-c'); launch()
gallery(); wait('Salvar vídeo', 60)
until(lambda: len(studio()['clips']) == 1, 240, 'o vídeo'); time.sleep(4); launch(); before = state(); assert len(before) == 1
if not find('Atualizar$'): time.sleep(6)
photo('01-aviso'); tap('Atualizar$'); wait('Reabrir agora', 120, 'instalador|Não foi'); tap('Reabrir agora'); time.sleep(6); launch()
assert state() == before, 'o projeto mudou'; ok('a atualização pequena entrou e o projeto ficou igual')

# 2. A tela nova, a voz baixada uma vez e a fala.
text = ('Você sabia que existe um lugar no fundo do mar onde ninguém conseguiu chegar? Em 1960, dois homens desceram 10.916 metros, '
        'dentro de uma bola de ferro. No meio do caminho, a janela rachou.\nmistério: Lá embaixo, no escuro, uma coisa se mexeu.')
tap('Só áudio.*'); wait('Escrever e o app fala.*', 10); photo('02-escolha'); back(); time.sleep(1); open_voice(); photo('03-vazio'); back()
write(text); launch(); open_voice(); photo('04-escrito'); print(shown())
tap('Baixar a voz e falar.*'); t = time.time(); time.sleep(.5); photo('05-baixando')
seen_speaking = False
while not find('Usar esta narração') and time.time() - t < 240:
    if not seen_speaking and find('Falando a frase.*'): seen_speaking = True; photo('06-falando')
    if find('Não (deu|consegui).*'): fail('a voz não saiu')
wait('Usar esta narração', 5); ok(f'baixou e falou em {time.time()-t:.0f} s'); time.sleep(1); photo('07-pronta')
print(sh(f'du -sk {home}/files/vozes/*; ls -l {home}/files/narracao'))
tap('Usar esta narração'); time.sleep(8); photo('08-projeto'); print(shown())
f = sh(f"ls -t {home}/app_flutter/audios/*.m4a").split('\n')[0].strip(); adb('pull', f, f'{d}/1-pela-tela-inicial.m4a'); got = seconds(f'{d}/1-pela-tela-inicial.m4a')
print('áudio', got); assert 12 < got < 40; ok('a narração escrita virou projeto de áudio')
assert len(state()) == 1 and list(state().values()) == list(before.values()); ok('o projeto de antes continua igual')

# 3. Sem internet, sem acento, medindo só a fala.
sh('svc wifi disable; svc data disable'); time.sleep(4)
write('Ele nao conseguia dormir. A insonia ja durava tres dias, e a casa inteira estava em silencio. Ninguem sabia explicar por que.')
launch(); open_voice(); tap('Muito grave$'); tap('Fazer a voz'); t = time.time()
while not find('Usar esta narração') and time.time() - t < 240: pass
print(f'aberta e falada em {time.time()-t:.1f} s'); photo('09-sem-internet'); ok('fala sem internet')
tap('Fazer a voz') if find('Fazer a voz') else None
f = sh(f"ls -t {home}/files/narracao/*.m4a").split('\n')[0].strip(); adb('pull', f, f'{d}/2-sem-internet.m4a'); print('áudio', seconds(f'{d}/2-sem-internet.m4a'))
tap('De quem são as vozes'); time.sleep(2); photo('09b-creditos'); tap('Ler as licenças completas'); wait('Licenças da voz', 10); time.sleep(1); photo('09c-licencas')
assert any('GPL-3.0' in t for t in shown()), shown(); ok('os créditos e as licenças abrem'); back(); back()
back(); sh('svc wifi enable; svc data enable'); time.sleep(6)

# 4. Dentro do projeto de vídeo.
write('Este é o fundo do mar. Aqui a luz do sol nunca chega.'); launch(); tap('(Vídeo de|cena) .*'); wait('Salvar vídeo', 60); time.sleep(4)
tap('Música ou voz'); wait('Escrever e o app fala.*', 10); photo('10-no-video'); tap('Escrever e o app fala.*'); time.sleep(2); tap('Fazer a voz'); wait('Usar esta narração', 120, 'Não (deu|consegui)')
tap('Usar esta narração'); until(lambda: len(studio()['sounds']) == 1, 60, 'a narração entrou'); time.sleep(5); photo('11-na-linha'); print(json.dumps(studio()['sounds'], ensure_ascii=False)[:600])
ok('entrou no vídeo como narração'); file = export(); loud = subprocess.run(['ffmpeg', '-hide_banner', '-i', file, '-t', '4', '-af', 'volumedetect', '-f', 'null', '-'], capture_output=True, text=True).stderr
print(re.search(r'mean_volume.*', loud)); assert float(re.search(r'mean_volume: (-?[\d.]+)', loud)[1]) > -35; ok('a voz está no vídeo pronto')
assert not re.search(r'FATAL', adb('logcat', '-d')); print('TUDO CERTO')
