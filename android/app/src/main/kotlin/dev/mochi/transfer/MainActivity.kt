package dev.mochi.transfer

import android.Manifest
import android.content.ContentValues
import android.content.pm.PackageManager
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.net.URLConnection

class MainActivity : FlutterActivity() {
    private var storagePermissionResult: MethodChannel.Result? = null
    private val storagePermissionRequestCode = 7401

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == storagePermissionRequestCode) {
            storagePermissionResult?.success(grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED)
            storagePermissionResult = null
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.mochi/transfer").setMethodCallHandler { call, result ->
            when (call.method) {
                "deviceName" -> result.success(Build.MODEL)

                "needsLocalNetworkPermission" ->
                    result.success(Build.VERSION.SDK_INT >= 37 && applicationInfo.targetSdkVersion >= 37)

                "ensureDownloadPermission" -> {
                    if (Build.VERSION.SDK_INT >= 29 || checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED) {
                        result.success(true)
                    } else if (storagePermissionResult != null) {
                        result.error("PERMISSION_IN_PROGRESS", "Trwa sprawdzanie uprawnienia", null)
                    } else {
                        storagePermissionResult = result
                        requestPermissions(arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE), storagePermissionRequestCode)
                    }
                }

                "publishToDownloads" -> {
                    val source = call.argument<String>("source")
                    val name = call.argument<String>("name")?.replace('\\', '/')?.substringAfterLast('/')
                    if (source.isNullOrEmpty() || name.isNullOrBlank() || name == "." || name == ".." || name.length > 255) {
                        result.error("BAD_ARGUMENTS", "Brak pliku lub poprawnej nazwy", null)
                    } else if (Build.VERSION.SDK_INT < 29 &&
                        checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED
                    ) {
                        result.error("PERMISSION_DENIED", "Brak uprawnienia do zapisu w Pobranych", null)
                    } else {
                        Thread {
                            try {
                                val saved = if (Build.VERSION.SDK_INT >= 29) {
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
                                        uri.toString()
                                    } catch (e: Exception) {
                                        contentResolver.delete(uri, null, null)
                                        throw e
                                    }
                                } else {
                                    val directory = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS), "Mochi")
                                    if (!directory.exists() && !directory.mkdirs()) {
                                        throw IllegalStateException("Nie można utworzyć folderu Pobrane/Mochi")
                                    }
                                    val temporary = File.createTempFile(".mochi-", ".part", directory)
                                    try {
                                        FileInputStream(File(source)).use { input ->
                                            FileOutputStream(temporary).use { output ->
                                                input.copyTo(output, 262144)
                                            }
                                        }
                                        val extensionIndex = name.lastIndexOf('.')
                                        val base = if (extensionIndex > 0) name.substring(0, extensionIndex) else name
                                        val extension = if (extensionIndex > 0) name.substring(extensionIndex) else ""
                                        var index = 0
                                        var target: File
                                        do {
                                            val nextName = if (index == 0) name else "$base ($index)$extension"
                                            target = File(directory, nextName)
                                            index++
                                        } while (target.exists())
                                        if (!temporary.renameTo(target)) {
                                            throw IllegalStateException("Nie można zapisać odebranego pliku")
                                        }
                                        target.absolutePath
                                    } finally {
                                        if (temporary.exists()) temporary.delete()
                                    }
                                }
                                runOnUiThread { result.success(saved) }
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
