"""Monta os arquivos que os celulares baixam para se atualizar.

Uso: python3 tool/pacote_atualizacao.py <saída> <build> <versão> <base> <novidades> <página> <abi>=<apk>...
"""
import gzip
import hashlib
import json
import shutil
import sys
import zipfile
from pathlib import Path

NAMES = {'arm64-v8a': 'android_arm64', 'armeabi-v7a': 'android_arm', 'x86_64': 'android_x64'}

out, build, version, base, notes, page, *apks = sys.argv[1:]
out = Path(out)
out.mkdir(parents=True, exist_ok=True)
code = {}
for item in apks:
    abi, apk = item.split('=', 1)
    with zipfile.ZipFile(apk) as archive:
        abis = {name.split('/')[1] for name in archive.namelist() if name.startswith('lib/')}
        # Uma pasta de outro processador faria o Android instalar o app sem o motor certo.
        assert abis == {abi}, f'{apk}: {abis}'
        library = archive.read(f'lib/{abi}/libapp.so')
    packed = gzip.compress(library, 9, mtime=0)
    name = f'codigo-{abi}.so.gz'
    (out / name).write_bytes(packed)
    code[NAMES[abi]] = {
        'arquivo': name,
        'bytes': len(packed),
        'sha256': hashlib.sha256(packed).hexdigest(),
        'sha256Codigo': hashlib.sha256(library).hexdigest(),
    }
    print(f'{abi}: atualização de {len(packed) / 1e6:.1f} MB, instalador de {Path(apk).stat().st_size / 1e6:.1f} MB')
installer = Path(apks[0].split('=', 1)[1])
if installer.resolve().parent != out.resolve():
    shutil.copy(installer, out)
(out / 'atualizacao.json').write_text(json.dumps({
    'build': int(build), 'versao': version, 'base': base, 'novidades': notes, 'pagina': page, 'codigo': code,
    # Para o “Compartilhar app” baixar e conferir o instalador que ele manda.
    'instalador': {
        'arquivo': installer.name,
        'bytes': installer.stat().st_size,
        'sha256': hashlib.sha256(installer.read_bytes()).hexdigest(),
    },
}, ensure_ascii=False, indent=2))
