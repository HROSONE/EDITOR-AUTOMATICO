"""Ajusta a pasta android/ que o `flutter create` acabou de gerar.

Uso: python3 tool/preparar_android.py <base>
A base é a impressão digital calculada por tool/base.sh.
"""
import os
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
if os.environ.get('CHAVE_ARQUIVO'):
    # A chave fixa do app: com ela, um instalador novo entra por cima do antigo.
    # Ela só existe no segredo do GitHub, nunca no repositório.
    replace(gradle, '    buildTypes {', '''    signingConfigs {
        create("fixa") {
            storeFile = file(System.getenv("CHAVE_ARQUIVO"))
            storePassword = System.getenv("CHAVE_SENHA")
            keyAlias = "editor"
            keyPassword = System.getenv("CHAVE_SENHA")
        }
    }

    buildTypes {''')
    replace(gradle, signing, 'signingConfig = signingConfigs.getByName("fixa")')
    signing = 'signingConfig = signingConfigs.getByName("fixa")'
replace(gradle, signing, signing + """
            isMinifyEnabled = false
            isShrinkResources = false""")

# O plugin do FFmpeg traz bibliotecas de todos os processadores. Fica só a do
# processador pedido em --target-platform: o instalador encolhe pela metade, e o
# Android não escolhe uma pasta sem o motor do app.
content = gradle.read_text()
assert content.count('\nflutter {') == 1
gradle.write_text(content.replace('\nflutter {', """
val pastas = mapOf("android-arm" to "armeabi-v7a", "android-arm64" to "arm64-v8a", "android-x64" to "x86_64")
val pedidas = (project.findProperty("target-platform") as String?)?.split(",")?.map { pastas[it] }
if (pedidas != null) {
    android.packaging.jniLibs.excludes +=
        listOf("armeabi-v7a", "arm64-v8a", "x86_64", "x86").filter { it !in pedidas }.map { "lib/$it/*.so" }
}

flutter {"""))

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
content = content.replace('    <application', '''    <uses-permission android:name="android.permission.RECORD_AUDIO" />
    <uses-feature android:name="android.hardware.microphone" android:required="false" />
    <application''', 1)
assert re.fullmatch(r'b[0-9a-f]{16}', base), base
assert content.count('</application>') == 1
content = content.replace('</application>',
    f'    <meta-data android:name="editor.base" android:value="{base}" />\n    </application>')
manifest.write_text(content)

activities = list(app.glob('src/main/kotlin/**/MainActivity.kt'))
assert len(activities) == 1, activities
assert 'package com.example.editor_automatico' in activities[0].read_text()
shutil.copy('android_config/MainActivity.kt', activities[0])
shutil.copy('android_config/VoiceRecorder.kt', activities[0].parent)
