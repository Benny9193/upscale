package com.photoupscaler.app

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.FilterChip
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

class MainActivity : ComponentActivity() {
    private val model: UpscaleViewModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // The app is always dark, so ask for light status bar icons.
        val bars = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT)
        enableEdgeToEdge(bars, bars)
        if (savedInstanceState == null) receive(intent)
        setContent {
            MaterialTheme(colorScheme = darkColorScheme()) {
                Surface(Modifier.fillMaxSize()) { Screen(model) }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        receive(intent)
    }

    /** Photos shared into the app from a gallery. */
    private fun receive(intent: Intent) {
        val uris = when (intent.action) {
            Intent.ACTION_SEND -> listOfNotNull(intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java))
            Intent.ACTION_SEND_MULTIPLE -> intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
            else -> emptyList()
        }
        model.add(uris)
    }
}

@Composable
private fun Screen(model: UpscaleViewModel) {
    val context = LocalContext.current
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia()) { model.add(it) }
    // The file browser shows real file names; the photo picker hides them.
    val browser = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { model.add(it) }
    // The batch starts whether or not notifications are allowed; they only show its progress.
    val askToNotify = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { model.start() }
    fun upscale() {
        if (Build.VERSION.SDK_INT >= 33 &&
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            askToNotify.launch(Manifest.permission.POST_NOTIFICATIONS)
        } else {
            model.start()
        }
    }

    Column(
        Modifier.fillMaxSize().safeDrawingPadding().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Text("Photo Upscaler", style = MaterialTheme.typography.headlineSmall)
        Text("Runs on this phone. Nothing is uploaded.", style = MaterialTheme.typography.bodySmall)

        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button(
                onClick = { picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) },
                enabled = !model.running,
            ) { Text("Add photos") }
            OutlinedButton(onClick = { browser.launch(arrayOf("image/*")) }, enabled = !model.running) { Text("Browse files") }
            OutlinedButton(onClick = model::clear, enabled = !model.running && model.queue.isNotEmpty()) { Text("Clear") }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            for (s in listOf(2, 4)) {
                FilterChip(model.scale == s, { model.scale = s }, { Text("${s}x") }, enabled = !model.running)
            }
            FilterChip(!model.png, { model.png = false }, { Text("JPG") }, enabled = !model.running)
            FilterChip(model.png, { model.png = true }, { Text("PNG") }, enabled = !model.running)
        }
        FilterChip(model.accelerate, { model.useAccelerator(!model.accelerate) }, { Text("Use graphics/AI chip") }, enabled = !model.running)
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button(onClick = ::upscale, enabled = !model.running && model.queue.isNotEmpty()) { Text("Upscale") }
            if (model.running) OutlinedButton(onClick = model::cancel) { Text("Cancel") }
        }
        if (model.running) {
            LinearProgressIndicator({ model.progress }, Modifier.fillMaxWidth())
            if (model.timeLeft.isNotEmpty()) Text(model.timeLeft)
            Text("You can turn the screen off or use other apps.", style = MaterialTheme.typography.bodySmall)
        }
        Text(model.status)

        model.selected?.let { result ->
            // Display copies are capped so they fit the GPU's texture limit.
            val pair by produceState<Pair<Bitmap, Bitmap>?>(null, result.output) {
                value = null
                value = withContext(Dispatchers.IO) {
                    runCatching { decode(context, result.source, 9_000_000) to decode(context, result.output, 9_000_000) }.getOrNull()
                }
            }
            pair?.let { (before, after) ->
                CompareView(before, after, Modifier.fillMaxWidth().height(380.dp))
                Text("Drag to compare. Pinch to zoom.", style = MaterialTheme.typography.bodySmall)
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton(onClick = { context.startSafely(view(result.output)) }) { Text("Open") }
                OutlinedButton(onClick = { context.startSafely(share(result.output)) }) { Text("Share") }
            }
        }
        if (model.results.size > 1) {
            Text("Results", style = MaterialTheme.typography.titleSmall)
            for (result in model.results) {
                Text(
                    (if (result == model.selected) "• " else "   ") + result.name,
                    Modifier.fillMaxWidth().clickable { model.selected = result }.padding(vertical = 8.dp),
                )
            }
        }
    }
}

private fun view(uri: Uri) = Intent(Intent.ACTION_VIEW).setDataAndType(uri, "image/*")
    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)

private fun share(uri: Uri): Intent = Intent.createChooser(
    Intent(Intent.ACTION_SEND).setType("image/*").putExtra(Intent.EXTRA_STREAM, uri)
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION),
    "Share photo",
)

private fun Context.startSafely(intent: Intent) {
    runCatching { startActivity(intent) }
}
