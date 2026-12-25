package com.example.expense_tracker_ai

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.graphics.drawable.Icon
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.util.Log
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

class MainActivity : FlutterFragmentActivity(), EventChannel.StreamHandler {
    companion object {
        private const val ERROR_TOO_MANY_REQUESTS = 10
        private const val ERROR_SERVER_DISCONNECTED = 11
        private const val ERROR_LANGUAGE_NOT_SUPPORTED = 12
        private const val ERROR_LANGUAGE_UNAVAILABLE = 13

        // Kept short: anything said while the recognizer restarts is lost.
        private const val RESTART_DELAY_MS = 50L
        private const val MAX_TRANSIENT_RETRIES = 3
        private const val STOP_TIMEOUT_MS = 5000L
        private const val SENTENCE_PAUSE_MS = 1000L

        private const val ACTION_ADD_EXPENSE = "expense_tracker_ai.ADD_EXPENSE"
    }

    private val methodChannelName = "expense_tracker_ai/speech_control"
    private val eventChannelName = "expense_tracker_ai/speech_events"
    private val shortcutChannelName = "expense_tracker_ai/shortcuts"

    private var shortcutChannel: MethodChannel? = null
    private var addExpenseRequested = false

    private var speechRecognizer: SpeechRecognizer? = null
    private var recognizerIntent: Intent? = null
    private var eventSink: EventChannel.EventSink? = null

    private var manualStop = false
    private var listeningSessionActive = false
    private var continuousListeningActive = false
    private var speechSessionCounter = 0L
    private var activeSpeechSessionId: Long? = null
    private var activeLocaleTag: String? = null
    private var compatibilityRecognizerMode = false

    // Only ever uses a recognizer that Android guarantees runs on the phone.
    private var offlineOnly = false
    private var segmentedSessionRequested = false
    private val mainHandler = Handler(Looper.getMainLooper())
    private var restartRunnable: Runnable? = null
    private var stopTimeoutRunnable: Runnable? = null
    private var transientRetries = 0

    // Words heard but not yet confirmed by a final result.
    private var pendingPartial = ""
    private var lastHeard = ""
    private var lastHeardAt = 0L

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Reopening from recent apps repeats the old intent, so ignore that one.
        val fromHistory =
            intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0
        if (savedInstanceState == null && !fromHistory) {
            addExpenseRequested = intent.action == ACTION_ADD_EXPENSE
        }
        publishAddExpenseShortcut()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.action == ACTION_ADD_EXPENSE) {
            addExpenseRequested = true
            shortcutChannel?.invokeMethod("addExpense", null)
        }
    }

    /** Shown when the app icon is long-pressed; can be dragged to the home screen. */
    private fun publishAddExpenseShortcut() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N_MR1) return
        try {
            val shortcut = ShortcutInfo.Builder(this, "add_expense")
                .setShortLabel("Add expense")
                .setIcon(Icon.createWithResource(this, R.drawable.ic_shortcut_add))
                .setIntent(
                    Intent(this, MainActivity::class.java).setAction(ACTION_ADD_EXPENSE)
                )
                .build()
            getSystemService(ShortcutManager::class.java)?.dynamicShortcuts =
                listOf(shortcut)
        } catch (e: RuntimeException) {
            // Some launchers limit or refuse shortcuts; the app works without it.
            Log.w("MainActivity", "Could not add the shortcut", e)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        shortcutChannel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, shortcutChannelName)
                .apply {
                    setMethodCallHandler { call, result ->
                        if (call.method == "takeAddExpense") {
                            result.success(addExpenseRequested)
                            addExpenseRequested = false
                        } else {
                            result.notImplemented()
                        }
                    }
                }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, eventChannelName)
            .setStreamHandler(this)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, methodChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isAvailable" -> {
                        result.success(SpeechRecognizer.isRecognitionAvailable(this))
                    }

                    "startListening" -> {
                        val args = call.arguments as? Map<*, *>
                        val locale = args?.get("locale") as? String
                        offlineOnly = args?.get("offline") == true
                        startListening(locale, result)
                    }

                    "downloadOfflineSpeech" -> {
                        result.success(downloadOfflineSpeech())
                    }

                    "stopListening" -> {
                        stopListeningInternal()
                        result.success(true)
                    }

                    "cancelListening" -> {
                        cancelListeningInternal()
                        result.success(true)
                    }

                    "destroy" -> {
                        destroyRecognizer()
                        result.success(true)
                    }

                    else -> result.notImplemented()
                }
            }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    private fun isXiaomiFamilyDevice(): Boolean {
        val manufacturer = Build.MANUFACTURER.lowercase(Locale.US)
        val brand = Build.BRAND.lowercase(Locale.US)
        return manufacturer.contains("xiaomi") ||
            manufacturer.contains("redmi") ||
            manufacturer.contains("poco") ||
            brand.contains("xiaomi") ||
            brand.contains("redmi") ||
            brand.contains("poco")
    }

    private fun canListenOffline(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            SpeechRecognizer.isOnDeviceRecognitionAvailable(this)

    /** Asks Android to get the language used last. False if it cannot be asked. */
    private fun downloadOfflineSpeech(): Boolean {
        val intent = recognizerIntent
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            intent == null || !canListenOffline()
        ) {
            return false
        }
        val recognizer = SpeechRecognizer.createOnDeviceSpeechRecognizer(this)
        recognizer.triggerModelDownload(intent)
        mainHandler.postDelayed({ recognizer.destroy() }, 5000L)
        return true
    }

    private fun createRecognizer(): SpeechRecognizer =
        if (offlineOnly && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            SpeechRecognizer.createOnDeviceSpeechRecognizer(this)
        } else {
            SpeechRecognizer.createSpeechRecognizer(this)
        }

    private fun ensureRecognizer(locale: String?, recreate: Boolean = false): Boolean {
        val available =
            if (offlineOnly) canListenOffline() else SpeechRecognizer.isRecognitionAvailable(this)
        if (!available) {
            return false
        }

        activeLocaleTag = locale?.takeIf { it.isNotBlank() } ?: Locale.getDefault().toLanguageTag()
        segmentedSessionRequested =
            !compatibilityRecognizerMode &&
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU
        if (recreate || speechRecognizer == null) {
            teardownRecognizer()
            speechRecognizer = createRecognizer()
            speechRecognizer?.setRecognitionListener(recognitionListener)
        }

        recognizerIntent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(
                RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                RecognizerIntent.LANGUAGE_MODEL_FREE_FORM
            )
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
            putExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE, packageName)
            putExtra(
                RecognizerIntent.EXTRA_LANGUAGE,
                activeLocaleTag
            )

            // These must be Int: the recognizer ignores Long values.
            if (!compatibilityRecognizerMode) {
                putExtra(
                    RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS,
                    20000
                )
                putExtra(
                    RecognizerIntent.EXTRA_SPEECH_INPUT_POSSIBLY_COMPLETE_SILENCE_LENGTH_MILLIS,
                    4000
                )
                putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_MINIMUM_LENGTH_MILLIS, 60000)
            }

            if (segmentedSessionRequested) {
                putExtra(
                    RecognizerIntent.EXTRA_SEGMENTED_SESSION,
                    RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS
                )
            }
        }

        return true
    }

    private fun hasAudioPermission(): Boolean {
        return ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun startListening(locale: String?, result: MethodChannel.Result) {
        if (!hasAudioPermission()) {
            result.error("MIC_PERMISSION", "Microphone permission not granted", null)
            return
        }

        compatibilityRecognizerMode = isXiaomiFamilyDevice()

        if (!ensureRecognizer(locale, recreate = true)) {
            result.error(
                "NOT_AVAILABLE",
                if (offlineOnly) {
                    "This phone has no offline speech. Type instead, or choose Google AI."
                } else {
                    "Speech recognizer is not available"
                },
                null
            )
            return
        }

        clearPendingRestart()
        clearStopTimeout()
        pendingPartial = ""
        transientRetries = 0
        manualStop = false
        continuousListeningActive = true
        speechSessionCounter += 1
        activeSpeechSessionId = speechSessionCounter

        try {
            startRecognizerAttempt()
            result.success(activeSpeechSessionId?.toInt())
        } catch (t: Throwable) {
            continuousListeningActive = false
            listeningSessionActive = false
            activeSpeechSessionId = null
            emitError(-1, t.message ?: "Failed to start listening")
            result.error("START_FAILED", t.message, null)
        }
    }

    private fun stopListeningInternal() {
        val betweenAttempts = restartRunnable != null
        clearPendingRestart()
        manualStop = true
        continuousListeningActive = false
        listeningSessionActive = false
        if (betweenAttempts) {
            // Nothing is running, so no callback would ever end the session.
            finishLogicalSession(emitDone = true)
            return
        }
        try {
            speechRecognizer?.stopListening()
        } catch (_: Throwable) {
            try {
                speechRecognizer?.cancel()
            } catch (_: Throwable) {
                // No-op
            }
        }
        emitStatus("processing")
        clearStopTimeout()
        stopTimeoutRunnable = Runnable {
            stopTimeoutRunnable = null
            finishLogicalSession(emitDone = true)
        }
        mainHandler.postDelayed(stopTimeoutRunnable!!, STOP_TIMEOUT_MS)
    }

    private fun clearStopTimeout() {
        stopTimeoutRunnable?.let(mainHandler::removeCallbacks)
        stopTimeoutRunnable = null
    }

    /**
     * Compares newly heard text with [pendingPartial] and returns the text to
     * show. Recognizers drop words in two ways that this repairs:
     * - They shorten what they heard, from "I paid for coffee" to "I paid". The
     *   longer text is kept.
     * - After a pause they start over with the next sentence without confirming
     *   the previous one. The previous sentence is saved first.
     */
    private fun mergeWithPending(spoken: String): String {
        val now = SystemClock.elapsedRealtime()
        val afterPause = now - lastHeardAt >= SENTENCE_PAUSE_MS
        val previous = lastHeard
        lastHeard = spoken
        lastHeardAt = now

        if (pendingPartial.startsWith("$spoken ", ignoreCase = true)) {
            return pendingPartial
        }
        if (startsNewSentence(spoken, previous, afterPause)) {
            flushPendingPartial()
        }
        return spoken
    }

    private fun startsNewSentence(
        spoken: String,
        previous: String,
        afterPause: Boolean
    ): Boolean {
        val pendingWords = wordCount(pendingPartial)
        if (pendingWords < 2) return false

        val firstWordChanged = !spoken.substringBefore(' ')
            .equals(pendingPartial.substringBefore(' '), ignoreCase = true)
        // The text had already restarted, but with the same first word.
        val restartedEarlier = wordCount(previous) * 2 <= pendingWords &&
            spoken.startsWith("$previous ", ignoreCase = true)

        return wordCount(spoken) * 2 <= pendingWords ||
            restartedEarlier ||
            (afterPause && firstWordChanged)
    }

    private fun wordCount(text: String): Int {
        return text.split(' ').count { it.isNotBlank() }
    }

    /** Keeps words the recognizer heard but dropped before a final result. */
    private fun flushPendingPartial() {
        val text = pendingPartial
        pendingPartial = ""
        if (text.isNotEmpty()) {
            emitResult(text, true)
        }
    }

    private fun cancelListeningInternal() {
        pendingPartial = ""
        clearPendingRestart()
        manualStop = true
        continuousListeningActive = false
        listeningSessionActive = false
        try {
            speechRecognizer?.cancel()
        } catch (_: Throwable) {
            // No-op
        }
        finishLogicalSession()
    }

    private fun startRecognizerAttempt() {
        speechRecognizer?.startListening(recognizerIntent)
        listeningSessionActive = true
        // "ready" is sent from onReadyForSpeech, once the microphone is open.
    }

    private fun clearPendingRestart() {
        restartRunnable?.let(mainHandler::removeCallbacks)
        restartRunnable = null
    }

    private fun shouldAutoRestart(error: Int): Boolean {
        if (manualStop || !continuousListeningActive || activeSpeechSessionId == null) {
            return false
        }

        return error == SpeechRecognizer.ERROR_NO_MATCH ||
            error == SpeechRecognizer.ERROR_SPEECH_TIMEOUT ||
            error == SpeechRecognizer.ERROR_RECOGNIZER_BUSY ||
            error == ERROR_SERVER_DISCONNECTED ||
            isTransientError(error)
    }

    /** Errors that often clear up on a retry, but could also repeat forever. */
    private fun isTransientError(error: Int): Boolean {
        return transientRetries < MAX_TRANSIENT_RETRIES &&
            (error == SpeechRecognizer.ERROR_CLIENT || error == ERROR_TOO_MANY_REQUESTS)
    }

    private fun scheduleRestart(forceRecreate: Boolean = false, delayMs: Long = RESTART_DELAY_MS) {
        if (manualStop || !continuousListeningActive || activeSpeechSessionId == null) {
            return
        }

        clearPendingRestart()
        restartRunnable = Runnable {
            restartRunnable = null

            if (manualStop || !continuousListeningActive || activeSpeechSessionId == null) {
                return@Runnable
            }

            if (!ensureRecognizer(activeLocaleTag, recreate = forceRecreate)) {
                emitError(
                    SpeechRecognizer.ERROR_CLIENT,
                    "Speech recognizer is not available"
                )
                finishLogicalSession()
                return@Runnable
            }

            try {
                startRecognizerAttempt()
            } catch (t: Throwable) {
                if (!forceRecreate && ensureRecognizer(activeLocaleTag, recreate = true)) {
                    try {
                        startRecognizerAttempt()
                        return@Runnable
                    } catch (_: Throwable) {
                        // Fall through to emit a final error below.
                    }
                }

                emitError(-1, t.message ?: "Failed to restart listening")
                finishLogicalSession()
            }
        }
        mainHandler.postDelayed(restartRunnable!!, delayMs)
    }

    private fun finishLogicalSession(emitDone: Boolean = false) {
        clearPendingRestart()
        clearStopTimeout()
        flushPendingPartial()
        continuousListeningActive = false
        listeningSessionActive = false

        if (emitDone) {
            emitStatus("done")
        }
        emitStatus("notListening")
        activeSpeechSessionId = null
        activeLocaleTag = null
        compatibilityRecognizerMode = false
        segmentedSessionRequested = false
    }

    private fun emitStatus(status: String) {
        runOnUiThread {
            eventSink?.success(
                mapOf(
                    "type" to "status",
                    "status" to status,
                    "sessionId" to activeSpeechSessionId
                )
            )
        }
    }

    private fun emitResult(text: String, isFinal: Boolean) {
        runOnUiThread {
            eventSink?.success(
                mapOf(
                    "type" to "result",
                    "text" to text,
                    "final" to isFinal,
                    "sessionId" to activeSpeechSessionId
                )
            )
        }
    }

    private fun emitError(code: Int, message: String) {
        runOnUiThread {
            eventSink?.success(
                mapOf(
                    "type" to "error",
                    "code" to code,
                    "message" to message,
                    "sessionId" to activeSpeechSessionId
                )
            )
        }
    }

    private fun emitRms(level: Double) {
        runOnUiThread {
            eventSink?.success(
                mapOf(
                    "type" to "rms",
                    "value" to level,
                    "sessionId" to activeSpeechSessionId
                )
            )
        }
    }

    private fun errorMessage(error: Int): String {
        if (offlineOnly &&
            (error == ERROR_LANGUAGE_NOT_SUPPORTED || error == ERROR_LANGUAGE_UNAVAILABLE)
        ) {
            return "Offline speech for this language is not on your phone. " +
                "Download it once, or choose Google AI."
        }
        return when (error) {
            SpeechRecognizer.ERROR_AUDIO -> "Audio recording error"
            SpeechRecognizer.ERROR_CLIENT -> "Client side error"
            SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "Insufficient permissions"
            SpeechRecognizer.ERROR_NETWORK -> "Network error"
            SpeechRecognizer.ERROR_NETWORK_TIMEOUT -> "Network timeout"
            SpeechRecognizer.ERROR_NO_MATCH -> "No speech match"
            SpeechRecognizer.ERROR_RECOGNIZER_BUSY -> "Recognizer busy"
            SpeechRecognizer.ERROR_SERVER -> "Server error"
            SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> "Speech timeout"
            ERROR_TOO_MANY_REQUESTS -> "Too many speech requests"
            ERROR_SERVER_DISCONNECTED -> "Speech service disconnected"
            ERROR_LANGUAGE_NOT_SUPPORTED -> "Language not supported"
            ERROR_LANGUAGE_UNAVAILABLE -> "Language unavailable"
            else -> "Unknown error ($error)"
        }
    }

    private val recognitionListener = object : RecognitionListener {
        override fun onReadyForSpeech(params: Bundle?) {
            emitStatus("ready")
        }

        override fun onBeginningOfSpeech() {
            emitStatus("listening")
        }

        override fun onRmsChanged(rmsdB: Float) {
            val normalized = ((rmsdB + 2f) / 12f).coerceIn(0f, 1f)
            emitRms(normalized.toDouble())
        }

        override fun onBufferReceived(buffer: ByteArray?) {}

        override fun onEndOfSpeech() {
            listeningSessionActive = false
            if (manualStop) {
                emitStatus("processing")
            }
        }

        override fun onSegmentResults(segmentResults: Bundle) {
            val spoken = segmentResults
                .getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                ?.firstOrNull()
                ?.trim()
                .orEmpty()

            if (spoken.isNotEmpty()) {
                val text = mergeWithPending(spoken)
                pendingPartial = ""
                transientRetries = 0
                emitResult(text, true)
            }
        }

        override fun onEndOfSegmentedSession() {
            listeningSessionActive = false

            if (manualStop || !continuousListeningActive) {
                finishLogicalSession(emitDone = true)
                return
            }

            flushPendingPartial()
            scheduleRestart()
        }

        override fun onError(error: Int) {
            listeningSessionActive = false
            flushPendingPartial()
            // Stopping without having said anything more is not a failure.
            val isNormalStop = manualStop &&
                (error == SpeechRecognizer.ERROR_CLIENT ||
                    error == SpeechRecognizer.ERROR_NO_MATCH ||
                    error == SpeechRecognizer.ERROR_SPEECH_TIMEOUT)
            if (isNormalStop) {
                finishLogicalSession()
                return
            }

            if (shouldAutoRestart(error)) {
                val transient = isTransientError(error)
                if (transient) transientRetries += 1
                val forceRecreate =
                    transient ||
                        error == SpeechRecognizer.ERROR_RECOGNIZER_BUSY ||
                        error == ERROR_SERVER_DISCONNECTED
                val restartDelay = when (error) {
                    SpeechRecognizer.ERROR_RECOGNIZER_BUSY, ERROR_TOO_MANY_REQUESTS -> 1200L
                    SpeechRecognizer.ERROR_CLIENT, ERROR_SERVER_DISCONNECTED -> 300L
                    else -> RESTART_DELAY_MS
                }
                scheduleRestart(forceRecreate = forceRecreate, delayMs = restartDelay)
                return
            }

            if (error == SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS &&
                !compatibilityRecognizerMode
            ) {
                compatibilityRecognizerMode = true
                scheduleRestart(forceRecreate = true, delayMs = 200L)
                return
            }

            emitError(error, errorMessage(error))
            finishLogicalSession()
        }

        override fun onResults(results: Bundle?) {
            listeningSessionActive = false
            val spoken = results
                ?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                ?.firstOrNull()
                ?.trim()
                .orEmpty()

            if (spoken.isNotEmpty()) {
                val text = mergeWithPending(spoken)
                pendingPartial = ""
                transientRetries = 0
                emitResult(text, true)
            } else {
                flushPendingPartial()
            }

            if (manualStop || !continuousListeningActive) {
                finishLogicalSession(emitDone = true)
                return
            }

            scheduleRestart()
        }

        override fun onPartialResults(partialResults: Bundle?) {
            val spoken = partialResults
                ?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                ?.firstOrNull()
                ?.trim()
                .orEmpty()

            if (spoken.isNotEmpty()) {
                pendingPartial = mergeWithPending(spoken)
                transientRetries = 0
                emitResult(pendingPartial, false)
            }
        }

        override fun onEvent(eventType: Int, params: Bundle?) {}
    }

    private fun teardownRecognizer() {
        try {
            speechRecognizer?.cancel()
        } catch (_: Throwable) {
            // No-op
        }
        try {
            speechRecognizer?.destroy()
        } catch (_: Throwable) {
            // No-op
        }
        speechRecognizer = null
        recognizerIntent = null
    }

    private fun destroyRecognizer() {
        clearPendingRestart()
        clearStopTimeout()
        pendingPartial = ""
        manualStop = true
        continuousListeningActive = false
        listeningSessionActive = false
        activeSpeechSessionId = null
        activeLocaleTag = null
        compatibilityRecognizerMode = false
        segmentedSessionRequested = false
        teardownRecognizer()
    }

    /** Never keep listening once the app is off screen. Words so far are kept. */
    override fun onStop() {
        if (continuousListeningActive) {
            stopListeningInternal()
        }
        super.onStop()
    }

    override fun onDestroy() {
        destroyRecognizer()
        super.onDestroy()
    }
}
