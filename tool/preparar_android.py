"""Ajusta a pasta android/ que o `flutter create` acabou de gerar.

Uso: python3 tool/preparar_android.py <base>
A base é a impressão digital calculada por tool/base.sh.
"""
import re
import shutil
import sys
from pathlib import Path

base = sys.argv[1]
app = Path('android/app')


def replace(path, old, new):
    content = path.read_text()
    assert content.count(old) == 1, f'{old!r} não encontrado uma vez em {path}'
    path.write_text(content.replace(old, new))


gradle = app / 'build.gradle.kts'
replace(gradle, 'compileSdk = flutter.compileSdkVersion', 'compileSdk = 36')
replace(gradle, 'minSdk = flutter.minSdkVersion', 'minSdk = 24')
# O plugin do FFmpeg é chamado pelo código nativo pelo nome da classe, que o
# encolhimento de código poderia trocar ou remover.
signing = 'signingConfig = signingConfigs.getByName("debug")'
replace(gradle, signing, signing + """
            isMinifyEnabled = false
            isShrinkResources = false""")

# Todos os plugins compilam com o mesmo SDK do app. Isto precisa ficar acima de
# evaluationDependsOn(":app"): depois de um projeto ser avaliado, o Gradle recusa
# afterEvaluate e a montagem inteira falha.
root = Path('android/build.gradle.kts')
content = root.read_text()
first = content.index('subprojects {')
block = """subprojects {
    afterEvaluate {
        val androidExtension = extensions.findByName("android")
        if (androidExtension != null) {
            val compileSdkMethod = androidExtension.javaClass.methods.firstOrNull {
                (it.name == "compileSdkVersion" || it.name == "setCompileSdkVersion") &&
                it.parameterCount == 1 &&
                it.parameterTypes[0] == Int::class.javaPrimitiveType
            }
            compileSdkMethod?.invoke(androidExtension, 36)
        }
    }
}

"""
root.write_text(content[:first] + block + content[first:])

manifest = app / 'src/main/AndroidManifest.xml'
content = manifest.read_text()
if 'android.permission.INTERNET' not in content:
    content = content.replace('    <application',
        '    <uses-permission android:name="android.permission.INTERNET" />\n    <application', 1)
assert re.fullmatch(r'b[0-9a-f]{16}', base), base
assert content.count('</application>') == 1
content = content.replace('</application>',
    f'    <meta-data android:name="editor.base" android:value="{base}" />\n    </application>')
manifest.write_text(content)

activities = list(app.glob('src/main/kotlin/**/MainActivity.kt'))
assert len(activities) == 1, activities
assert 'package com.example.editor_automatico' in activities[0].read_text()
shutil.copy('android_config/MainActivity.kt', activities[0])
