"""Usa o app como uma pessoa usaria, pelo que aparece na tela."""
import glob, html, json, os, re, subprocess, sys, time
d, part = sys.argv[1], 'gravar'; app = 'com.example.editor_automatico'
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
adb('push', f'{d}/cena um.mp4', '/sdcard/Movies/')
sh('content call --uri content://media --method scan_volume --arg external_primary'); time.sleep(8)
install('editor-automatico'); adb('logcat', '-c'); launch()
raw = f'/data/data/{app}/files/gravacao/voz.pcm'
def size(): return int(sh(f'stat -c %s {raw}').strip() or 0) if 'No such' not in sh(f'ls {raw} 2>&1') else 0
allow = r"While using the app|Only this time"
# Pela tela inicial, com a permissão negada primeiro.
tap('Criar áudio.*'); tap('Gravar agora.*'); wait('Gravar$'); photo('0-pronto'); tap('Gravar$')
wait(allow, 20); photo('1-permissao'); tap("Don.t allow"); wait('.*precisa do microfone.*', 15); photo('2-negada'); ok('negada avisa')
tap('Gravar$'); tap(allow, 20); wait('Gravando', 15); time.sleep(4); photo('3-gravando'); print(shown())
tap('Pausar$'); time.sleep(2); a = size(); time.sleep(3); assert a > 88200 and size() == a, a; ok(f'pausou com {a/88200:.1f} s'); photo('4-pausado')
tap('Continuar$'); time.sleep(4)
sh('input keyevent 3'); time.sleep(3); b = size(); time.sleep(3); assert b > a and size() == b, (a, b); ok('sair do app pausa')
launch(); tap('Criar áudio.*'); tap('Gravar agora.*'); wait('Achei uma gravação.*', 15); photo('5-voltou'); ok('fechou e a gravação ficou')
tap('Continuar$'); time.sleep(3); tap('Pronto$'); wait('Gravação pronta', 40, err); time.sleep(3); photo('6-ouvir'); c = size(); assert c > b
tap('Ouvir$'); time.sleep(2); tap('Usar esta gravação'); time.sleep(8); photo('7-projeto'); print(shown())
f = sh(f"find /data/data/{app} -path '*audios*' -name '*.m4a'").strip(); print(f); assert f; adb('pull', f, f'{d}/voz.m4a')
got = seconds(f'{d}/voz.m4a'); print(got, c / 88200); assert abs(got - c / 88200) < .2 and size() == 0; ok('virou projeto de áudio inteiro')
print(subprocess.run(['ffmpeg', '-hide_banner', '-i', f'{d}/voz.m4a', '-af', 'volumedetect', '-f', 'null', '-'], capture_output=True, text=True).stderr[-400:])
# Dentro do editor de vídeo.
launch(); gallery('cena um.*'); tap('cena um.*'); wait('Salvar vídeo', 60)
until(lambda: len(studio()['clips']) == 1, 240, 'o vídeo'); time.sleep(4)
tap('Música ou voz'); photo('8-escolha'); tap('Gravar narração.*'); wait('Gravar$'); tap('Gravar$'); wait('Gravando', 15); time.sleep(4); tap('Pronto$')
wait('Gravação pronta', 40, err); tap('Usar esta gravação'); until(lambda: len(studio()['sounds']) == 1, 60, 'a narração entrou'); time.sleep(4); photo('9-no-video'); assert size() == 0
ok('entrou no vídeo'); export()
assert not re.search(r'FATAL', adb('logcat', '-d')); print('TUDO CERTO')
