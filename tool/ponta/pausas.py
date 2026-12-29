import array, json, random, sys, wave
d = sys.argv[1]
w = wave.open(f'{d}/fala.wav'); rate = w.getframerate(); s = array.array('h', w.readframes(w.getnframes()))
words = json.load(open(f'{d}/fala.json')); out = array.array('h'); at = 0; random.seed(1)
hiss = lambda sec: array.array('h', [random.randint(-20, 20) for _ in range(int(sec * rate))])
for i, word in enumerate(words):
    if i == 0 or words[i - 1]['palavra'].endswith('.'):
        cut = int(word['ms'] * rate / 1000)
        out.extend(s[at:cut]); out.extend(hiss(1.5)); at = cut
    word['novo'] = word['ms'] + 1000 * (len(out) - at) / rate
out.extend(s[at:]); out.extend(hiss(1.5))
f = wave.open(f'{d}/com_pausas.wav', 'wb'); f.setnchannels(1); f.setsampwidth(2); f.setframerate(rate); f.writeframes(out.tobytes()); f.close()
json.dump(words, open(f'{d}/palavras.json', 'w'), ensure_ascii=False)
print(len(out) / rate, 's')
