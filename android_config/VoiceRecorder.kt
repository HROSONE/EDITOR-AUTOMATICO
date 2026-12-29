package com.example.editor_automatico

import android.annotation.SuppressLint
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.util.Log
import java.io.BufferedOutputStream
import java.io.FileOutputStream
import kotlin.math.abs
import kotlin.math.max

/**
 * Grava a voz sem compactar, sempre no fim do arquivo: 44100 amostras por segundo,
 * 16 bits, um canal. Assim pausar é só parar, continuar é começar de novo, e o que
 * já foi falado não se perde se o app fechar no meio.
 */
class VoiceRecorder {
    @Volatile private var running = false
    @Volatile private var peak = 0
    private var worker: Thread? = null

    /** Só pode ser chamado com a permissão do microfone. */
    @SuppressLint("MissingPermission")
    fun start(path: String): Boolean {
        stop()
        val smallest = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        if (smallest <= 0) return false
        val microphone = try {
            AudioRecord(MediaRecorder.AudioSource.MIC, RATE, AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT, max(smallest * 4, RATE))
        } catch (error: Exception) {
            Log.w(TAG, "microfone indisponível", error)
            return false
        }
        val output = try {
            check(microphone.state == AudioRecord.STATE_INITIALIZED)
            microphone.startRecording()
            check(microphone.recordingState == AudioRecord.RECORDSTATE_RECORDING)
            BufferedOutputStream(FileOutputStream(path, true), 1 shl 15)
        } catch (error: Exception) {
            Log.w(TAG, "o microfone não abriu", error)
            microphone.release()
            return false
        }
        running = true
        worker = Thread({ record(microphone, output) }, "gravacao").apply { start() }
        return true
    }

    private fun record(microphone: AudioRecord, output: BufferedOutputStream) {
        val samples = ShortArray(RATE / 20)
        val bytes = ByteArray(samples.size * 2)
        try {
            output.use {
                while (running) {
                    val count = microphone.read(samples, 0, samples.size)
                    if (count < 0) error("leitura do microfone: $count")
                    for (i in 0 until count) {
                        val value = samples[i].toInt()
                        peak = max(peak, abs(value))
                        bytes[i * 2] = value.toByte()
                        bytes[i * 2 + 1] = (value shr 8).toByte()
                    }
                    it.write(bytes, 0, count * 2)
                }
            }
        } catch (error: Exception) {
            Log.w(TAG, "a gravação parou", error)
        } finally {
            running = false
            try { microphone.stop() } catch (_: IllegalStateException) {}
            microphone.release()
        }
    }

    /** Volta depois de tudo escrito no arquivo. */
    fun stop() {
        running = false
        worker?.join(2000)
        worker = null
    }

    /** O som mais alto desde a última pergunta, de 0 a 32768, ou -1 se não está gravando. */
    fun level(): Int {
        if (!running) return -1
        val value = peak
        peak = 0
        return value
    }

    companion object {
        private const val TAG = "EditorAutomatico"
        private const val RATE = 44100
    }
}
