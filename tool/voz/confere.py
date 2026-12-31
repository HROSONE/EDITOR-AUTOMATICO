"""Confere os pacotes montados com o que o app espera (voice_catalog.dart) e põe
cada um numa pasta com o nome do endereço dele. O nome leva a impressão digital,
então um pacote publicado nunca é trocado por outro.

python3 tool/voz/confere.py nomes            mostra os nomes que o app pede
python3 tool/voz/confere.py <de> <para>      confere e copia
"""
import hashlib, re, shutil, sys
from pathlib import Path

lista = re.findall(r"VoiceFile\('([^']+)\.gz', (\d+), '([0-9a-f]{64})'\)", Path('lib/narrator/voice_catalog.dart').read_text())
assert len(lista) >= 3, lista
if sys.argv[1] == 'nomes':
    print('\n'.join(f'{nome}-{sha[:8]}.gz' for nome, _, sha in lista))
else:
    de, para = map(Path, sys.argv[1:])
    para.mkdir(parents=True, exist_ok=True)
    for nome, tamanho, sha in lista:
        dados = (de / f'{nome}.gz').read_bytes()
        visto = len(dados), hashlib.sha256(dados).hexdigest()
        if visto != (int(tamanho), sha):
            sys.exit(f'{nome}: o app espera {tamanho} {sha} e saiu {visto}')
        shutil.copy(de / f'{nome}.gz', para / f'{nome}-{sha[:8]}.gz')
        print('certo:', nome)
