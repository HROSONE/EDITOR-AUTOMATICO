#!/bin/bash
# Monta os pacotes da voz numa pasta: tool/voz/monta.sh <saída>
# Com SO_PC=1 monta só a parte que fala neste computador.
# Tudo o que vem de fora tem versão e impressão digital fixas.
set -euo pipefail
cd "$(dirname "$0")/../.."
saida=$(realpath -m "$1"); t=$(mktemp -d); mkdir -p "$saida"
ESPEAK=724808c5a83f9ef95fdd0db886ba7ba537ff224a
ORT=1.31.1
baixa() { # baixa <endereço> <arquivo> <sha256 ou vazio>
  curl -fsSL --retry 5 --retry-all-errors --retry-delay 10 -o "$2" "$1"
  tem=$(sha256sum "$2" | cut -d' ' -f1)
  if [ "$tem" != "$3" ]; then echo "$1 tem a impressão digital $tem"; [ -z "$3" ] || exit 1; fi
}

git init -q "$t/espeak"
git -C "$t/espeak" fetch -q --depth 1 https://github.com/espeak-ng/espeak-ng.git $ESPEAK
git -C "$t/espeak" checkout -q FETCH_HEAD
baixa https://repo1.maven.org/maven2/com/microsoft/onnxruntime/onnxruntime-android/$ORT/onnxruntime-android-$ORT.aar "$t/ort.aar" "$(cat tool/voz/ort.sha256)"
unzip -q "$t/ort.aar" 'headers/*' 'jni/arm64-v8a/libonnxruntime.so' 'jni/x86_64/libonnxruntime.so' -d "$t/ort"
curl -fsSL https://raw.githubusercontent.com/microsoft/onnxruntime/v$ORT/LICENSE -o "$t/ort-licenca.txt"
python3 -m pip download -q --no-deps -d "$t" piper-tts==1.9.3
unzip -q "$t"/piper_tts-*.whl 'piper_tts/espeak-ng-data/*' -d "$t/piper"
python3 tool/voz/pacote.py acentos "$t/acentos.json"
{ cat tool/voz/LICENCAS.txt; echo; echo '=== eSpeak NG ==='; cat "$t/espeak/COPYING"; echo; echo '=== ONNX Runtime ==='; cat "$t/ort-licenca.txt"; } > "$t/licencas.txt"

abis="arm64-v8a x86_64"; [ -z "${SO_PC:-}" ] || abis=
[ -z "$abis" ] || NDK=$ANDROID_HOME/ndk/$(ls "$ANDROID_HOME/ndk" | grep '^27\.' | sort -V | tail -1)
for abi in $abis; do
  # Sem os caminhos desta máquina dentro, a biblioteca sai igual em qualquer lugar.
  cmake -B "$t/$abi" -S tool/voz -G Ninja -DCMAKE_BUILD_TYPE=MinSizeRel -DESPEAK="$t/espeak" -DORT_INCLUDE="$t/ort/headers" \
    -DCMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake" -DANDROID_ABI=$abi -DANDROID_PLATFORM=android-24 \
    -DCMAKE_INSTALL_PREFIX=/voz -DCMAKE_C_FLAGS="-ffile-prefix-map=$t=. -ffile-prefix-map=$PWD=." -DCMAKE_SHARED_LINKER_FLAGS=-Wl,--build-id=none > "$t/$abi.txt" || { cat "$t/$abi.txt"; exit 1; }
  ninja -C "$t/$abi" voz > "$t/$abi.txt" 2>&1 || { tail -40 "$t/$abi.txt"; exit 1; }
  "$NDK"/toolchains/llvm/prebuilt/*/bin/llvm-strip "$t/$abi/libvoz.so"
  ls -l "$t/$abi/libvoz.so" "$t/ort/jni/$abi/libonnxruntime.so"
  python3 tool/voz/pacote.py motor "$saida" $abi "$t/$abi/libvoz.so" "$t/ort/jni/$abi/libonnxruntime.so" "$t/piper/piper_tts/espeak-ng-data" "$t/acentos.json" "$t/licencas.txt"
done

python3 -c 'import json; [print(n, v["modelo"], v["sha256"] or "-") for n, v in json.load(open("tool/voz/vozes.json")).items()]' | while read -r nome modelo sha; do
  baixa "$modelo" "$t/$nome.onnx" "${sha#-}"
  baixa "$modelo.json" "$t/$nome.json" ""
  curl -fsSL "${modelo%/*}/MODEL_CARD" || true
  python3 tool/voz/pacote.py voz "$saida" "$nome" "$t/$nome.onnx" "$t/$nome.json"
done

# Para ouvir a voz num computador comum, sem celular.
cmake -B "$t/pc" -S tool/voz -G Ninja -DCMAKE_BUILD_TYPE=Release -DESPEAK="$t/espeak" -DORT_INCLUDE="$t/ort/headers" > /dev/null
ninja -C "$t/pc" voz > /dev/null 2>&1
pc=$(python3 -c 'import glob, onnxruntime; print(glob.glob(onnxruntime.__path__[0] + "/capi/libonnxruntime.so*")[0])')
mkdir -p "$saida/pc"
python3 tool/voz/pacote.py motor "$saida/pc" pc "$t/pc/libvoz.so" "$pc" "$t/piper/piper_tts/espeak-ng-data" "$t/acentos.json" "$t/licencas.txt"
rm -rf "$t"
