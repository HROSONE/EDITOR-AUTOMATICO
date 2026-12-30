"""Velocidade e seguir o personagem, como uma pessoa faria."""
import math, os
exec(open(os.path.join(os.path.dirname(__file__), 'trazer.py')).read().split("\nadb('root')")[0])
part = 'seguir'
def fatal():
    log = adb('logcat', '-d').splitlines()
    for i, l in enumerate(log):
        if 'FATAL' in l: print('\n'.join(log[i:i+25]))
    return [l for l in log if 'FATAL' in l and any(app in x for x in log[log.index(l):log.index(l)+4])]
def red(raw, w, h):
    """O meio do que é bem vermelho e quanto da imagem ele ocupa."""
    y, v = raw[:w*h], raw[2*w*h:]; n = sx = sy = 0
    for i in range(w*h):
        if v[i] > 165: n += 1; sx += i % w; sy += i // w
    return (sx/n/w, sy/n/h, n/w/h) if n > w*h/800 else None
def screen():
    """Onde o vermelho aparece na parte do vídeo, em pontos da tela."""
    photo('tela'); raw = subprocess.run(['ffmpeg', '-v', 'error', '-i', f'{d}/telas/{part}-tela.png', '-vf', 'crop=720:720:0:160,scale=180:180,format=yuv444p', '-f', 'rawvideo', '-'], capture_output=True).stdout
    r = red(raw, 180, 180); return r and (round(r[0]*720), round(160 + r[1]*720))
def select():
    line = next(b for t, b, _ in nodes() if re.match(r'Vídeo 1$', t)); sh(f'input tap {min(line[0]+60, 600)} {(line[1]+line[3])//2}'); time.sleep(1.5)
def tool(name):
    for _ in range(6):
        r = find(name + '$')
        if r and r[1][0] < 640 and r[1][2] > 80: return tap(name + '$')
        y = next((b[1]+b[3])//2 for t, b, _ in nodes() if re.match('Corte automático|Velocidade|Dividir|Duplicar', t)); sh(f'input swipe 560 {y} 200 {y} 400'); time.sleep(1.5)
    fail(f'não achei a ferramenta {name}')
clip = lambda: studio()['clips'][0]

adb('root'); time.sleep(3); adb('wait-for-device')
sh('wm size 720x1560'); sh('wm density 280'); time.sleep(20)
adb('push', f'{d}/anda.mp4', '/sdcard/Movies/')
sh('content call --uri content://media --method scan_volume --arg external_primary'); time.sleep(8)
install('novo'); adb('logcat', '-c'); launch(); gallery(); wait('Salvar vídeo', 60)
until(lambda: len(studio()['clips']) == 1, 240, 'o vídeo'); time.sleep(5)
# 1. Velocidade.
select(); photo('1-tocado'); print(shown()); tool('Velocidade'); photo('2-velocidade'); tap('2x$'); until(lambda: clip().get('speed') == 2, 10, 'a velocidade'); time.sleep(1); photo('3-dobro'); print(shown())
tap('1,5x$'); until(lambda: clip().get('speed') == 1.5, 10, 'a velocidade'); ok('velocidade'); tap('Pronto$|Fechar')
# 2. Seguir: primeiro desistindo no meio.
if not find('Dividir$'): select()
tool('Seguir'); wait('Toque no vídeo, em cima.*', 10); photo('4-seguir'); spot = screen(); print('alvo na tela', spot); assert spot
sh(f'input tap {spot[0]} {spot[1]}'); wait('Seguir a partir daqui', 10); time.sleep(1); photo('5-marcado'); print(shown())
b = find('Seguir a partir daqui')[1]
sh(f'input tap {(b[0]+b[2])//2} {(b[1]+b[3])//2}; sleep 0.3; input tap 360 1352'); time.sleep(3); photo('7-cancelado'); print(shown())
if clip().get('follows'): print('ACABOU ANTES DE CANCELAR')
else: assert not any(re.match('Não consegui', t) for t in shown()); ok('cancelou sem deixar nada')
if not find('Seguir a partir daqui'):
    spot = screen(); print(spot); sh(f'input tap {spot[0]} {spot[1]}'); wait('Seguir a partir daqui', 10)
t = time.time(); tap('Seguir a partir daqui'); photo('6-procurando'); until(lambda: clip().get('follows'), 300, 'seguiu'); print(f'SEGUIU em {time.time()-t:.0f} s'); time.sleep(1); photo('8-seguindo'); print(shown())
f = clip()['follows'][0]; print(f['span'], f['zoom'], f.get('stop'), {k: str(v)[:80] for k, v in f.items()})
assert f.get('stop') == 'scene' and abs(f['span']['endMs'] - 18000) < 400, 'não parou na troca de cena'; ok('parou onde a cena muda')
tap('Ir até lá'); time.sleep(2); photo('9-ate-la'); tap('Pronto$|Fechar'); time.sleep(1); back() if find('Dividir$') else None
# 3. Com cortes por cima, tocando e salvando.
select(); tool('Corte automático'); until(lambda: len(clip()['keep']) > 1, 240, 'cortou'); time.sleep(2); p = clip(); print(len(p['keep']), 'pedaços', length(p['keep'])); photo('10-cortado')
print(shown()); tap('Pronto$|Fechar') if find('Pronto$|Fechar') else None
kept = studio(); launch(); tap('Vídeo de .*|anda.*'); wait('Salvar vídeo', 60); time.sleep(5); assert studio()['clips'] == kept['clips']; ok('reabriu igual'); photo('11-reaberto')
tap('Tocar$'); time.sleep(4); photo('12-tocando'); wait('Tocar$', 90)
file = export(); want = length(p['keep']) / 1.5; got = seconds(file) * 1000; print(want, got); assert abs(got - want) < 200
raw = subprocess.run(['ffmpeg', '-v', 'error', '-i', file, '-vf', 'scale=90:160:flags=area,format=yuv444p', '-f', 'rawvideo', '-'], capture_output=True).stdout
size = 90*160*3; far = []; dark = []; last = None; jump = 0; seen = 0
end = next((sum(r['endMs']-r['startMs'] for r in p['keep'][:i]) + max(0, min(18000, k['endMs'])-k['startMs']) for i, k in enumerate(p['keep']) if k['endMs'] >= 18000), length(p['keep'])) / 1.5
def sources(at):
    # As horas do arquivo que podem estar neste quadro: a certa e as de um quadro para cada lado.
    out = []
    for t in (at - 34, at, at + 34):
        left = max(0, t) * 1.5
        for k in p['keep']:
            long = k['endMs'] - k['startMs']
            if left < long: out.append((k['startMs'] + left)/1000); break
            left -= long
    return out
for n in range(len(raw)//size):
    q = raw[n*size:(n+1)*size]; at = n*1000/30
    if min(max(q[x:90*160:90]) for x in (0, 89)) < 40 or min(max(q[y*90:(y+1)*90]) for y in (0, 159)) < 40: dark.append(n)
    if at > end - 150: continue
    r = red(q, 90, 160); seen += bool(r)
    if not r: far.append((n, None)); continue
    # Perto da beirada ele não cabe no meio: vale o mais perto do meio que não mostra preto.
    best = lambda v: (v - min(max(v, 1/3), 2/3)) * 1.5 + .5
    wants = [(best((360 + 210*math.sin(s*1.1))/720), best((580 + 130*math.sin(s*.7))/1280)) for s in sources(at)]
    if at > 900 and min(max(abs(r[0]-x), abs(r[1]-y)) for x, y in wants) > .1: far.append((n, round(r[0], 2), round(r[1], 2), [round(x, 2) for x, _ in wants]))
print('quadros', len(raw)//size, 'com o alvo', seen, 'fora do meio', len(far), far[:20], 'beirada preta', dark[:20])
for i, at in enumerate([.05, .3, .6, .95]): subprocess.run(['ffmpeg', '-v', 'error', '-y', '-ss', f'{got*at/1000:.2f}', '-i', file, '-frames:v', '1', f'{d}/telas/seguir-quadro{i}.png'])
assert not dark, 'beirada preta'; assert not far, 'o alvo saiu do meio'; ok('no vídeo salvo o alvo fica onde deve em todos os quadros, sem beirada preta')
assert not fatal(); print('TUDO CERTO')
