package com.photoupscaler.app

import android.graphics.Bitmap
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import kotlin.math.abs
import kotlin.math.min
import kotlin.math.roundToInt

/** One picture with a draggable divider: original on the left, upscaled on the right. Pinch to zoom. */
@Composable
fun CompareView(before: Bitmap, after: Bitmap, modifier: Modifier = Modifier) {
    var split by remember(after) { mutableFloatStateOf(0.5f) }
    var zoom by remember(after) { mutableFloatStateOf(1f) }
    var offset by remember(after) { mutableStateOf(Offset.Zero) }
    val beforeImage = remember(before) { before.asImageBitmap() }
    val afterImage = remember(after) { after.asImageBitmap() }

    Box(modifier.clipToBounds().background(Color(0xFF282828))) {
        Canvas(
            Modifier.matchParentSize().pointerInput(after) {
                awaitEachGesture {
                    val down = awaitFirstDown()
                    // Unzoomed, a drag anywhere moves the divider; zoomed, only on the divider itself.
                    var movingSplit = zoom <= 1.01f || abs(down.position.x - split * size.width) < 32.dp.toPx()
                    down.consume()
                    if (movingSplit) split = (down.position.x / size.width).coerceIn(0f, 1f)
                    while (true) {
                        val event = awaitPointerEvent()
                        val pressed = event.changes.filter { it.pressed }
                        if (pressed.isEmpty()) break
                        if (pressed.size > 1) {
                            movingSplit = false
                            zoom = (zoom * event.calculateZoom()).coerceIn(1f, 12f)
                            offset += event.calculatePan()
                        } else if (movingSplit) {
                            split = (pressed[0].position.x / size.width).coerceIn(0f, 1f)
                        } else {
                            offset += event.calculatePan()
                        }
                        val maxX = size.width * (zoom - 1) / 2
                        val maxY = size.height * (zoom - 1) / 2
                        offset = Offset(offset.x.coerceIn(-maxX, maxX), offset.y.coerceIn(-maxY, maxY))
                        event.changes.forEach { if (it.positionChanged()) it.consume() }
                    }
                }
            },
        ) {
            val fit = min(size.width / afterImage.width, size.height / afterImage.height)
            val w = afterImage.width * fit * zoom
            val h = afterImage.height * fit * zoom
            val at = IntOffset((center.x - w / 2 + offset.x).roundToInt(), (center.y - h / 2 + offset.y).roundToInt())
            val dst = IntSize(w.roundToInt(), h.roundToInt())
            val x = split * size.width
            clipRect(right = x) { drawImage(beforeImage, dstOffset = at, dstSize = dst) }
            clipRect(left = x) { drawImage(afterImage, dstOffset = at, dstSize = dst) }
            drawLine(Color.White, Offset(x, 0f), Offset(x, size.height), 2.dp.toPx())
            drawCircle(Color.White, 13.dp.toPx(), Offset(x, size.height / 2))
        }
        Text("Before", Modifier.align(Alignment.TopStart).padding(6.dp).background(Color(0xAA000000)).padding(4.dp), Color.White)
        Text("After", Modifier.align(Alignment.TopEnd).padding(6.dp).background(Color(0xAA000000)).padding(4.dp), Color.White)
    }
}
