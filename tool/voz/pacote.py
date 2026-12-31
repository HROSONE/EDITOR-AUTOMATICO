"""Monta os arquivos que o app baixa para falar (lib/narrator/voice_shelf.dart).

  python3 tool/voz/pacote.py motor <saída> <abi> <libvoz.so> <libonnxruntime.so> <espeak-ng-data> <acentos.json> <licenças>
  python3 tool/voz/pacote.py acentos <acentos.json>
  python3 tool/voz/pacote.py voz <saída> <nome> <modelo.onnx> <modelo.onnx.json>

O mesmo material dá sempre o mesmo arquivo, byte por byte: é o que deixa conferir
que o que foi publicado saiu daqui. Precisa de: pip install numpy onnx wordfreq
"""
import gzip
import hashlib
import json
import re
import struct
import sys
import unicodedata
from pathlib import Path

# Só o português: a pasta inteira do eSpeak NG tem 18 MB.
DICIONARIO = ['phontab', 'phonindex', 'phondata', 'intonations', 'pt_dict', 'lang/roa/pt-BR', 'lang/roa/pt']

# Existem com e sem acento ("ele pratica", "a prática"): só mudam quando o texto inteiro está sem acento.
DUVIDOSAS = ('pratica publica publico fabrica critica critico numero duvida influencia historia policia medico musica '
             'negocio transito termino inicio principio comercio exercicio anuncio odio copia maquina musico valido habito '
             'calculo titulo circulo sequencia referencia experiencia diferencia ate sera sao de').split()
A_MAIS = {'la': 'lá', 'ja': 'já', 'so': 'só', 'duvida': 'dúvida', 'africa': 'áfrica', 'australia': 'austrália', 'historia': 'história'}


def guarda(saida, nome, pecas):
    """Um gzip com a lista de [nome, tamanho] no começo e os arquivos em seguida."""
    lista = json.dumps([[n, len(b)] for n, b in pecas]).encode()
    pacote = gzip.compress(struct.pack('<I', len(lista)) + lista + b''.join(b for _, b in pecas), 9, mtime=0)
    Path(saida).mkdir(parents=True, exist_ok=True)
    (Path(saida) / nome).write_bytes(pacote)
    aberto = sum(len(b) for _, b in pecas)
    print(f"VoiceFile('{nome}', {len(pacote)}, '{hashlib.sha256(pacote).hexdigest()}')  # aberto: {aberto / 1e6:.1f} MB")


def motor(saida, abi, voz, ort, dados, acentos, licencas):
    pecas = [('libvoz.so', Path(voz).read_bytes()), ('libonnxruntime.so', Path(ort).read_bytes()),
             ('acentos.json', Path(acentos).read_bytes()), ('LICENCAS.txt', Path(licencas).read_bytes())]
    pecas += [(f'espeak-ng-data/{n}', (Path(dados) / n).read_bytes()) for n in DICIONARIO]
    guarda(saida, f'motor-{abi}.gz', pecas)


def leve(modelo):
    """Guarda os pesos com metade dos bits. Ao abrir, eles voltam ao tamanho normal."""
    import numpy as np
    import onnx
    from onnx import TensorProto, helper, numpy_helper
    m = onnx.load(modelo)
    g = m.graph
    pesos, abre = [], []
    for t in g.initializer:
        if t.data_type == TensorProto.FLOAT and int(np.prod(t.dims)) > 256:
            pesos.append(numpy_helper.from_array(numpy_helper.to_array(t).astype(np.float16), t.name + '_f16'))
            abre.append(helper.make_node('Cast', [t.name + '_f16'], [t.name], to=TensorProto.FLOAT, name='abre_' + t.name))
        else:
            pesos.append(t)
    nos = list(g.node)
    del g.initializer[:], g.node[:]
    g.initializer.extend(pesos)
    g.node.extend(abre + nos)
    onnx.checker.check_model(m)
    return m.SerializeToString(deterministic=True)


def voz(saida, nome, modelo, sobre):
    c = json.loads(Path(sobre).read_text(encoding='utf-8'))
    assert c['phoneme_type'] == 'espeak' and c['num_speakers'] == 1, 'esta voz pede outro caminho'
    ficha = {'taxa': c['audio']['sample_rate'], 'lingua': c['espeak']['voice'], 'sons': c['phoneme_id_map']}
    guarda(saida, f'voz-{nome}.gz', [('voz.json', json.dumps(ficha, ensure_ascii=False, sort_keys=True).encode()), ('voz.onnx', leve(modelo))])


def acentos(para):
    from wordfreq import top_n_list, word_frequency
    f = lambda w: word_frequency(w, 'pt')
    sem = lambda w: ''.join(c for c in unicodedata.normalize('NFD', w) if not unicodedata.combining(c))
    certas = {}
    for w in top_n_list('pt', 60000):
        k = sem(w)
        if re.fullmatch('[a-zà-ÿ]{3,}', w) and k != w and f(w) > 12 * f(k) and (k not in certas or f(w) > f(certas[k])):
            certas[k] = w
    duvidosas = {k: certas.pop(k) for k in DUVIDOSAS if k in certas} | A_MAIS
    for k in duvidosas:
        certas.pop(k, None)
    certas['africa'], certas['australia'] = 'áfrica', 'austrália'
    Path(para).write_text(json.dumps([certas, duvidosas], ensure_ascii=False, separators=(',', ':'), sort_keys=True), encoding='utf-8')
    print(f'{len(certas)} palavras certas, {len(duvidosas)} duvidosas')


{'motor': motor, 'acentos': acentos, 'voz': voz}[sys.argv[1]](*sys.argv[2:])
