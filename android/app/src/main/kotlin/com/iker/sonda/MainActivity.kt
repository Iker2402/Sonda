package com.iker.sonda

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

// AudioServiceActivity keeps the Flutter engine alive for background playback.
class MainActivity : AudioServiceActivity() {
    private val executor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    // Media permission for the Downloads watcher (no plugin needed).
    private val permissionRequest = 7401
    private var pendingPermission: MethodChannel.Result? = null

    private fun mediaPermissions(): Array<String> =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU)
            arrayOf(Manifest.permission.READ_MEDIA_AUDIO, Manifest.permission.READ_MEDIA_VIDEO)
        else
            arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)

    private fun hasMediaPermission(): Boolean =
        mediaPermissions().any { checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != permissionRequest) return
        val result = pendingPermission ?: return
        pendingPermission = null
        val granted = hasMediaPermission()
        // Denied and the system will not ask again: only the settings help.
        val permanent = !granted && permissions.none { shouldShowRequestPermissionRationale(it) }
        result.success(mapOf("granted" to granted, "permanent" to permanent))
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "sonda/downloads")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasPermission" -> result.success(hasMediaPermission())
                    "requestPermission" -> {
                        if (hasMediaPermission()) {
                            result.success(mapOf("granted" to true, "permanent" to false))
                        } else if (pendingPermission != null) {
                            result.error("busy", "ya se está pidiendo", null)
                        } else {
                            pendingPermission = result
                            requestPermissions(mediaPermissions(), permissionRequest)
                        }
                    }
                    "openSettings" -> {
                        startActivity(
                            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                                .setData(Uri.fromParts("package", packageName, null))
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        )
                        result.success(null)
                    }
                    "scan" -> executor.execute {
                        try {
                            val list = DownloadsScanner.scan(applicationContext)
                            mainHandler.post { result.success(list) }
                        } catch (e: Exception) {
                            mainHandler.post { result.error("scan", e.message, null) }
                        }
                    }
                    "copy" -> {
                        val uri = call.argument<String>("uri")
                        val dest = call.argument<String>("dest")
                        if (uri == null || dest == null) {
                            result.error("args", "uri/dest required", null)
                            return@setMethodCallHandler
                        }
                        executor.execute {
                            try {
                                val n = DownloadsScanner.copy(applicationContext, uri, dest)
                                mainHandler.post { result.success(n) }
                            } catch (e: Exception) {
                                mainHandler.post { result.error("copy", e.message, null) }
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "sonda/pcm")
            .setMethodCallHandler { call, result ->
                if (call.method != "decode") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val input = call.argument<String>("input")
                val output = call.argument<String>("output")
                if (input == null || output == null) {
                    result.error("args", "input/output required", null)
                    return@setMethodCallHandler
                }
                executor.execute {
                    try {
                        val rate = PcmDecoder.decode(input, output)
                        mainHandler.post { result.success(rate) }
                    } catch (e: Exception) {
                        mainHandler.post { result.error("decode", e.message, null) }
                    }
                }
            }
    }
}
