package com.photoupscaler.app

import android.app.Application
import android.content.Context
import android.net.Uri
import android.os.SystemClock
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

data class Result(val source: Uri, val output: Uri, val name: String)

class UpscaleViewModel(app: Application) : AndroidViewModel(app) {
    val queue = mutableStateListOf<Uri>()
    val results = mutableStateListOf<Result>()
    var scale by mutableIntStateOf(2)
    var png by mutableStateOf(false)
    private val prefs = app.getSharedPreferences(Upscaler.PREFS, Context.MODE_PRIVATE)
    var accelerate by mutableStateOf(prefs.getBoolean("accelerate", true))
        private set
    var progress by mutableFloatStateOf(0f)
        private set
    var status by mutableStateOf("Add photos to begin.")
        private set
    var running by mutableStateOf(false)
        private set
    var selected by mutableStateOf<Result?>(null)

    private var job: Job? = null

    fun useAccelerator(on: Boolean) {
        accelerate = on
        prefs.edit().putBoolean("accelerate", on).apply()
        if (on) Upscaler.reset(getApplication())
    }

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
        status = "Cancelling..."
        job?.cancel()
    }

    fun start() {
        if (running || queue.isEmpty()) return
        running = true
        progress = 0f
        val batch = queue.toList()
        val factor = scale
        val asPng = png
        val fast = accelerate
        job = viewModelScope.launch {
            val app = getApplication<Application>()
            var saved = 0
            var shrunk = 0
            var usedChip = ""
            val failures = mutableListOf<String>()
            val began = SystemClock.elapsedRealtime()
            try {
                status = if (fast && Upscaler.saved(app) == null) "Testing which chip is fastest (first time only)..." else "Loading the model..."
                withContext(Dispatchers.Default) {
                    Upscaler(app, fast).use { upscaler ->
                        usedChip = upscaler.backend.label
                        batch.forEachIndexed { index, uri ->
                            ensureActive()
                            val name = displayName(app, uri)
                            status = "Photo ${index + 1} of ${batch.size}: $name"
                            try {
                                var small = false
                                val input = decode(app, uri, MAX_OUTPUT_PIXELS / (factor * factor)) { small = true }
                                val output = upscaler.upscale(input, factor) { done, total ->
                                    ensureActive()
                                    progress = (index + done.toFloat() / total) / batch.size
                                }
                                input.recycle()
                                val target = save(app, output, uri, name, factor, asPng)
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
                                failures += "$name: ${e.message ?: e.javaClass.simpleName}"
                            }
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
            }
        }
    }
}
