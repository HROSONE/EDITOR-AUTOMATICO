#!/bin/bash
# Num Android de verdade (emulador): instala a versão 1, atualiza para a 2 pelo
# botão do app e confere que uma atualização estragada não prende o app fechado.
# Uso: tool/testar_atualizacao.sh <apk da versão 1> <pasta do pacote da versão 2> <base>
set -uo pipefail
apk=$1 pack=$2 base=$3
app=com.example.editor_automatico
folder=/data/data/$app/files/atualizacao

fail() {
  echo "FALHOU: $*"
  adb logcat -d | grep -E "EditorAutomatico|flutter|AndroidRuntime|DEBUG" | tail -60
  adb shell ls -l $folder
  exit 1
}
launch() { adb shell am force-stop $app; adb shell am start -W -n $app/.MainActivity > /dev/null; }
confirmed() { adb shell cat $folder/confirmada 2> /dev/null | tr -d '\r\n'; }
wait_confirmed() {
  for _ in $(seq 30); do [ "$(confirmed)" = "$1" ] && return 0; sleep 2; done
  return 1
}
tap() { # toca no botão com este texto
  for _ in $(seq 25); do
    adb shell uiautomator dump /sdcard/ui.xml > /dev/null 2>&1
    adb pull -q /sdcard/ui.xml /tmp/ui.xml > /dev/null 2>&1
    point=$(python3 - "$1" <<'PY'
import re, sys
try:
    text = open('/tmp/ui.xml', encoding='utf-8').read()
except OSError:
    sys.exit()
for node in re.findall(r'<node [^>]*>', text):
    if f'content-desc="{sys.argv[1]}"' in node or f'text="{sys.argv[1]}"' in node:
        x1, y1, x2, y2 = map(int, re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', node).groups())
        print((x1 + x2) // 2, (y1 + y2) // 2)
        break
PY
)
    if [ -n "$point" ]; then adb shell input tap $point; echo "toquei em $1"; return 0; fi
    sleep 2
  done
  grep -o 'content-desc="[^"]*"' /tmp/ui.xml
  return 1
}

adb root > /dev/null; sleep 3; adb wait-for-device
(cd "$pack" && exec python3 -m http.server 8000 > /tmp/servidor.log 2>&1) &
server=$!
trap 'kill $server' EXIT

adb install -r "$apk" || fail "instalar"
adb logcat -c
launch
wait_confirmed 1 || fail "a versão 1 não abriu"
echo "ok: versão 1 abriu"
tap "Atualizar" || fail "o aviso de atualização não apareceu"
tap "Reabrir agora" || { cat /tmp/servidor.log; fail "a atualização não baixou"; }
wait_confirmed 2 || fail "a versão 2 não entrou em uso"
echo "ok: atualizou para a versão 2 e reabriu sozinho"
launch
sleep 6
adb logcat -d | grep -q "usando a atualização 2" || fail "a versão 2 não ficou"
[ "$(confirmed)" = 2 ] || fail "a versão 2 não continuou"

head -c 300000 /dev/urandom > /tmp/ruim.so
printf '3\n%s\n%s\n' "$base" "$(sha256sum /tmp/ruim.so | cut -d' ' -f1)" > /tmp/ativa
adb push -q /tmp/ruim.so $folder/codigo-3.so
adb push -q /tmp/ativa $folder/ativa
owner=$(adb shell stat -c %U:%G $folder | tr -d '\r')
adb shell "chown $owner $folder/*; restorecon -R $folder; rm -f $folder/tentativas"
for i in 1 2 3; do launch; sleep 4; echo "tentativa $i: $(adb shell cat $folder/tentativas | tr -d '\r')"; done
launch
wait_confirmed 1 || fail "não voltou para a versão do instalador"
[ "$(adb shell cat $folder/recusada | tr -d '\r\n')" = 3 ] || fail "a atualização ruim não foi descartada"
echo "ok: atualização estragada descartada, o app voltou sozinho"
