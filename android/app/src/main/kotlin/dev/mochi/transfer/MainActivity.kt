package dev.mochi.transfer

import android.Manifest
import android.app.Activity
import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.net.URLConnection
import java.net.Inet4Address
import java.net.InetAddress
import java.nio.ByteBuffer

class MainActivity : FlutterActivity() {
    private var storagePermissionResult: MethodChannel.Result? = null
    private var folderSelectionResult: MethodChannel.Result? = null
    private val storagePermissionRequestCode = 7401
    private val folderSelectionRequestCode = 7402
    private var multicastLock: WifiManager.MulticastLock? = null

    override fun onStart() {
        super.onStart()
        try {
            val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            multicastLock = wifi.createMulticastLock("Mochi discovery").apply {
                setReferenceCounted(false)
                acquire()
            }
        } catch (_: Exception) {}
    }

    override fun onStop() {
        multicastLock?.let { if (it.isHeld) it.release() }
        multicastLock = null
        super.onStop()
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == storagePermissionRequestCode) {
            storagePermissionResult?.success(grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED)
            storagePermissionResult = null
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != folderSelectionRequestCode) return
        val callback = folderSelectionResult ?: return
        folderSelectionResult = null
        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            callback.success(null)
            return
        }
        try {
            val uri = data.data!!
            val flags = data.flags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            contentResolver.takePersistableUriPermission(uri, flags)
            callback.success(uri.toString())
        } catch (e: Exception) {
            callback.error("FOLDER_ACCESS", e.message, null)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.mochi/transfer").setMethodCallHandler { call, result ->
            when (call.method) {
                "deviceName" -> {
                    val configured = if (Build.VERSION.SDK_INT >= 25) {
                        Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME)
                    } else null
                    val fallback = Build.MANUFACTURER + " " + Build.MODEL
                    result.success(configured?.trim()?.takeIf {
                        it.isNotEmpty() && !it.equals("localhost", true)
                    } ?: fallback)
                }

                "networkDetails" -> {
                    val connectivity = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
                    val link = connectivity.allNetworks.asSequence().filter { network ->
                        connectivity.getNetworkCapabilities(network)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
                    }.mapNotNull { network ->
                        connectivity.getLinkProperties(network)?.linkAddresses?.firstOrNull { it.address is Inet4Address }
                    }.firstOrNull()
                    val ipv4 = link?.address as? Inet4Address
                    val prefix = link?.prefixLength ?: 32
                    val broadcast = if (ipv4 != null && prefix in 1..30) {
                        val address = ByteBuffer.wrap(ipv4.address).int
                        val mask = -1 shl (32 - prefix)
                        InetAddress.getByAddress(ByteBuffer.allocate(4).putInt(address or mask.inv()).array()).hostAddress
                    } else ""
                    val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
                    val ssid = if (Build.VERSION.SDK_INT < 23 ||
                        checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED) {
                        try { wifi.connectionInfo.ssid?.takeUnless { it == "<unknown ssid>" } ?: "" }
                        catch (_: Exception) { "" }
                    } else ""
                    result.success(mapOf("ip" to (ipv4?.hostAddress ?: ""),
                        "broadcast" to (broadcast ?: ""),
                        "ssid" to ssid.removeSurrounding("\"")))
                }

                "needsLocalNetworkPermission" ->
                    result.success(Build.VERSION.SDK_INT >= 37 && applicationInfo.targetSdkVersion >= 37)

                "pickSaveFolder" -> {
                    if (folderSelectionResult != null) {
                        result.error("FOLDER_IN_PROGRESS", "Trwa wybór folderu", null)
                    } else {
                        folderSelectionResult = result
                        try {
                            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                            }
                            startActivityForResult(intent, folderSelectionRequestCode)
                        } catch (e: Exception) {
                            folderSelectionResult = null
                            result.error("FOLDER_ACCESS", e.message, null)
                        }
                    }
                }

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
                    val folder = call.argument<String>("treeUri") ?: ""
                    if (source.isNullOrEmpty() || name.isNullOrBlank() || name == "." || name == ".." ||
                        name.length > 255 || name.any { it.code < 32 }) {
                        result.error("BAD_ARGUMENTS", "Brak pliku lub poprawnej nazwy", null)
                    } else if (folder.isEmpty() && Build.VERSION.SDK_INT < 29 &&
                        checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED) {
                        result.error("PERMISSION_DENIED", "Brak uprawnienia do zapisu w Pobranych", null)
                    } else {
                        Thread {
                            try {
                                val saved = if (folder.isNotEmpty()) {
                                    val treeUri = Uri.parse(folder)
                                    if (contentResolver.persistedUriPermissions.none {
                                            it.uri == treeUri && it.isWritePermission
                                        }) throw IllegalStateException("Wybierz ponownie folder do zapisu")

                                    val parentId = DocumentsContract.getTreeDocumentId(treeUri)
                                    val children = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentId)
                                    val existing = mutableSetOf<String>()
                                    contentResolver.query(children, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
                                        null, null, null)?.use { cursor ->
                                        while (cursor.moveToNext()) existing.add(cursor.getString(0))
                                    }
                                    val dot = name.lastIndexOf('.')
                                    val base = if (dot > 0) name.substring(0, dot) else name
                                    val ext = if (dot > 0) name.substring(dot) else ""
                                    var candidate = name
                                    var index = 1
                                    while (existing.contains(candidate)) {
                                        candidate = "$base ($index)$ext"
                                        index++
                                    }
                                    val parent = DocumentsContract.buildDocumentUriUsingTree(treeUri, parentId)
                                    val mime = URLConnection.guessContentTypeFromName(name) ?: "application/octet-stream"
                                    val uri = DocumentsContract.createDocument(contentResolver, parent, mime, candidate)
                                        ?: throw IllegalStateException("Nie można utworzyć pliku w wybranym folderze")
                                    try {
                                        FileInputStream(File(source)).use { input ->
                                            contentResolver.openOutputStream(uri, "w")!!.use { output ->
                                                input.copyTo(output, 262144)
                                            }
                                        }
                                        uri.toString()
                                    } catch (e: Exception) {
                                        DocumentsContract.deleteDocument(contentResolver, uri)
                                        throw e
                                    }
                                } else if (Build.VERSION.SDK_INT >= 29) {
                                    val values = ContentValues().apply {
                                        put(MediaStore.MediaColumns.MIME_TYPE, URLConnection.guessContentTypeFromName(name) ?: "application/octet-stream")
                                        put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/Mochi")
                                        put(MediaStore.MediaColumns.IS_PENDING, 1)
                                    }
                                    val dot = name.lastIndexOf('.')
                                    val base = if (dot > 0) name.substring(0, dot) else name
                                    val ext = if (dot > 0) name.substring(dot) else ""
                                    var created: Uri? = null
                                    for (index in 0..99) {
                                        val candidate = if (index == 0) name else "$base ($index)$ext"
                                        values.put(MediaStore.MediaColumns.DISPLAY_NAME, candidate)
                                        created = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                                        if (created != null) break
                                    }
                                    val uri = created ?: throw IllegalStateException("Nie można utworzyć pliku w Pobranych")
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
                                        val dot = name.lastIndexOf('.')
                                        val base = if (dot > 0) name.substring(0, dot) else name
                                        val ext = if (dot > 0) name.substring(dot) else ""
                                        var index = 0
                                        var target: File
                                        do {
                                            val nextName = if (index == 0) name else "$base ($index)$ext"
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
