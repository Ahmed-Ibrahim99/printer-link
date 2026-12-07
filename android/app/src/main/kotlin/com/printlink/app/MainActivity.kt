package com.printlink.app

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private var usb: UsbPrinterPlugin? = null
    private var net: NetPlugin? = null
    private var share: MethodChannel? = null
    private val pending = mutableListOf<Map<String, String>>()
    private val io = Executors.newSingleThreadExecutor()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        usb = UsbPrinterPlugin(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        net = NetPlugin(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        share = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "printlink/share").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "takeSharedFiles" -> {
                        val copy = synchronized(pending) { pending.toList().also { pending.clear() } }
                        result.success(copy)
                    }
                    "saveToDownloads" -> {
                        val path = call.argument<String>("path")!!
                        val name = call.argument<String>("name")!!
                        val mime = call.argument<String>("mime") ?: "application/octet-stream"
                        io.execute {
                            try {
                                val uri = saveToDownloads(File(path), name, mime)
                                runOnUiThread { result.success(uri) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("SAVE_FAILED", e.message, null) }
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
        handleShare(intent, notify = true)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        usb?.onUsbIntent(intent)
        handleShare(intent, notify = true)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        usb?.dispose()
        usb = null
        net?.dispose()
        net = null
        share?.setMethodCallHandler(null)
        share = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    /** Copies files shared to the app (ACTION_SEND / ACTION_VIEW) into the cache. */
    private fun handleShare(intent: Intent?, notify: Boolean) {
        if (intent == null) return
        val uris = mutableListOf<Uri>()
        when (intent.action) {
            Intent.ACTION_VIEW -> intent.data?.let { uris.add(it) }
            Intent.ACTION_SEND -> intent.streamUri()?.let { uris.add(it) }
            Intent.ACTION_SEND_MULTIPLE -> uris.addAll(intent.streamUris())
            else -> return
        }
        if (uris.isEmpty()) return
        // consume the intent so a configuration change does not import twice
        intent.action = Intent.ACTION_MAIN
        val type = intent.type
        io.execute {
            val out = mutableListOf<Map<String, String>>()
            val dir = File(cacheDir, "shared").apply { mkdirs() }
            for (uri in uris) {
                try {
                    val name = displayName(uri) ?: "shared_${System.currentTimeMillis()}"
                    val safe = name.replace(Regex("[^A-Za-z0-9._-]"), "_")
                    val f = File(dir, "${System.nanoTime()}_$safe")
                    val input = contentResolver.openInputStream(uri) ?: continue
                    input.use { i -> f.outputStream().use { o -> i.copyTo(o) } }
                    val mime = contentResolver.getType(uri) ?: type ?: ""
                    out.add(mapOf("path" to f.absolutePath, "name" to name, "mime" to mime))
                } catch (_: Exception) {
                }
            }
            if (out.isEmpty()) return@execute
            synchronized(pending) { pending.addAll(out) }
            if (notify) runOnUiThread { share?.invokeMethod("filesShared", null) }
        }
    }

    /** Copies [src] into the public Downloads/PrintLink folder (MediaStore). */
    private fun saveToDownloads(src: File, name: String, mime: String): String {
        if (Build.VERSION.SDK_INT >= 29) {
            val values = android.content.ContentValues().apply {
                put(android.provider.MediaStore.MediaColumns.DISPLAY_NAME, name)
                put(android.provider.MediaStore.MediaColumns.MIME_TYPE, mime)
                put(android.provider.MediaStore.MediaColumns.RELATIVE_PATH, "Download/PrintLink")
                put(android.provider.MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val resolver = contentResolver
            val uri = resolver.insert(android.provider.MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("Could not create the file")
            resolver.openOutputStream(uri)?.use { out -> src.inputStream().use { it.copyTo(out) } }
            values.clear()
            values.put(android.provider.MediaStore.MediaColumns.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
            return "Download/PrintLink/$name"
        } else {
            // Before Android 10 a public folder needs a storage permission;
            // use the app's own Downloads folder instead.
            val dir = File(getExternalFilesDir(android.os.Environment.DIRECTORY_DOWNLOADS), "PrintLink").apply { mkdirs() }
            val dst = File(dir, name)
            src.copyTo(dst, overwrite = true)
            return dst.absolutePath
        }
    }

    private fun displayName(uri: Uri): String? = try {
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0) else null
        } ?: uri.lastPathSegment
    } catch (_: Exception) {
        uri.lastPathSegment
    }

    private fun Intent.streamUri(): Uri? =
        if (Build.VERSION.SDK_INT >= 33) getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        else @Suppress("DEPRECATION") getParcelableExtra(Intent.EXTRA_STREAM)

    private fun Intent.streamUris(): List<Uri> =
        (if (Build.VERSION.SDK_INT >= 33) getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
        else @Suppress("DEPRECATION") getParcelableArrayListExtra(Intent.EXTRA_STREAM)) ?: emptyList()
}
