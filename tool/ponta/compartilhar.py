"""Usa o app como uma pessoa usaria, pelo que aparece na tela."""
import glob, html, json, os, re, subprocess, sys, time
d, part = sys.argv[1], 'compartilhar'; app = 'com.example.editor_automatico'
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
server = subprocess.Popen([sys.executable, '-m', 'http.server', '8000', '--directory', d], stdout=open('/tmp/servidor.log', 'w'), stderr=subprocess.STDOUT)
adb('root'); time.sleep(3); adb('wait-for-device')
sh('wm size 720x1560'); sh('wm density 280'); time.sleep(20)
install('editor-automatico'); adb('logcat', '-c')
def sharing(name):
    # a janela do Android de escolher para quem mandar
    for _ in range(40):
        if re.search('ChooserActivity|ResolverActivity', sh('dumpsys activity activities | grep -E "ResumedActivity|topResumed"')): break
        time.sleep(1)
    else: fail('o compartilhar do Android não abriu')
    time.sleep(3); photo(name); r = shown(); print(r); return ' '.join(r)
cache = f'/data/data/{app}/cache'
launch(); photo('0-inicio')
tap('Compartilhar app'); photo('1-opcoes')
tap('Mandar o link'); r = sharing('2-link')
assert 'editor-automatico.apk' in r, 'o link não apareceu'
ok('link'); back(); launch()
tap('Compartilhar app'); tap('Mandar o arquivo APK'); photo('3-baixando')
r = sharing('4-arquivo'); print(sh(f'ls -laR {cache}'))
assert 'editor-automatico-0.11.1.apk' in r, 'o nome do arquivo não apareceu'
size = os.path.getsize(f'{d}/editor-automatico.apk')
assert int(sh(f'stat -c %s {cache}/share_plus/editor-automatico-0.11.1.apk')) == size
ok('arquivo'); back(); launch()
tap('Compartilhar app'); tap('Mandar o arquivo APK'); sharing('5-de-novo')
log = open('/tmp/servidor.log').read(); print(log)
assert log.count('GET /editor-automatico.apk') == 1, 'baixou de novo'
ok('segunda vez sem baixar'); back(); launch()
v = json.load(open(f'{d}/atualizacao.json')); v['versao'] = '0.12.0'; json.dump(v, open(f'{d}/atualizacao.json', 'w'))
tap('Compartilhar app'); tap('Mandar o arquivo APK'); assert '0.12.0.apk' in sharing('6-versao-nova')
assert sh(f'ls {cache}/instalador').split() == ['editor-automatico-0.12.0.apk']
ok('versão nova no lugar da antiga')
server.kill(); print('TUDO CERTO')
