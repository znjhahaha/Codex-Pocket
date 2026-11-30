package dev.codexpocket.app.ui

import dev.codexpocket.app.ui.kit.*
import android.content.Context
import android.content.Intent
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import androidx.compose.runtime.*
import java.io.File
import java.util.Locale

/** Plays the recordings of the note that is open, one at a time. */
internal class StashPlayer {
    var path by mutableStateOf<String?>(null); private set
    var playing by mutableStateOf(false); private set
    var position by mutableIntStateOf(0); private set
    var duration by mutableIntStateOf(0); private set
    private var media: MediaPlayer? = null

    fun toggle(file: File) {
        val current = media
        if (current != null && path == file.path) {
            runCatching { if (playing) current.pause() else current.start() }.onSuccess { playing = !playing }.onFailure { release() }
            return
        }
        release()
        runCatching {
            MediaPlayer().apply {
                setDataSource(file.path); prepare()
                setOnCompletionListener { player -> playing = false; position = 0; runCatching { player.seekTo(0) } }
                start()
            }
        }.onSuccess { media = it; path = file.path; duration = it.duration.coerceAtLeast(0); position = 0; playing = true }
    }

    fun seek(fraction: Float) { media?.let { player -> runCatching { player.seekTo((duration * fraction.coerceIn(0f, 1f)).toInt()); position = player.currentPosition } } }

    fun tick() { media?.let { player -> if (playing) runCatching { position = player.currentPosition } } }

    fun release() { media?.let { player -> runCatching { player.release() } }; media = null; path = null; playing = false; position = 0; duration = 0 }
}

@Composable
internal fun rememberStashPlayer(): StashPlayer {
    val player = remember { StashPlayer() }
    DisposableEffect(player) { onDispose { player.release() } }
    LaunchedEffect(player.playing) { while (player.playing) { player.tick(); pocketPause(80) } }
    return player
}

/** How long a recording runs, read from the file itself; null when it cannot be read. */
internal fun stashAudioMillis(file: File): Long? {
    val reader = android.media.MediaMetadataRetriever()
    return try {
        reader.setDataSource(file.path)
        reader.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull()?.takeIf { it > 0 }
    } catch (_: Exception) { null } finally { runCatching { reader.release() } }
}

/** Records what is said into a small file of its own; the note takes it once it is kept. */
internal class StashRecorder(private val context: Context) {
    private var recorder: MediaRecorder? = null
    private var target: File? = null
    private var started = 0L

    val running get() = recorder != null
    val elapsed get() = if (recorder == null) 0L else SystemClock.elapsedRealtime() - started

    fun start(): Boolean {
        cancel()
        val file = File(context.cacheDir, "capture/voice-${System.currentTimeMillis()}.m4a").also { it.parentFile?.mkdirs() }
        @Suppress("DEPRECATION")
        val made = if (Build.VERSION.SDK_INT >= 31) MediaRecorder(context) else MediaRecorder()
        return try {
            made.setAudioSource(MediaRecorder.AudioSource.MIC)
            made.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            made.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            made.setAudioChannels(1); made.setAudioSamplingRate(44_100); made.setAudioEncodingBitRate(64_000)
            made.setOutputFile(file.path)
            made.prepare(); made.start()
            recorder = made; target = file; started = SystemClock.elapsedRealtime()
            true
        } catch (_: Exception) { runCatching { made.release() }; file.delete(); false }
    }

    /** How loud it is just now, 0 to 1. */
    fun level(): Float = runCatching { (recorder?.maxAmplitude ?: 0) / 32767f }.getOrDefault(0f)

    /** The recording and how long it is, or null when nothing worth keeping was recorded. */
    fun finish(): Pair<File, Long>? {
        val made = recorder ?: return null
        val length = elapsed
        recorder = null
        val stopped = runCatching { made.stop() }.isSuccess
        runCatching { made.release() }
        val file = target; target = null
        return if (stopped && file != null && file.length() > 0 && length >= 400) file to length else { file?.delete(); null }
    }

    fun cancel() {
        recorder?.let { made -> runCatching { made.stop() }; runCatching { made.release() } }
        recorder = null
        target?.delete(); target = null
    }
}

/**
 * Writes down what is said with the phone's own speech recognition, sentence after sentence, until it is stopped.
 * [onHeard] gets each sentence once it is settled, [onPartial] the words as they come, and [onEnded] why it stopped
 * by itself (null when it was simply quiet for a long while).
 */
internal class StashDictation(private val context: Context, private val onHeard: (String) -> Unit, private val onPartial: (String) -> Unit,
    private val onEnded: (String?) -> Unit) {
    private var recognizer: SpeechRecognizer? = null
    private var wanted = false
    private var quiet = 0
    private val main = Handler(Looper.getMainLooper())

    val running get() = wanted

    fun start(): Boolean {
        if (!available(context)) return false
        stop()
        return runCatching {
            recognizer = SpeechRecognizer.createSpeechRecognizer(context).apply { setRecognitionListener(listener) }
            wanted = true; quiet = 0
            listen()
        }.isSuccess
    }

    fun stop() {
        wanted = false
        main.removeCallbacksAndMessages(null)
        recognizer?.let { made -> runCatching { made.cancel() }; runCatching { made.destroy() } }
        recognizer = null
    }

    private fun listen() {
        recognizer?.startListening(Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            .putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE, Locale.getDefault().toLanguageTag())
            .putExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE, context.packageName))
    }

    private fun again() { main.postDelayed({ if (wanted) runCatching { listen() }.onFailure { end("语音识别没有启动") } }, 180) }

    private fun end(reason: String?) { if (!wanted) return; stop(); onEnded(reason) }

    private val listener = object : RecognitionListener {
        override fun onReadyForSpeech(params: Bundle?) {}
        override fun onBeginningOfSpeech() {}
        override fun onRmsChanged(rmsdB: Float) {}
        override fun onBufferReceived(buffer: ByteArray?) {}
        override fun onEndOfSpeech() {}
        override fun onEvent(eventType: Int, params: Bundle?) {}
        override fun onPartialResults(partialResults: Bundle?) {
            if (wanted) partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()?.let(onPartial)
        }
        override fun onResults(results: Bundle?) {
            if (!wanted) return
            val words = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()?.trim().orEmpty()
            onPartial("")
            if (words.isNotEmpty()) { quiet = 0; onHeard(words) }
            again()
        }
        override fun onError(error: Int) {
            if (!wanted) return
            when (error) {
                // Nothing was said in this stretch: listen again, but not for ever.
                SpeechRecognizer.ERROR_NO_MATCH, SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> if (++quiet >= 4) end(null) else again()
                SpeechRecognizer.ERROR_RECOGNIZER_BUSY, SpeechRecognizer.ERROR_CLIENT -> if (++quiet >= 4) end("语音识别正忙，稍后再试") else again()
                SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> end("没有麦克风权限")
                SpeechRecognizer.ERROR_NETWORK, SpeechRecognizer.ERROR_NETWORK_TIMEOUT, SpeechRecognizer.ERROR_SERVER -> end("语音识别要联网，这会儿连不上")
                else -> end("这台手机的语音识别这会儿用不了")
            }
        }
    }

    companion object {
        /** Whether the phone has a speech recognition service at all; many have only the one in their keyboard. */
        fun available(context: Context): Boolean = runCatching { SpeechRecognizer.isRecognitionAvailable(context) }.getOrDefault(false)
    }
}
