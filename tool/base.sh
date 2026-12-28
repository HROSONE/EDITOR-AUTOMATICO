#!/bin/bash
# Impressão digital de tudo o que só muda com um instalador novo: a versão do
# Flutter ($1), os plugins, as fontes e a parte Android. Enquanto ela for igual,
# o app instalado consegue se atualizar baixando só o código.
set -euo pipefail
cd "$(dirname "$0")/.."
{
  echo "flutter $1"
  # Sem as dependências de teste, que não entram no app.
  python3 - <<'PY'
import re
text = open('pubspec.lock').read()
for name, body in re.findall(r'^  (\S+):\n((?:    .*\n)+)', text, re.M):
    if 'direct dev' not in body:
        print(name, re.findall(r'(?:sha256|version): "?([^"\n]+)', body))
PY
  find assets android_config tool/preparar_android.py tool/motor_rapido.sh -type f | LC_ALL=C sort | xargs sha256sum
} | sha256sum | cut -c1-16 | sed 's/^/b/'
