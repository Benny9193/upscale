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
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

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

    fun add(uris: List<Uri>) {
        if (running || uris.isEmpty()) return
        uris.filterNot { it in queue }.forEach { queue.add(it) }
        status = "${queue.size} photo(s) ready."
    }

    fun clear() {
        queue.clear()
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
        status = "Starting..."
        val intent = Intent(context, UpscaleService::class.java)
            .putExtra(UpscaleService.SCALE, scale)
            .putExtra(UpscaleService.PNG, png)
            .putExtra(UpscaleService.ACCELERATE, accelerate)
        // Passing the photos along lets the service keep reading them if the screen is closed.
        intent.clipData = ClipData.newRawUri("photos", queue.first()).apply {
            queue.drop(1).forEach { addItem(ClipData.Item(it)) }
        }
        intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        try {
            context.startForegroundService(intent)
        } catch (e: Exception) {
            running = false
            status = "Could not start: ${e.message ?: e.javaClass.simpleName}"
        }
    }

    /** Called by the service, on the main thread. */
    fun run(scope: CoroutineScope, context: Context, scale: Int, png: Boolean, accelerate: Boolean): Job {
        val app = context.applicationContext
        val batch = queue.toList()
        return scope.launch {
            var saved = 0
            var shrunk = 0
            var usedChip = ""
            val failures = mutableListOf<String>()
            val began = SystemClock.elapsedRealtime()
            try {
                status = if (accelerate && Upscaler.saved(app) == null) "Testing which chip is fastest (first time only)..." else "Loading the model..."
                withContext(Dispatchers.Default) {
                    // How much of the batch each photo is: its pixels, after any shrinking.
                    val largest = MAX_OUTPUT_PIXELS / (scale * scale)
                    val work = batch.map { (pixelCount(app, it) ?: 1_000_000L).coerceAtMost(largest).toDouble() }
                    val total = work.sum()
                    val estimate = TimeLeft(total)
                    var finished = 0.0
                    Upscaler(app, accelerate).use { upscaler ->
                        usedChip = upscaler.backend.label
                        batch.forEachIndexed { index, uri ->
                            ensureActive()
                            val name = displayName(app, uri)
                            status = "Photo ${index + 1} of ${batch.size}: $name"
                            try {
                                var small = false
                                val input = decode(app, uri, MAX_OUTPUT_PIXELS / (scale * scale)) { small = true }
                                val output = upscaler.upscale(input, scale) { done, count ->
                                    ensureActive()
                                    val overall = finished + work[index] * done / count
                                    progress = (overall / total).toFloat()
                                    timeLeft = estimate.update(overall)
                                }
                                input.recycle()
                                val target = save(app, output, uri, name, scale, png)
                                output.recycle()
                                val result = Result(uri, target, name)
                                withContext(Dispatchers.Main) {
                                    results.add(0, result)
                                    selected = result
                                    queue.remove(uri)
                                }
                                saved++
                                if (small) shrunk++
                            } catch (e: CancellationException) {
                                throw e
                            } catch (e: Throwable) { // includes running out of memory on one huge photo
                                estimate.skip(work[index])
                                failures += "$name: ${e.message ?: e.javaClass.simpleName}"
                            }
                            finished += work[index]
                        }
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
