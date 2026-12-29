"""Usa o app como uma pessoa usaria, pelo que aparece na tela."""
import glob, html, json, os, re, subprocess, sys, time
d, part = sys.argv[1], 'galeria'; app = 'com.example.editor_automatico'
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
def back(): sh('input keyevent 4'); time.sleep(2)
def launch(): sh(f'am force-stop {app}'); sh(f'am start -W -n {app}/.MainActivity'); wait('.*Compartilhar app'); time.sleep(4)
def install(which):
    r = subprocess.run(['adb', 'install', '-r', f'{d}/{which}.apk'], capture_output=True, text=True); print(which, r.stdout, r.stderr)
    assert 'Success' in r.stdout, f'{which} não instalou'

def ok(m): print('OK:', m, flush=True)
def studio():
    p = sh(f'ls -t /data/data/{app}/files/automatic_editor/*/studio.json').split('\n')[0].strip()
    return json.loads(sh(f"cat '{p}'"))
def until(test, sec, what):
    end = time.time() + sec
    while time.time() < end:
        try:
            if test(): return
        except (json.JSONDecodeError, KeyError): pass
        time.sleep(2)
    fail(f'não aconteceu: {what}')
old = len(sys.argv) > 2 and sys.argv[2] == 'sem'
server = subprocess.Popen(['python3', '-m', 'http.server', '8000'], cwd=f'{d}/pacote', stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
adb('root'); time.sleep(3); adb('wait-for-device')
sh('wm size 720x1560'); sh('wm density 280'); time.sleep(15)
sh('mkdir -p /sdcard/DCIM/Camera')
for f in ('cena um.mp4', 'cena dois.mp4', 'foto.jpg'): adb('push', f'{d}/{f}', '/sdcard/DCIM/Camera/'); time.sleep(1.2)
sh('content call --uri content://media --method scan_volume --arg external_primary'); time.sleep(6)
install('1'); adb('logcat', '-c')
sh(f'am start -W -n {app}/.MainActivity'); tap('Atualizar$', 90); tap('Reabrir agora', 120)
end = time.time() + 40
while time.time() < end and 'usando a atualização 2' not in adb('logcat', '-d'): time.sleep(2)
if 'usando a atualização 2' not in adb('logcat', '-d'): fail('a versão 2 não entrou')
ok('a versão publicada virou esta pela atualização pequena'); time.sleep(6)
item = r'(Photo|Video|Media).*taken'
if old:
    tap('Criar vídeo'); wait('Show roots', 60); photo('1-sem-galeria'); ok('sem a galeria, abriu os arquivos'); print('TUDO CERTO'); server.kill(); sys.exit()
def items(): return [n for n in nodes() if re.match(item, n[0])]
def choose(count):
    until(lambda: len(items()) >= count, 60, 'a galeria'); 
    for t, b, _ in items()[:count]: sh(f'input tap {(b[0]+b[2])//2} {(b[1]+b[3])//2}'); print('escolhi:', t); time.sleep(1.5)
tap('Criar vídeo'); until(items, 60, 'a galeria abrir'); photo('1-galeria'); print(shown())
back(); wait('Não achou na galeria', 20); photo('2-desistiu'); tap('Abrir arquivos'); wait('Show roots', 60); photo('3-arquivos'); ok('o aviso leva aos arquivos'); back(); back()
if not find('Criar vídeo'): launch()
tap('Criar vídeo'); choose(3); photo('4-escolhidos'); print(shown()); tap('Add|Done|Select', 20)
until(lambda: len(studio()['clips']) == 3, 200, 'os três itens'); time.sleep(4); photo('5-linha-do-tempo')
s = studio(); print(json.dumps(s['media'])[:900]); assert sum(m['kind'] == 'photo' for m in s['media']) == 1
ok('dois vídeos e uma foto entraram de uma vez')
folder = sh(f'ls -td /data/data/{app}/files/automatic_editor/*/').split('\n')[0].strip()
sizes = sorted(int(x) for x in sh(f"stat -c %s {folder}midia/*").split() if x.isdigit()); real = [os.path.getsize(f'{d}/{f}') for f in ('cena um.mp4', 'cena dois.mp4')]
print(sizes, real); assert all(x in sizes for x in real), 'os vídeos mudaram de tamanho'; ok('os vídeos vieram inteiros, sem espremer')
for _ in range(3): sh('input swipe 650 1450 100 1450 400') if not find('Camada') else None
tap('Camada'); choose(1); photo('6-camada'); 
if find('Add|Done|Select'): tap('Add|Done|Select', 10)
until(lambda: len(studio()['layers']) == 1, 120, 'a camada'); time.sleep(3); photo('7-com-camada'); ok('a camada veio da galeria')
print(sh(f'ls -R /data/data/{app}/cache/file_picker')[:600])
crash = [l for l in adb('logcat', '-d').splitlines() if re.search(r'FATAL|Fatal signal', l)]; assert not crash, crash[:5]
print('TUDO CERTO'); server.kill()
