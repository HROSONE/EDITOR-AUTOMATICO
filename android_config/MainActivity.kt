package com.example.editor_automatico

import android.Manifest
import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.util.Log
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterShellArgs
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest

class MainActivity : FlutterActivity() {
    private val recorder = VoiceRecorder()
    private var waiting: Pair<String, MethodChannel.Result>? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        loadFastTranscription()
        super.onCreate(savedInstanceState)
    }

    /** Abre o app com o código da última atualização baixada, se houver uma boa. */
    override fun getFlutterShellArgs(): FlutterShellArgs {
        val args = super.getFlutterShellArgs()
        if (!updateChecked) {
            updateChecked = true
            updateCode = try {
                findUpdate()
            } catch (error: Exception) {
                Log.w(TAG, "atualização ignorada", error)
                null
            }
        }
        updateCode?.let { args.add("--aot-shared-library-name=${it.path}") }
        return args
    }

    private fun findUpdate(): File? {
        val folder = File(filesDir, "atualizacao")
        val active = File(folder, "ativa")
        if (!active.exists()) return null
        val lines = active.readLines()
        val build = lines[0].toLong()
        val code = File(folder, "codigo-$build.so")

        val info = packageManager.getPackageInfo(packageName, PackageManager.GET_META_DATA)
        val installed = if (Build.VERSION.SDK_INT >= 28) info.longVersionCode
            else @Suppress("DEPRECATION") info.versionCode.toLong()
        val base = info.applicationInfo?.metaData?.getString("editor.base")

        // Um instalador novo ganha da atualização antiga, e o código só serve para
        // a mesma base em que foi montado.
        if (build <= installed || lines[1] != base || sha256(code) != lines[2]) {
            active.delete()
            code.delete()
            return null
        }

        // O app grava "confirmada" quando abre direito. Se ele cair três vezes
        // antes disso, a atualização é descartada e volta a versão do instalador.
        val confirmed = File(folder, "confirmada")
        if (!confirmed.exists() || confirmed.readText().trim() != "$build") {
            val counter = File(folder, "tentativas")
            val attempts = (if (counter.exists()) counter.readText().trim().toIntOrNull() ?: 0 else 0) + 1
            if (attempts > 3) {
                File(folder, "recusada").writeText("$build")
                active.delete()
                counter.delete()
                code.delete()
                Log.w(TAG, "atualização $build descartada: não abriu")
                return null
            }
            counter.writeText("$attempts")
        }
        Log.i(TAG, "usando a atualização $build")
        return code
    }

    private fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(1 shl 16)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    /**
     * Processadores mais novos fazem as contas da transcrição bem mais rápido com
     * instruções que os antigos não têm. Esta cópia do motor usa essas instruções
     * e se apresenta com o mesmo nome da comum, então, carregada antes, é ela que
     * o app usa. Se algo falhar aqui, fica valendo a comum.
     */
    private fun loadFastTranscription() {
        if (fastChecked) return
        fastChecked = true
        try {
            val features = File("/proc/cpuinfo").readLines()
                .filter { it.startsWith("Features") }
                .map { it.substringAfter(":").trim().split(" ").toSet() }
            if (features.isEmpty() || !features.all { "asimddp" in it && "asimdhp" in it }) return
            System.loadLibrary("whisper_rapido")
            Log.i(TAG, "transcrição rápida ligada")
        } catch (error: Throwable) {
            Log.w(TAG, "transcrição rápida indisponível", error)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "editor_automatico/aparelho")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "telaLigada" -> {
                        if (call.arguments == true) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        result.success(null)
                    }
                    "memoriaTotal" -> {
                        val memory = ActivityManager.MemoryInfo()
                        (getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager).getMemoryInfo(memory)
                        result.success(memory.totalMem)
                    }
                    "espacoLivre" -> result.success(filesDir.usableSpace)
                    "abrirPagina" -> result.success(openPage(call.arguments as? String))
                    "gravar" -> startRecording(call.arguments as String, result)
                    "pararGravacao" -> {
                        recorder.stop()
                        result.success(null)
                    }
                    "alturaDaVoz" -> result.success(recorder.level())
                    "abrirPermissoes" -> result.success(openPermissions())
                    "reiniciar" -> {
                        result.success(true)
                        window.decorView.postDelayed({ restart() }, 200)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /** Grava, pedindo antes o microfone se ele ainda não foi liberado. */
    private fun startRecording(path: String, result: MethodChannel.Result) {
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
            result.success(if (recorder.start(path)) "gravando" else "falhou")
            return
        }
        waiting?.second?.success("negada")
        waiting = Pair(path, result)
        requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), MICROPHONE)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != MICROPHONE) return
        val (path, result) = waiting ?: return
        waiting = null
        result.success(when {
            grantResults.firstOrNull() != PackageManager.PERMISSION_GRANTED -> "negada"
            recorder.start(path) -> "gravando"
            else -> "falhou"
        })
    }

    override fun onDestroy() {
        recorder.stop()
        super.onDestroy()
    }

    private fun openPermissions(): Boolean = try {
        startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null)))
        true
    } catch (error: Exception) {
        false
    }

    private fun openPage(address: String?): Boolean {
        val uri = Uri.parse(address ?: return false)
        if (uri.scheme != "https") return false
        return try {
            startActivity(Intent(Intent.ACTION_VIEW, uri))
            true
        } catch (error: Exception) {
            false
        }
    }

    private fun restart() {
        val launch = packageManager.getLaunchIntentForPackage(packageName) ?: return
        startActivity(Intent.makeRestartActivityTask(launch.component))
        Runtime.getRuntime().exit(0)
    }

    companion object {
        private const val TAG = "EditorAutomatico"
        private const val MICROPHONE = 7
        private var updateChecked = false
        private var updateCode: File? = null
        private var fastChecked = false
    }
}
