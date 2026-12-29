"""Usa o app como uma pessoa usaria, pelo que aparece na tela."""
import glob, html, json, os, re, subprocess, sys, time
d, part = sys.argv[1], 'troca'; app = 'com.example.editor_automatico'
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
    tap('Criar vídeo'); wait(r'(Photo|Video|Media).*taken.*', 60); tap(r'(Photo|Video|Media).*taken.*'); tap('Add.*', 20)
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
signer = sorted(glob.glob(os.environ['ANDROID_HOME'] + '/build-tools/*/apksigner'))[-1]
def cert(a): return re.search(r'SHA-256 digest: (\w+)', subprocess.run([signer, 'verify', '--print-certs', f'{d}/{a}.apk'], capture_output=True, text=True).stdout)[1]
print(cert('antigo'), cert('novo'), cert('novo2')); assert cert('novo') == cert('novo2') != cert('antigo'); ok('as assinaturas são as esperadas')
def state():
    p = sh(f'ls /data/data/{app}/files/automatic_editor/*/studio.json').split(); return [json.loads(sh(f"cat '{x}'")) for x in p]
# 1. No app de hoje, com o aviso da versão nova.
install('antigo'); adb('logcat', '-c'); launch(); print(wait('.*precisa do instalador completo.*', 40)); print(wait('.*Guardar os projetos.*', 5)); photo('1-aviso'); ok('o app de hoje avisa')
gallery(); wait('Salvar vídeo', 60)
until(lambda: len(studio()['clips']) == 1, 240, 'o vídeo'); time.sleep(4)
tap('Montar ou cortar'); tap('Apenas cortes'); until(lambda: len(studio()['clips'][0]['keep']) > 1, 60, 'cortou'); time.sleep(3)
# 2. Sem tirar o antigo, o novo não entra, e nada se perde.
launch(); before = state()
r = subprocess.run(['adb', 'install', '-r', f'{d}/novo.apk'], capture_output=True, text=True); print(r.stdout[-300:], r.stderr[-300:])
assert 'Success' not in r.stdout and 'UPDATE_INCOMPATIBLE' in r.stdout + r.stderr; launch(); assert state() == before; ok('por cima do antigo não entra, e o projeto fica')
# 3. Guarda, tira, põe o novo e traz de volta.
tap('Ajustes'); tap('Guardar agora', scroll=True); print(wait('.*projeto guardado em Downloads', 120, 'Não deu|Falta')); photo('2-guardado')
print(adb('uninstall', app)); assert 'projetos-editor' in sh('ls /sdcard/Download')
install('novo'); launch(); wait('Seu primeiro projeto', 20); assert not find('.*precisa do instalador completo.*'); photo('3-do-zero')
tap('Ajustes'); tap('Trazer de volta', scroll=True); wait('Show roots', 60); time.sleep(4)
if not find('projetos-editor.*'): tap('Show roots'); tap('Downloads$'); time.sleep(3)
tap('projetos-editor.*'); print(wait('.*projeto voltou', 120, 'Não deu|incompleto|não é de')); photo('4-voltou')
assert state() == before; ok('o projeto voltou igual')
back(); wait('.*Compartilhar app', 30); time.sleep(3); photo('5-inicio'); tap('Vídeo de .*|cena .*'); wait('Salvar vídeo', 60); time.sleep(5)
allow = r"While using the app|Only this time"
tap('Música ou voz'); tap('Gravar narração.*'); wait('Gravar$'); tap('Gravar$'); tap(allow, 20); wait('Gravando', 15); time.sleep(4); tap('Pronto$')
wait('Gravação pronta', 40, err); tap('Usar esta gravação'); until(lambda: len(studio()['sounds']) == 1, 60, 'a narração entrou'); time.sleep(4); photo('6-gravou'); ok('gravou dentro do projeto que voltou')
# 4. A versão seguinte, com a mesma assinatura, entra por cima sem perder nada.
launch(); before = state(); install('novo2'); launch(); assert state() == before
assert 'versionCode=3' in sh(f'dumpsys package {app}'); photo('7-por-cima'); ok('a versão seguinte entrou por cima com o projeto')
tap('Vídeo de .*|cena .*'); wait('Salvar vídeo', 60); time.sleep(5); export()
assert not re.search(r'FATAL', adb('logcat', '-d')); print('TUDO CERTO')
