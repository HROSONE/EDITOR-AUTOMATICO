"""Fala um texto com o espeak-ng e anota quando cada palavra começa de verdade.
Uso: fala.py <saida.wav> <saida.json> <texto>   (o wav sai no ritmo do espeak)"""
import ctypes, json, sys, wave

lib = ctypes.CDLL('libespeak-ng.so.1')


class Event(ctypes.Structure):
    _fields_ = [('type', ctypes.c_int), ('unique', ctypes.c_uint), ('text_position', ctypes.c_int),
                ('length', ctypes.c_int), ('audio_position', ctypes.c_int), ('sample', ctypes.c_int),
                ('user', ctypes.c_void_p), ('id', ctypes.c_byte * 8)]


wav, out, text = sys.argv[1:4]
audio, words, expected = bytearray(), [], text.split()


@ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_void_p, ctypes.c_int, ctypes.POINTER(Event))
def receive(data, count, events):
    if data and count > 0:
        audio.extend(ctypes.string_at(data, count * 2))
    i = 0
    while events[i].type != 0:
        event = events[i]
        if event.type == 1:
            start = event.text_position - 1
            word = text[start:].split()[0]
            # O espeak às vezes repete o aviso de uma palavra ao trocar de frase.
            if len(words) < len(expected) and word == expected[len(words)]:
                words.append({'palavra': word, 'ms': event.audio_position})
        i += 1
    return 0


rate = lib.espeak_Initialize(1, 0, None, 0)
lib.espeak_SetSynthCallback(receive)
assert lib.espeak_SetVoiceByName(b'pt-br') == 0
lib.espeak_SetParameter(1, 150, 0)
data = text.encode()
lib.espeak_Synth(data, ctypes.c_size_t(len(data) + 1), 0, 0, 0, 1, None, None)
lib.espeak_Synchronize()
assert len(words) == len(expected), words
with wave.open(wav, 'wb') as f:
    f.setnchannels(1); f.setsampwidth(2); f.setframerate(rate); f.writeframes(audio)
json.dump(words, open(out, 'w'), ensure_ascii=False)
print(len(words), 'palavras,', round(len(audio) / 2 / rate, 1), 's')
