package com.photoupscaler.app

import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.SystemClock
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean

data class Result(val source: Uri, val output: Uri, val name: String)

/**
 * The queue and the running batch. It lives for as long as the app's process, not the screen,
 * so a batch carries on in [UpscaleService] and the screen shows its state when reopened.
 */
object Batch {
    val queue = mutableStateListOf<Uri>()
    val results = mutableStateListOf<Result>()
    var selected by mutableStateOf<Result?>(null)
    var progress by mutableFloatStateOf(0f)
        private set
    var status by mutableStateOf("Add photos to begin.")
        private set
    var running by mutableStateOf(false)
        private set
    /** Empty until upscaling starts. */
    var timeLeft by mutableStateOf("")
        private set

    private var job: Job? = null

    /** A copy of [queue] that the upscaling thread can safely read. */
    @Volatile private var waiting = emptyList<Uri>()
    private var number = 0
    private var currentName = ""
    private var failed = emptySet<Uri>()

    // Setting up runs apart from the batch, so that Cancel need not wait for a slow chip test.
    private val background = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val setup = Mutex()

    /** Photos can be added at any time; a running batch picks them up. */
    fun add(context: Context, uris: List<Uri>) {
        val new = uris.distinct().filterNot { it in queue }
        if (new.isEmpty()) return
        queue.addAll(new)
        waiting = queue.toList()
        if (!running) {
            status = "${queue.size} photo(s) ready."
            return
        }
        if (number > 0 && job?.isActive == true) showCurrent()
        // The service needs its own access to these, in case the screen is closed before their turn.
        runCatching { context.startService(withAccess(Intent(context, UpscaleService::class.java).setAction(UpscaleService.ADD), new)) }
    }

    fun clear() {
        queue.clear()
        waiting = emptyList()
        status = "Add photos to begin."
    }

    fun cancel() {
        if (!running) return
        status = "Cancelling..."
        job?.cancel()
    }

    /** Hands the queue to the background service. */
    fun start(context: Context, scale: Int, png: Boolean, accelerate: Boolean) {
        if (running || queue.isEmpty()) return
        running = true
        progress = 0f
        timeLeft = ""
        number = 0
        failed = emptySet()
        waiting = queue.toList()
        status = "Starting..."
        val intent = Intent(context, UpscaleService::class.java)
            .putExtra(UpscaleService.SCALE, scale)
            .putExtra(UpscaleService.PNG, png)
            .putExtra(UpscaleService.ACCELERATE, accelerate)
        try {
            context.startForegroundService(withAccess(intent, waiting))
        } catch (e: Exception) {
            running = false
            status = "Could not start: ${e.message ?: e.javaClass.simpleName}"
        }
    }

    /** Passing the photos along lets the service keep reading them if the screen is closed. */
    private fun withAccess(intent: Intent, uris: List<Uri>): Intent {
        intent.clipData = ClipData.newRawUri("photos", uris.first()).apply {
            uris.drop(1).forEach { addItem(ClipData.Item(it)) }
        }
        return intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }

    private fun showCurrent() {
        val total = number + queue.count { it !in failed } - 1
        status = "Photo $number of $total: $currentName"
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    private suspend fun createUpscaler(app: Context, accelerate: Boolean): Upscaler {
        val abandoned = AtomicBoolean()
        val making = background.async {
            setup.withLock {
                Upscaler(app, accelerate) { if (abandoned.get()) throw CancellationException("Cancelled") }
            }
        }
        try {
            return making.await()
        } catch (e: CancellationException) {
            // Stop at its next step, and free it if it finishes anyway.
            abandoned.set(true)
            Upscaler.abandonTest(app)
            making.invokeOnCompletion { error -> if (error == null) making.getCompleted().close() }
            throw e
        }
    }

    /** Called by the service, on the main thread. */
    fun run(scope: CoroutineScope, context: Context, scale: Int, png: Boolean, accelerate: Boolean): Job {
        val app = context.applicationContext
        return scope.launch {
            var saved = 0
            var shrunk = 0
            var usedChip = ""
            val failures = mutableListOf<String>()
            val began = SystemClock.elapsedRealtime()
            // How much work each photo is: its pixels, after any shrinking.
            val largest = MAX_OUTPUT_PIXELS / (scale * scale)
            val sizes = ConcurrentHashMap<Uri, Double>()
            fun size(uri: Uri) = sizes.getOrPut(uri) { (pixelCount(app, uri) ?: 1_000_000L).coerceAtMost(largest).toDouble() }
            val estimate = TimeLeft()
            var finished = 0.0
            try {
                status = if (accelerate && Upscaler.saved(app) == null) "Testing which chip is fastest (first time only)..." else "Loading the model..."
                createUpscaler(app, accelerate).use { upscaler ->
                    usedChip = upscaler.backend.label
                    // This loop stays on the main thread, so a photo cannot slip in as the batch ends.
                    while (true) {
                        val uri = queue.firstOrNull { it !in failed } ?: break
                        number++
                        currentName = displayName(app, uri)
                        showCurrent()
                        try {
                            var small = false
                            val target = withContext(Dispatchers.Default) {
                                val input = decode(app, uri, largest) { small = true }
                                val output = upscaler.upscale(input, scale) { done, count ->
                                    ensureActive()
                                    val overall = finished + size(uri) * done / count
                                    val later = waiting.filter { it != uri && it !in failed }.sumOf { size(it) }
                                    val total = finished + size(uri) + later
                                    progress = (overall / total).toFloat()
                                    timeLeft = estimate.update(overall, total)
                                }
                                input.recycle()
                                save(app, output, uri, currentName, scale, png).also { output.recycle() }
                            }
                            val result = Result(uri, target, currentName)
                            results.add(0, result)
                            selected = result
                            queue.remove(uri)
                            saved++
                            if (small) shrunk++
                        } catch (e: CancellationException) {
                            throw e
                        } catch (e: Throwable) { // includes running out of memory on one huge photo
                            estimate.skip(size(uri))
                            failed = failed + uri
                            failures += "$currentName: ${e.message ?: e.javaClass.simpleName}"
                        }
                        finished += size(uri)
                        waiting = queue.toList()
                    }
                }
                val seconds = (SystemClock.elapsedRealtime() - began) / 1000
                status = buildString {
                    append("Saved $saved photo(s) to Pictures/PhotoUpscaler in ${seconds}s using the $usedChip.")
                    if (shrunk > 0) append(" $shrunk large photo(s) were reduced first to fit in memory.")
                    if (failures.isNotEmpty()) append("\nFailed: ${failures.joinToString("; ")}")
                }
            } catch (e: CancellationException) {
                status = "Cancelled. $saved photo(s) were saved first."
                throw e
            } catch (e: Throwable) {
                status = "Could not start: ${e.message ?: e.javaClass.simpleName}"
            } finally {
                running = false
                timeLeft = ""
            }
        }.also { job = it }
    }
}
