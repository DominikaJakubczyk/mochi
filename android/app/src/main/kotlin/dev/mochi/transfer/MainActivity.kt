package dev.mochi.transfer

import android.content.ContentValues
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.net.URLConnection

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.mochi/transfer").setMethodCallHandler { call, result ->
            when (call.method) {
                "needsLocalNetworkPermission" -> result.success(Build.VERSION.SDK_INT >= 37 && applicationInfo.targetSdkVersion >= 37)
                "publishToDownloads" -> {
                    val source = call.argument<String>("source")
                    val name = call.argument<String>("name")
                    if (source.isNullOrEmpty() || name.isNullOrEmpty()) {
                        result.error("BAD_ARGUMENTS", "Brak pliku lub nazwy", null)
                    } else {
                        Thread {
                            try {
                                if (Build.VERSION.SDK_INT < 29) throw IllegalStateException("Android 10+ required")
                                val values = ContentValues().apply {
                                    put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                                    put(MediaStore.MediaColumns.MIME_TYPE, URLConnection.guessContentTypeFromName(name) ?: "application/octet-stream")
                                    put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/Mochi")
                                    put(MediaStore.MediaColumns.IS_PENDING, 1)
                                }
                                val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                                    ?: throw IllegalStateException("Nie można utworzyć pliku w Pobranych")
                                try {
                                    FileInputStream(File(source)).use { input ->
                                        contentResolver.openOutputStream(uri, "w")!!.use { output ->
                                            input.copyTo(output, 262144)
                                        }
                                    }
                                    values.clear()
                                    values.put(MediaStore.MediaColumns.IS_PENDING, 0)
                                    contentResolver.update(uri, values, null, null)
                                    runOnUiThread { result.success(uri.toString()) }
                                } catch (e: Exception) {
                                    contentResolver.delete(uri, null, null)
                                    throw e
                                }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("SAVE_FAILED", e.message, null) }
                            }
                        }.start()
                    }
                }
                else -> result.notImplemented()
            }
        }
    }
}
