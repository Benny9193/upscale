package com.photoupscaler.app

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import ai.onnxruntime.providers.NNAPIFlags
import android.content.Context
import android.graphics.Bitmap
import android.os.SystemClock
import android.util.Log
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.util.EnumSet
import kotlin.coroutines.cancellation.CancellationException
import kotlin.math.abs

/** Where the model can run. WebGPU drives the graphics chip; NNAPI hands work to the phone's AI chip. */
enum class Backend(val label: String) { GPU("graphics chip"), NPU("AI chip"), CPU("processor") }

/**
 * Runs Real-ESRGAN general x4v3 over an image in overlapping tiles.
 *
 * With [accelerate], the graphics and AI chips are timed against the processor on a test tile,
 * and the fastest one that gives the same picture is used.
 *
 * [checkpoint] is called between the slow steps of setting up; throw from it to give up.
 */
class Upscaler(context: Context, accelerate: Boolean, private val checkpoint: () -> Unit = {}) : AutoCloseable {
    private val env = OrtEnvironment.getEnvironment()
    private val session: OrtSession
    var backend = Backend.CPU
        private set

    init {
        checkpoint()
        env.setTelemetry(false)
        // The model keeps its weights in a second file, so both must exist on disk side by side.
        val dir = File(context.filesDir, "model").apply { mkdirs() }
        for (name in listOf("$MODEL.onnx", "$MODEL.data")) {
            val target = File(dir, name)
            val size = context.assets.open(name).use { it.available().toLong() }
            if (target.length() != size) {
                context.assets.open(name).use { input -> target.outputStream().use { input.copyTo(it) } }
            }
        }
        val path = File(dir, "$MODEL.onnx").path
        val known = if (accelerate) saved(context) else Backend.CPU
        session = known?.let { wanted -> runCatching { open(path, wanted).also { backend = wanted } }.getOrNull() }
            ?: pickFastest(context, path)
    }

    private fun open(path: String, target: Backend): OrtSession = OrtSession.SessionOptions().use { options ->
        options.setIntraOpNumThreads((Runtime.getRuntime().availableProcessors() / 2).coerceIn(2, 4))
        when (target) {
            Backend.GPU -> options.addWebGPU(emptyMap())
            Backend.NPU -> options.addNnapi(EnumSet.of(NNAPIFlags.USE_FP16, NNAPIFlags.CPU_DISABLED))
            Backend.CPU -> {}
        }
        env.createSession(path, options)
    }

    private fun pickFastest(context: Context, path: String): OrtSession {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        var best = open(path, Backend.CPU)
        var chosen = false
        try {
            val (reference, cpuTime) = measure(best)
            var bestTime = cpuTime
            Log.i(TAG, "CPU: ${cpuTime / 1_000_000} ms per tile")
            for (candidate in listOf(Backend.GPU, Backend.NPU)) {
                val flag = "$FAILED$candidate"
                if (prefs.getBoolean(flag, false)) continue
                checkpoint()
                testing = flag
                // Saved before trying: if a faulty driver crashes the app, it is skipped next time.
                prefs.edit().putBoolean(flag, true).commit()
                var trial: OrtSession? = null
                try {
                    trial = open(path, candidate)
                    val (output, time) = measure(trial)
                    val same = matches(reference, output)
                    Log.i(TAG, "$candidate: ${time / 1_000_000} ms per tile, output matches: $same")
                    // Only worth switching for a clear gain.
                    if (same && time < bestTime && time < cpuTime * 0.8) {
                        best.close()
                        best = trial
                        trial = null
                        bestTime = time
                        backend = candidate
                    }
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    Log.i(TAG, "$candidate not available: ${e.message}")
                } finally {
                    trial?.close()
                    prefs.edit().remove(flag).commit()
                    testing = null
                }
            }
            checkpoint()
            prefs.edit().putString(FASTEST, "${installTime(context)}:$backend").apply()
            chosen = true
            return best
        } finally {
            if (!chosen) best.close()
        }
    }

    /** Output and time for a fixed test tile, ignoring a first run that includes one-off setup. */
    private fun measure(candidate: OrtSession): Pair<FloatArray, Long> {
        val input = tileBuffer()
        for (i in 0 until input.capacity()) input.put(i, ((i % TILE) + (i / TILE % TILE) * 3) % 97 / 96f)
        val output = FloatArray(3 * OUT * OUT)
        checkpoint()
        run(candidate, input, output)
        checkpoint()
        val began = SystemClock.elapsedRealtimeNanos()
        repeat(2) {
            run(candidate, input, output)
            checkpoint()
        }
        return output to (SystemClock.elapsedRealtimeNanos() - began) / 2
    }

    private fun matches(expected: FloatArray, actual: FloatArray): Boolean {
        var total = 0.0
        for (i in expected.indices) total += abs(expected[i] - actual[i])
        return total / expected.size < 0.02 // false for NaN too
    }

    private fun tileBuffer(): FloatBuffer =
        ByteBuffer.allocateDirect(3 * TILE * TILE * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()

    private fun run(target: OrtSession, input: FloatBuffer, output: FloatArray) {
        input.rewind()
        OnnxTensor.createTensor(env, input, longArrayOf(1, 3, TILE.toLong(), TILE.toLong())).use { tensor ->
            target.run(mapOf("image" to tensor)).use { out -> (out[0] as OnnxTensor).floatBuffer.get(output) }
        }
    }

    /**
     * @param scale 2 or 4. The model always produces 4x; 2x averages each 2x2 block.
     * @param onTile called after each tile with (done, total); throw from it to cancel.
     */
    fun upscale(source: Bitmap, scale: Int, onTile: (Int, Int) -> Unit): Bitmap {
        require(scale == 2 || scale == 4)
        val w = source.width
        val h = source.height
        val input = IntArray(w * h).also { source.getPixels(it, 0, w, 0, 0, w, h) }
        val result = Bitmap.createBitmap(w * scale, h * scale, Bitmap.Config.ARGB_8888)

        val tileIn = tileBuffer()
        val tileOut = FloatArray(3 * OUT * OUT)
        val pixels = IntArray((CORE * scale) * (CORE * scale))
        val total = ((w + CORE - 1) / CORE) * ((h + CORE - 1) / CORE)
        val step = 4 / scale
        var done = 0
        var completed = false
        try {
            for (top in 0 until h step CORE) {
                for (left in 0 until w step CORE) {
                    // Each tile carries a margin of neighbouring pixels (repeated at the image edge) to hide seams.
                    for (y in 0 until TILE) {
                        val sy = (top - PAD + y).coerceIn(0, h - 1)
                        for (x in 0 until TILE) {
                            val c = input[sy * w + (left - PAD + x).coerceIn(0, w - 1)]
                            val i = y * TILE + x
                            tileIn.put(i, ((c shr 16) and 0xFF) / 255f)
                            tileIn.put(TILE * TILE + i, ((c shr 8) and 0xFF) / 255f)
                            tileIn.put(2 * TILE * TILE + i, (c and 0xFF) / 255f)
                        }
                    }
                    run(session, tileIn, tileOut)
                    val outW = minOf(CORE, w - left) * scale
                    val outH = minOf(CORE, h - top) * scale
                    for (y in 0 until outH) {
                        for (x in 0 until outW) {
                            var argb = 0xFF shl 24
                            for (channel in 0 until 3) {
                                var sum = 0f
                                for (dy in 0 until step) {
                                    for (dx in 0 until step) {
                                        val row = PAD * 4 + y * step + dy
                                        val col = PAD * 4 + x * step + dx
                                        sum += tileOut[channel * OUT * OUT + row * OUT + col]
                                    }
                                }
                                val v = (sum / (step * step) * 255f + 0.5f).toInt().coerceIn(0, 255)
                                argb = argb or (v shl (16 - 8 * channel))
                            }
                            pixels[y * outW + x] = argb
                        }
                    }
                    result.setPixels(pixels, 0, outW, left * scale, top * scale, outW, outH)
                    onTile(++done, total)
                }
            }
            completed = true
            return result
        } finally {
            if (!completed) result.recycle()
        }
    }

    override fun close() = session.close()

    companion object {
        /** Settings file, and the prefix of the "this chip failed" entries in it. */
        const val PREFS = "settings"
        const val FAILED = "failed_"

        private const val FASTEST = "fastest"

        /** The "failed" entry of the chip being tried right now. */
        @Volatile private var testing: String? = null

        /** Call when giving up on a test: an unfinished one must not count against the chip. */
        fun abandonTest(context: Context) {
            testing?.let { context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().remove(it).apply() }
        }

        private fun installTime(context: Context) =
            context.packageManager.getPackageInfo(context.packageName, 0).lastUpdateTime

        /** The chip picked by an earlier timing, unless the app has been updated since. */
        fun saved(context: Context): Backend? {
            val value = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(FASTEST, null) ?: return null
            if (value.substringBefore(':') != installTime(context).toString()) return null
            return Backend.entries.find { it.name == value.substringAfter(':') }
        }

        /** Forget earlier results and failures, so every chip is tried again. */
        fun reset(context: Context) {
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            prefs.edit().apply { remove(FASTEST); Backend.entries.forEach { remove("$FAILED$it") } }.apply()
        }

        private const val TAG = "Upscaler"

        private const val MODEL = "real_esrgan_general_x4v3"
        private const val TILE = 128 // fixed by the model
        private const val PAD = 10
        private const val CORE = TILE - 2 * PAD
        private const val OUT = TILE * 4
    }
}
