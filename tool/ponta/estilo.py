"""O texto do estilo, com o Gemini de mentira que lê o texto e responde um plano diferente para cada um."""
import os
exec(open(os.path.join(os.path.dirname(__file__), 'seguir.py')).read().split("\nadb('root')")[0].replace('__file__', repr(__file__)))
part = 'estilo'
def field(p, text, at=0):
    sh('rm -f /sdcard/ui.xml; uiautomator dump /sdcard/ui.xml'); x = sh('cat /sdcard/ui.xml')
    boxes = re.findall(r'<node [^>]*class="android.widget.EditText"[^>]*bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', x); print('campos', boxes); b = list(map(int, boxes[at]))
    sh(f'input tap {b[0]+60} {(b[1]+b[3])//2}'); time.sleep(2); sh('input keyevent 123; ' + 'input keyevent 67; ' * 120); sh("input text '" + text.replace(' ', '%s') + "'"); time.sleep(1.5)
    photo(p); back() if 'mInputShown=true' in sh('dumpsys input_method') else None
adb('root'); time.sleep(3); adb('wait-for-device')
sh('wm size 720x1560'); sh('wm density 280'); time.sleep(20)
adb('push', f'{d}/cena um.mp4', '/sdcard/Movies/')
sh('content call --uri content://media --method scan_volume --arg external_primary'); time.sleep(8)
install('gemini'); adb('logcat', '-c'); launch(); gallery(); wait('Salvar vídeo', 60)
until(lambda: len(studio()['clips']) == 1, 240, 'o vídeo'); time.sleep(4); whole = clip()
def style(text, name):
    sh('input keyevent 3'); launch(); tap('Ajustes'); wait('Meu estilo de vídeo|Chave do Gemini', 10)
    if name == 'rapido': field('0-chave', 'chave-de-teste-1234'); tap('Salvar chave', scroll=True); wait('.*Chave salva e funcionando', 30)
    sh('input swipe 360 900 360 500 500'); time.sleep(1); photo(f'1-{name}-antes'); field(f'2-{name}', text, -1); back(); wait('.*Compartilhar app', 30)
    tap('Vídeo de .*|cena .*'); wait('Salvar vídeo', 60); time.sleep(4); tap('Montar ou cortar'); tap('Montar tudo'); time.sleep(1); photo(f'3-{name}-lista'); print(shown())
    assert not find('Seguir o meu estilo.*Toque para escrever.*'), 'o texto não entrou'; old = clip(); tap('Montar meu vídeo'); time.sleep(1.5)
    asked = set(); since = time.time()
    while name == 'rapido' and len(asked) < 3 and time.time() - since < 60:
        q = find('Usar o Gemini para .*')
        if not q or q[0] in asked: time.sleep(1); continue
        asked.add(q[0]); photo(f'4-{name}-{len(asked)}'); print(q[0]); tap('Usar o Gemini$'); time.sleep(1.5)
    print('avisos', asked)
    until(lambda: clip() != old and not find('Cancelar'), 240, 'montou'); time.sleep(3); photo(f'5-{name}-montado'); print(shown())
    p = studio(); c = p['clips'][0]; print(name, length(c['keep']), len(c['keep']), 'pedaços', [(m['kind'], m['span']['startMs']) for m in c.get('moves', [])]); return p
a = style('Meus videos sao rapidos e agitados. Tire a enrolacao.', 'rapido')
b = style('Meus videos sao calmos. Nao corte nada.', 'calmo')
print(open(f'{d}/gemini.txt').read())
ca, cb = a['clips'][0], b['clips'][0]
assert length(ca['keep']) < length(cb['keep']) - 1000, 'o estilo não mudou os cortes'
assert len(ca['moves']) > len(cb.get('moves', [])), 'o estilo não mudou os movimentos'; ok('cada estilo deu um vídeo diferente')
tap('Desfazer'); until(lambda: clip()['keep'] == ca['keep'], 30, 'desfez'); ok('um toque desfaz')
assert not any('chave-de-teste' in l and ' flutter ' in l for l in adb('logcat', '-d').splitlines()), 'a chave apareceu no registro'
assert not fatal(); print('TUDO CERTO')
