"""Narração de uns 60 s com vários erros: começa a frase, para, e fala de novo."""
import array, json, random, sys, wave
src, out = sys.argv[1:3]
errors = json.loads(sys.argv[3])   # palavra que abre a frase -> [até que palavra foi, ...]
w = wave.open(f'{src}.wav'); rate = w.getframerate(); s = array.array('h', w.readframes(w.getnframes()))
words = json.load(open(f'{src}.json')); names = [x['palavra'] for x in words]; random.seed(2)
hiss = lambda sec: array.array('h', [random.randint(-20, 20) for _ in range(int(sec * rate))])
at = lambda i: int(words[i]['ms'] * rate / 1000) if i < len(words) else len(s)
starts = [i for i in range(len(names)) if i == 0 or names[i - 1].endswith('.')] + [len(names)]
o = hiss(0.8); tries = []; truth = []
for a, b in zip(starts, starts[1:]):
    for size in errors.get(' '.join(names[a:a + 2]), []):
        begin = len(o); o.extend(s[at(a):at(a + size)]); tries.append([begin / rate, len(o) / rate]); o.extend(hiss(0.9))
    for i in range(a, b): truth.append({'palavra': names[i], 'ms': round((len(o) + at(i) - at(a)) * 1000 / rate)})
    o.extend(s[at(a):at(b)]); o.extend(hiss(0.7))
f = wave.open(out + '.wav', 'wb'); f.setnchannels(1); f.setsampwidth(2); f.setframerate(rate); f.writeframes(o.tobytes()); f.close()
json.dump({'erros': tries, 'palavras': truth}, open(out + '.json', 'w')); print(round(len(o) / rate, 1), 's; erros', tries)
