package com.handheld.handheld_emulator

import android.content.Context
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.Settings
import android.view.WindowManager
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.zip.ZipFile

class MainActivity : FlutterActivity() {
    companion object {
        private const val PC_BRIDGE_CHANNEL = "com.handheld.handheld_emulator/pc_bridge"
    }

    private var currentOrientationMode: String = "autoSensor"

    override fun onResume() {
        super.onResume()
        applyNativeOrientation(currentOrientationMode)
    }

    private fun applyNativeOrientation(mode: String) {
        currentOrientationMode = mode
        requestedOrientation = when (mode) {
            "landscapeOnly" -> ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
            "portraitOnly" -> ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
            // SCREEN_ORIENTATION_SENSOR follows the physical gravity sensor even when
            // Android system "Portrait Lock / Auto-rotate OFF" is enabled.
            else -> ActivityInfo.SCREEN_ORIENTATION_SENSOR
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        applyNativeOrientation(currentOrientationMode)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PC_BRIDGE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getBundledCores" -> {
                        result.success(discoverBundledCores())
                    }
                    "hasAllFilesPermission" -> {
                        val granted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            Environment.isExternalStorageManager()
                        } else {
                            true
                        }
                        result.success(granted)
                    }
                    "requestAllFilesPermission" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            try {
                                val intent = Intent(
                                    Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                                    Uri.parse("package:$packageName")
                                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                startActivity(intent)
                                result.success(true)
                            } catch (_: Exception) {
                                try {
                                    val fallback = Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)
                                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                    startActivity(fallback)
                                    result.success(true)
                                } catch (_: Exception) {
                                    result.success(false)
                                }
                            }
                        } else {
                            result.success(true)
                        }
                    }
                    "isWifiConnected" -> {
                        result.success(checkWifiConnected())
                    }
                    "setNativeOrientation" -> {
                        val mode = call.argument<String>("mode") ?: "autoSensor"
                        runOnUiThread { applyNativeOrientation(mode) }
                        result.success(true)
                    }
                    "setKeepScreenOn" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        runOnUiThread {
                            if (enabled) {
                                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            } else {
                                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            }
                        }
                        result.success(true)
                    }
                    "bringToFront" -> {
                        try {
                            val intent = Intent(this, MainActivity::class.java).apply {
                                addFlags(
                                    Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or
                                        Intent.FLAG_ACTIVITY_SINGLE_TOP or
                                        Intent.FLAG_ACTIVITY_NEW_TASK
                                )
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "persistTreeUri" -> {
                        val uriStr = call.argument<String>("treeUri")
                        if (uriStr.isNullOrBlank()) {
                            result.success(null)
                            return@setMethodCallHandler
                        }
                        try {
                            val treeUri = Uri.parse(uriStr)
                            val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                            try {
                                contentResolver.takePersistableUriPermission(treeUri, flags)
                            } catch (_: Exception) {
                                try {
                                    contentResolver.takePersistableUriPermission(
                                        treeUri,
                                        Intent.FLAG_GRANT_READ_URI_PERMISSION
                                    )
                                } catch (_: Exception) {}
                            }
                            val docId = DocumentsContract.getTreeDocumentId(treeUri)
                            val parts = docId.split(":", limit = 2)
                            val decodedPath = when {
                                parts.size == 2 && parts[0].equals("primary", ignoreCase = true) ->
                                    if (parts[1].isEmpty()) "/storage/emulated/0"
                                    else "/storage/emulated/0/${parts[1]}"
                                parts.size == 2 && parts[0].isNotEmpty() ->
                                    if (parts[1].isEmpty()) "/storage/${parts[0]}"
                                    else "/storage/${parts[0]}/${parts[1]}"
                                else -> uriStr
                            }
                            result.success(decodedPath)
                        } catch (_: Exception) {
                            result.success(uriStr)
                        }
                    }
                    "scanTreeUri" -> {
                        val uriStr = call.argument<String>("treeUri")
                        val extensions = (call.argument<List<String>>("extensions") ?: emptyList())
                            .map { it.lowercase() }.toSet()
                        val destDir = call.argument<String>("destDir")
                        if (uriStr.isNullOrBlank() || destDir.isNullOrBlank()) {
                            result.success(emptyList<Map<String, String>>())
                            return@setMethodCallHandler
                        }
                        Thread {
                            val collected = mutableListOf<Map<String, String>>()
                            try {
                                val treeUri = Uri.parse(uriStr)
                                val rootDocId = DocumentsContract.getTreeDocumentId(treeUri)
                                scanSafDirectoryRecursive(
                                    treeUri = treeUri,
                                    docId = rootDocId,
                                    relPrefix = "",
                                    extensions = extensions,
                                    destRoot = File(destDir),
                                    outList = collected
                                )
                            } catch (_: Exception) {
                                // Return partial results safely
                            }
                            runOnUiThread { result.success(collected) }
                        }.start()
                    }
                    "checkInstalledPackages" -> {
                        val pkgs = call.argument<List<String>>("packages") ?: emptyList()
                        val installed = pkgs.filter { isPackageInstalled(it) }
                        result.success(installed)
                    }
                    "installApk" -> {
                        val filePath = call.argument<String>("filePath")
                        if (filePath.isNullOrBlank()) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        val apkFile = File(filePath)
                        if (!apkFile.exists()) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                                !packageManager.canRequestPackageInstalls()
                            ) {
                                val permIntent = Intent(
                                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                    Uri.parse("package:$packageName")
                                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                startActivity(permIntent)
                            }
                            val uri = FileProvider.getUriForFile(
                                this,
                                "$packageName.fileprovider",
                                apkFile
                            )
                            val installIntent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(uri, "application/vnd.android.package-archive")
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(installIntent)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "launchPackage" -> {
                        val pkg = call.argument<String>("packageName")
                        val exePath = call.argument<String>("exePath")
                        val resolution = call.argument<String>("resolution")
                        val dxWrapper = call.argument<String>("dxWrapper")
                        val box64Preset = call.argument<String>("box64Preset")
                        if (pkg.isNullOrBlank()) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        val launchIntent = packageManager.getLaunchIntentForPackage(pkg)
                        if (launchIntent == null) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        if (!exePath.isNullOrBlank()) {
                            launchIntent.putExtra("exe_path", exePath)
                        }
                        if (!resolution.isNullOrBlank()) {
                            launchIntent.putExtra("screen_size", resolution)
                        }
                        if (!dxWrapper.isNullOrBlank()) {
                            launchIntent.putExtra("dxwrapper", dxWrapper)
                        }
                        if (!box64Preset.isNullOrBlank()) {
                            launchIntent.putExtra("box64_preset", box64Preset)
                        }
                        try {
                            startActivity(launchIntent)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun scanSafDirectoryRecursive(
        treeUri: Uri,
        docId: String,
        relPrefix: String,
        extensions: Set<String>,
        destRoot: File,
        outList: MutableList<Map<String, String>>
    ) {
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, docId)
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE
        )
        contentResolver.query(childrenUri, projection, null, null, null)?.use { cursor ->
            val idIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
            val nameIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
            val mimeIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)

            while (cursor.moveToNext()) {
                val childId = if (idIdx >= 0) cursor.getString(idIdx) else continue
                val name = if (nameIdx >= 0) cursor.getString(nameIdx) ?: continue else continue
                val mime = if (mimeIdx >= 0) cursor.getString(mimeIdx) ?: "" else ""
                val childRel = if (relPrefix.isEmpty()) name else "$relPrefix/$name"

                if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                    scanSafDirectoryRecursive(treeUri, childId, childRel, extensions, destRoot, outList)
                } else {
                    val ext = name.substringAfterLast('.', "").lowercase()
                    if (extensions.isEmpty() || (ext.isNotEmpty() && extensions.contains(ext))) {
                        val docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, childId)
                        val outFile = File(destRoot, childRel)
                        outFile.parentFile?.mkdirs()
                        try {
                            if (!outFile.exists() || outFile.length() == 0L) {
                                contentResolver.openInputStream(docUri)?.use { input ->
                                    outFile.outputStream().use { output ->
                                        input.copyTo(output, bufferSize = 65536)
                                    }
                                }
                            }
                            if (outFile.exists() && outFile.length() > 0L) {
                                outList.add(
                                    mapOf(
                                        "localPath" to outFile.absolutePath,
                                        "relativePath" to childRel,
                                        "displayName" to name
                                    )
                                )
                            }
                        } catch (_: Exception) {
                            // Skip unreadable file without aborting scan
                        }
                    }
                }
            }
        }
    }

    private fun discoverBundledCores(): Map<String, String> {
        val found = mutableMapOf<String, String>()
        val prefix = "libcore_"
        val suffix = ".so"

        // 1. Check extracted nativeLibraryDir
        val nativeDir = applicationInfo.nativeLibraryDir
        if (!nativeDir.isNullOrBlank()) {
            File(nativeDir).listFiles()?.forEach { f ->
                val name = f.name
                if (name.startsWith(prefix) && name.endsWith(suffix)) {
                    val coreId = name.removePrefix(prefix).removeSuffix(suffix)
                    found[coreId] = name
                }
            }
        }

        // 2. Check base APK and Google Play AAB split APKs (for useLegacyPackaging = false)
        val apkPaths = mutableListOf<String>()
        applicationInfo.sourceDir?.let { apkPaths.add(it) }
        applicationInfo.splitSourceDirs?.let { apkPaths.addAll(it) }

        for (apkPath in apkPaths) {
            try {
                ZipFile(apkPath).use { zip ->
                    val entries = zip.entries()
                    while (entries.hasMoreElements()) {
                        val entry = entries.nextElement()
                        val entryName = entry.name
                        if (entryName.startsWith("lib/") && entryName.endsWith(suffix)) {
                            val fileName = entryName.substringAfterLast('/')
                            if (fileName.startsWith(prefix)) {
                                val coreId = fileName.removePrefix(prefix).removeSuffix(suffix)
                                found.putIfAbsent(coreId, fileName)
                            }
                        }
                    }
                }
            } catch (_: Exception) {
                // Ignore unreadable split
            }
        }
        return found
    }

    private fun isPackageInstalled(packageName: String): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                packageManager.getPackageInfo(
                    packageName,
                    PackageManager.PackageInfoFlags.of(0)
                )
            } else {
                @Suppress("DEPRECATION")
                packageManager.getPackageInfo(packageName, 0)
            }
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun checkWifiConnected(): Boolean {
        return try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                ?: return false
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                val net = cm.activeNetwork ?: return false
                val caps = cm.getNetworkCapabilities(net) ?: return false
                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
            } else {
                @Suppress("DEPRECATION")
                val info = cm.activeNetworkInfo
                @Suppress("DEPRECATION")
                info != null && info.isConnected &&
                    (info.type == ConnectivityManager.TYPE_WIFI ||
                        info.type == ConnectivityManager.TYPE_ETHERNET)
            }
        } catch (_: Exception) {
            false
        }
    }
}
