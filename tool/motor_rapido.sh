#!/bin/bash
# Monta a cópia rápida do motor de transcrição (ver android_config/MainActivity.kt)
# e deixa em $1. Precisa do Android SDK com NDK e de `flutter pub get` já feito.
set -euo pipefail
out=$1
cd "$(dirname "$0")/.."
plugin=$(python3 - <<'PY'
import json
from urllib.parse import unquote, urlparse
for package in json.load(open('.dart_tool/package_config.json'))['packages']:
    if package['name'] == 'whisper_cpp_flutter_plus':
        print(unquote(urlparse(package['rootUri']).path))
PY
)
ndk=${ANDROID_NDK_HOME:-$(ls -d "$ANDROID_HOME"/ndk/* | sort -V | tail -1)}
build=$(mktemp -d)
cmake -S android_config/motor_rapido -B "$build" -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE="$ndk/build/cmake/android.toolchain.cmake" \
  -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=android-24 -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_SHARED_LIBS=OFF -DPLUGIN_ROOT="$plugin" -DGGML_CPU_ARM_ARCH=armv8.2-a+dotprod+fp16
cmake --build "$build" --target whisper_flutter
library=$(find "$build" -name libwhisper_rapido.so)
readelf=$(ls "$ndk"/toolchains/llvm/prebuilt/*/bin/llvm-readelf)
"$readelf" -d "$library" | grep -F 'soname: [libwhisper_flutter.so]'
# O motor inteiro tem que estar dentro dele; se dependesse do comum, não ganharia nada.
if "$readelf" -d "$library" | grep NEEDED | grep -E "whisper|ggml"; then exit 1; fi
mkdir -p "$out"
cp "$library" "$out/"
ls -l "$out"
