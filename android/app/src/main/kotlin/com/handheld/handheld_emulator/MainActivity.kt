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
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.WindowManager
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.zip.ZipFile

class MainActivity : FlutterActivity() {
    companion object {
        private const val PC_BRIDGE_CHANNEL = "com.handheld.handheld_emulator/pc_bridge"
        private const val GAMEPAD_EVENTS_CHANNEL = "com.handheld.handheld_emulator/gamepad_events"
    }

    private var currentOrientationMode: String = "autoSensor"
    private var gamepadEventSink: EventChannel.EventSink? = null
    private var gamepadCaptureEnabled: Boolean = false
    // Per-device state (keyed by MotionEvent/KeyEvent deviceId) so one controller's
    // neutral/release event can never cancel a button held on another controller.
    private val keyButtonStates = mutableMapOf<Int, MutableMap<String, Boolean>>()
    private val axisButtonStates = mutableMapOf<Int, MutableMap<String, Boolean>>()
    private val stickStates = mutableMapOf<Int, IntArray>()
    private val deviceNames = mutableMapOf<Int, String>()

    override fun onResume() {
        super.onResume()
        applyNativeOrientation(currentOrientationMode)
    }

    override fun onPause() {
        super.onPause()
        releaseAllGamepadState()
    }

    /** True when any device currently holds [button] (digital key or digital axis/hat). */
    private fun isButtonHeldByAnyDevice(button: String): Boolean {
        for (m in keyButtonStates.values) if (m[button] == true) return true
        for (m in axisButtonStates.values) if (m[button] == true) return true
        return false
    }

    /**
     * Updates one device's state for [button] in [store] and emits a button event only when
     * the aggregated (any-device) state of the button actually changes.
     */
    private fun updateButtonState(
        store: MutableMap<Int, MutableMap<String, Boolean>>,
        deviceId: Int,
        button: String,
        pressed: Boolean,
        keyCode: Int,
        label: String,
        deviceName: String
    ) {
        val before = isButtonHeldByAnyDevice(button)
        val perDevice = store.getOrPut(deviceId) { mutableMapOf() }
        if (pressed) perDevice[button] = true else perDevice.remove(button)
        if (perDevice.isEmpty()) store.remove(deviceId)
        val after = isButtonHeldByAnyDevice(button)
        if (before != after) {
            emitGamepadEvent(
                button = button,
                down = after,
                keyCode = keyCode,
                label = label,
                deviceName = deviceName
            )
        }
    }

    private fun releaseAllGamepadState() {
        val held = mutableSetOf<String>()
        for (m in keyButtonStates.values) held.addAll(m.filterValues { it }.keys)
        for (m in axisButtonStates.values) held.addAll(m.filterValues { it }.keys)
        val hadSticks = stickStates.values.any { s -> s.any { it != 0 } }
        keyButtonStates.clear()
        axisButtonStates.clear()
        val stickDevices = stickStates.filterValues { s -> s.any { it != 0 } }.keys.toList()
        stickStates.clear()
        for (btn in held) {
            emitGamepadEvent(
                button = btn,
                down = false,
                keyCode = -1,
                label = "RELEASE_${btn.uppercase()}",
                deviceName = "Gamepad"
            )
        }
        if (hadSticks) {
            for (id in stickDevices) {
                emitAnalogEvent(id, deviceNames[id] ?: "Gamepad", 0, 0, 0, 0)
            }
        }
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

    private fun mapKeyCodeToGamepadButton(keyCode: Int, isGamepadSource: Boolean): String? {
        return when (keyCode) {
            KeyEvent.KEYCODE_BUTTON_A, KeyEvent.KEYCODE_BUTTON_1 -> "a"
            KeyEvent.KEYCODE_BUTTON_B, KeyEvent.KEYCODE_BUTTON_2 -> "b"
            KeyEvent.KEYCODE_BUTTON_X, KeyEvent.KEYCODE_BUTTON_3 -> "x"
            KeyEvent.KEYCODE_BUTTON_Y, KeyEvent.KEYCODE_BUTTON_4 -> "y"
            KeyEvent.KEYCODE_BUTTON_L1, KeyEvent.KEYCODE_BUTTON_5 -> "l"
            KeyEvent.KEYCODE_BUTTON_R1, KeyEvent.KEYCODE_BUTTON_6 -> "r"
            KeyEvent.KEYCODE_BUTTON_L2, KeyEvent.KEYCODE_BUTTON_7 -> "l2"
            KeyEvent.KEYCODE_BUTTON_R2, KeyEvent.KEYCODE_BUTTON_8 -> "r2"
            KeyEvent.KEYCODE_BUTTON_SELECT, KeyEvent.KEYCODE_BUTTON_9 -> "select"
            KeyEvent.KEYCODE_BUTTON_START, KeyEvent.KEYCODE_BUTTON_10 -> "start"
            KeyEvent.KEYCODE_BUTTON_THUMBL, KeyEvent.KEYCODE_BUTTON_11 -> "l3"
            KeyEvent.KEYCODE_BUTTON_THUMBR, KeyEvent.KEYCODE_BUTTON_12 -> "r3"
            KeyEvent.KEYCODE_DPAD_UP -> if (isGamepadSource) "up" else null
            KeyEvent.KEYCODE_DPAD_DOWN -> if (isGamepadSource) "down" else null
            KeyEvent.KEYCODE_DPAD_LEFT -> if (isGamepadSource) "left" else null
            KeyEvent.KEYCODE_DPAD_RIGHT -> if (isGamepadSource) "right" else null
            else -> null
        }
    }

    private fun emitGamepadEvent(
        button: String,
        down: Boolean,
        keyCode: Int,
        label: String,
        deviceName: String
    ) {
        val sink = gamepadEventSink ?: return
        runOnUiThread {
            sink.success(
                mapOf(
                    "type" to "button",
                    "button" to button,
                    "down" to down,
                    "keyCode" to keyCode,
                    "label" to label,
                    "deviceName" to deviceName
                )
            )
        }
    }

    private fun emitAnalogEvent(
        deviceId: Int,
        deviceName: String,
        lx: Int,
        ly: Int,
        rx: Int,
        ry: Int
    ) {
        val sink = gamepadEventSink ?: return
        runOnUiThread {
            sink.success(
                mapOf(
                    "type" to "analog",
                    "deviceId" to deviceId,
                    "deviceName" to deviceName,
                    "lx" to lx,
                    "ly" to ly,
                    "rx" to rx,
                    "ry" to ry
                )
            )
        }
    }

    /** Applies a 0.08 radial-free (per-axis) deadzone and rescales to -32767..32767. */
    private fun scaleAxis(value: Float): Int {
        val dz = 0.08f
        val mag = kotlin.math.abs(value)
        if (mag <= dz) return 0
        val scaled = ((mag - dz) / (1f - dz)).coerceIn(0f, 1f)
        val out = (scaled * 32767f).toInt()
        return if (value < 0f) -out else out
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        val src = event.source
        val isGamepadSource = (src and InputDevice.SOURCE_GAMEPAD) == InputDevice.SOURCE_GAMEPAD ||
            (src and InputDevice.SOURCE_JOYSTICK) == InputDevice.SOURCE_JOYSTICK
        val mapped = mapKeyCodeToGamepadButton(event.keyCode, isGamepadSource)
        if (mapped != null) {
            val isDown = event.action == KeyEvent.ACTION_DOWN
            val isUp = event.action == KeyEvent.ACTION_UP
            if ((isDown && event.repeatCount == 0) || isUp) {
                val devName = event.device?.name ?: "Gamepad"
                deviceNames[event.deviceId] = devName
                updateButtonState(
                    store = keyButtonStates,
                    deviceId = event.deviceId,
                    button = mapped,
                    pressed = isDown,
                    keyCode = event.keyCode,
                    label = KeyEvent.keyCodeToString(event.keyCode),
                    deviceName = devName
                )
            }
            if (gamepadCaptureEnabled) {
                return true
            }
        }
        return super.dispatchKeyEvent(event)
    }

    override fun dispatchGenericMotionEvent(event: MotionEvent): Boolean {
        val src = event.source
        val isJoystick = (src and InputDevice.SOURCE_JOYSTICK) == InputDevice.SOURCE_JOYSTICK ||
            (src and InputDevice.SOURCE_GAMEPAD) == InputDevice.SOURCE_GAMEPAD
        if (isJoystick && event.action == MotionEvent.ACTION_MOVE) {
            val deviceId = event.deviceId
            val dev = event.device
            val devName = dev?.name ?: "Gamepad"
            deviceNames[deviceId] = devName
            val hatX = event.getAxisValue(MotionEvent.AXIS_HAT_X)
            val hatY = event.getAxisValue(MotionEvent.AXIS_HAT_Y)
            val lTrig = maxOf(
                event.getAxisValue(MotionEvent.AXIS_LTRIGGER),
                event.getAxisValue(MotionEvent.AXIS_BRAKE)
            )
            val rTrig = maxOf(
                event.getAxisValue(MotionEvent.AXIS_RTRIGGER),
                event.getAxisValue(MotionEvent.AXIS_GAS)
            )

            // Digital buttons: hat + analog triggers only. Sticks are reported as analog
            // events; the Dart side decides whether to derive a D-pad from the left stick.
            val updates = mapOf(
                "left" to (hatX < -0.5f),
                "right" to (hatX > 0.5f),
                "up" to (hatY < -0.5f),
                "down" to (hatY > 0.5f),
                "l2" to (lTrig > 0.35f),
                "r2" to (rTrig > 0.35f)
            )
            for ((btn, pressed) in updates) {
                val prev = axisButtonStates[deviceId]?.get(btn) ?: false
                if (prev != pressed) {
                    updateButtonState(
                        store = axisButtonStates,
                        deviceId = deviceId,
                        button = btn,
                        pressed = pressed,
                        keyCode = -1,
                        label = "AXIS_${btn.uppercase()}",
                        deviceName = devName
                    )
                }
            }

            // Analog sticks. Right stick is AXIS_Z/AXIS_RZ on standard Android mappings
            // (Logitech F310, Xbox, DualShock 4...); fall back to AXIS_RX/AXIS_RY when the
            // device does not expose Z/RZ but exposes RX/RY.
            val hasZ = dev?.getMotionRange(MotionEvent.AXIS_Z, event.source) != null &&
                dev.getMotionRange(MotionEvent.AXIS_RZ, event.source) != null
            val hasRxRy = dev?.getMotionRange(MotionEvent.AXIS_RX, event.source) != null &&
                dev.getMotionRange(MotionEvent.AXIS_RY, event.source) != null
            val useRxRy = !hasZ && hasRxRy
            val rawRx = event.getAxisValue(if (useRxRy) MotionEvent.AXIS_RX else MotionEvent.AXIS_Z)
            val rawRy = event.getAxisValue(if (useRxRy) MotionEvent.AXIS_RY else MotionEvent.AXIS_RZ)
            val cur = intArrayOf(
                scaleAxis(event.getAxisValue(MotionEvent.AXIS_X)),
                scaleAxis(event.getAxisValue(MotionEvent.AXIS_Y)),
                scaleAxis(rawRx),
                scaleAxis(rawRy)
            )
            val prevSticks = stickStates[deviceId] ?: IntArray(4)
            if (!cur.contentEquals(prevSticks)) {
                if (cur.all { it == 0 }) stickStates.remove(deviceId) else stickStates[deviceId] = cur
                emitAnalogEvent(deviceId, devName, cur[0], cur[1], cur[2], cur[3])
            }

            if (gamepadCaptureEnabled) {
                return true
            }
        }
        return super.dispatchGenericMotionEvent(event)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        applyNativeOrientation(currentOrientationMode)

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, GAMEPAD_EVENTS_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    gamepadEventSink = events
                    keyButtonStates.clear()
                    axisButtonStates.clear()
                    stickStates.clear()
                }

                override fun onCancel(arguments: Any?) {
                    gamepadEventSink = null
                    keyButtonStates.clear()
                    axisButtonStates.clear()
                    stickStates.clear()
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PC_BRIDGE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setGamepadCapture" -> {
                        gamepadCaptureEnabled = call.argument<Boolean>("enabled") ?: false
                        if (!gamepadCaptureEnabled) {
                            releaseAllGamepadState()
                        }
                        result.success(true)
                    }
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
                        // Verify the downloaded APK before handing it to the system installer:
                        // it must parse, carry a signing certificate, and (when the caller knows
                        // which runtime it expects) match the expected package name.
                        val expectedPackage = call.argument<String>("expectedPackage")
                        val archiveInfo = try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                                packageManager.getPackageArchiveInfo(
                                    apkFile.absolutePath,
                                    PackageManager.GET_SIGNING_CERTIFICATES
                                )
                            } else {
                                @Suppress("DEPRECATION")
                                packageManager.getPackageArchiveInfo(
                                    apkFile.absolutePath,
                                    PackageManager.GET_SIGNATURES
                                )
                            }
                        } catch (_: Exception) {
                            null
                        }
                        val hasSigner = archiveInfo != null && (
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                                val si = archiveInfo.signingInfo
                                si != null && (
                                    if (si.hasMultipleSigners()) si.apkContentsSigners.isNotEmpty()
                                    else si.signingCertificateHistory?.isNotEmpty() == true
                                )
                            } else {
                                @Suppress("DEPRECATION")
                                archiveInfo.signatures?.isNotEmpty() == true
                            }
                        )
                        if (archiveInfo == null || !hasSigner ||
                            (!expectedPackage.isNullOrBlank() && archiveInfo.packageName != expectedPackage)
                        ) {
                            result.error(
                                "APK_VERIFY_FAILED",
                                "APK 驗證失敗：檔案損毀、未簽章或套件名稱不符（預期 ${expectedPackage ?: "任意"}，實際 ${archiveInfo?.packageName}）",
                                null
                            )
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
