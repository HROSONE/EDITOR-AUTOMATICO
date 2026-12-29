"""Faz a pessoa errar: fala o começo de uma frase, para, e fala a frase inteira."""
import array, json, random, sys, wave
d = sys.argv[1]
w = wave.open(f'{d}/fala2.wav'); rate = w.getframerate(); s = array.array('h', w.readframes(w.getnframes()))
words = json.load(open(f'{d}/fala2.json')); names = [x['palavra'] for x in words]; random.seed(2)
hiss = lambda sec: array.array('h', [random.randint(-20, 20) for _ in range(int(sec * rate))])
at = lambda i: int(words[i]['ms'] * rate / 1000) if i < len(words) else len(s)
starts = [i for i in range(len(names)) if i == 0 or names[i - 1].endswith('.')] + [len(names)]
out = hiss(1.0); tries = []
for k, (a, b) in enumerate(zip(starts, starts[1:])):
    if names[a] == 'Ele':
        cut = next(i for i in range(a, b) if names[i].endswith(',')) + 1
        begin = len(out) / rate; out.extend(s[at(a):at(cut)]); out.extend(hiss(1.1)); tries.append([begin, len(out) / rate])
    out.extend(s[at(a):at(b)]); out.extend(hiss(1.0))
f = wave.open(f'{d}/com_erros.wav', 'wb'); f.setnchannels(1); f.setsampwidth(2); f.setframerate(rate); f.writeframes(out.tobytes()); f.close()
json.dump(tries, open(f'{d}/erros.json', 'w')); print(len(out) / rate, 's; erros em', tries)
