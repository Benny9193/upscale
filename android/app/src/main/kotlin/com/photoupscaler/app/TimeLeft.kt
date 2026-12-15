package com.photoupscaler.app

import android.os.SystemClock

/**
 * Estimates the time left in a batch from the speed so far. Work is measured in input pixels,
 * so a large photo counts for more than a small one.
 *
 * Timing starts at the first finished tile, leaving out model loading and the chip test.
 */
class TimeLeft {
    private var began = 0L
    private var base = 0.0

    /** Work that needed no time (a photo that failed), so it must not count towards the speed. */
    fun skip(work: Double) {
        base += work
    }

    /** @return text for the screen, given the work finished so far and the current [total]. */
    fun update(done: Double, total: Double): String {
        val now = SystemClock.elapsedRealtime()
        if (began == 0L) {
            began = now
            base = done
        }
        val elapsed = now - began
        if (done >= total) return "Almost done"
        if (elapsed < MINIMUM_SAMPLE_MS || done <= base) return "Estimating time..."
        return describe((elapsed * (total - done) / (done - base) / 1000).toLong())
    }

    private fun describe(seconds: Long): String = when {
        seconds < 10 -> "A few seconds left"
        seconds < 90 -> "About ${(seconds + 4) / 5 * 5} seconds left"
        seconds < 3600 -> "About ${(seconds + 30) / 60} minutes left"
        else -> "About ${seconds / 3600} h ${seconds % 3600 / 60} min left"
    }

    private companion object {
        const val MINIMUM_SAMPLE_MS = 3000
    }
}
