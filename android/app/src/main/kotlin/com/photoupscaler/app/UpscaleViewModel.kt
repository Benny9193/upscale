package com.photoupscaler.app

import android.app.Application
import android.content.Context
import android.net.Uri
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.AndroidViewModel

/** The screen's settings, plus a view of the [Batch]. */
class UpscaleViewModel(app: Application) : AndroidViewModel(app) {
    var scale by mutableIntStateOf(2)
    var png by mutableStateOf(false)
    private val prefs = app.getSharedPreferences(Upscaler.PREFS, Context.MODE_PRIVATE)
    var accelerate by mutableStateOf(prefs.getBoolean("accelerate", true))
        private set

    val queue get() = Batch.queue
    val results get() = Batch.results
    val progress get() = Batch.progress
    val status get() = Batch.status
    val running get() = Batch.running
    val timeLeft get() = Batch.timeLeft
    var selected: Result?
        get() = Batch.selected
        set(value) { Batch.selected = value }

    fun useAccelerator(on: Boolean) {
        accelerate = on
        prefs.edit().putBoolean("accelerate", on).apply()
        if (on) Upscaler.reset(getApplication())
    }

    fun add(uris: List<Uri>) = Batch.add(getApplication(), uris)
    fun clear() = Batch.clear()
    fun cancel() = Batch.cancel()
    fun start() = Batch.start(getApplication(), scale, png, accelerate)
}
