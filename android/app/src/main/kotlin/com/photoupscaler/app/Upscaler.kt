package com.photoupscaler.app

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import android.content.Context
import android.graphics.Bitmap
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Runs Real-ESRGAN general x4v3 over an image in overlapping tiles. */
class Upscaler(context: Context) : AutoCloseable {
    private val env = OrtEnvironment.getEnvironment()
    private val session: OrtSession

    init {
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
        session = OrtSession.SessionOptions().use { options ->
            options.setIntraOpNumThreads((Runtime.getRuntime().availableProcessors() / 2).coerceIn(2, 4))
            env.createSession(File(dir, "$MODEL.onnx").path, options)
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

        val tileIn = ByteBuffer.allocateDirect(3 * TILE * TILE * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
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
                    tileIn.rewind()
                    OnnxTensor.createTensor(env, tileIn, longArrayOf(1, 3, TILE.toLong(), TILE.toLong())).use { tensor ->
                        session.run(mapOf("image" to tensor)).use { out -> (out[0] as OnnxTensor).floatBuffer.get(tileOut) }
                    }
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

    private companion object {
        const val MODEL = "real_esrgan_general_x4v3"
        const val TILE = 128 // fixed by the model
        const val PAD = 10
        const val CORE = TILE - 2 * PAD
        const val OUT = TILE * 4
    }
}
