package com.mattxgong.hypatia

import android.content.Context
import android.net.wifi.WifiManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    /** Held while looking for the computer with mDNS (desktop_discovery.dart). */
    private val multicastLock by lazy {
        (applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager)
            .createMulticastLock("hypatia-discovery")
            .apply { setReferenceCounted(false) }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // services/mobile_uploads.dart
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "hypatia/upload_service")
            .setMethodCallHandler { call, result ->
                val text = call.argument<String>("text") ?: ""
                when (call.method) {
                    "start" -> UploadService.start(applicationContext, text)
                    "update" -> UploadService.update(
                        applicationContext,
                        text,
                        call.argument<Int>("progress") ?: -1,
                    )
                    "stop" -> UploadService.stop(applicationContext)
                    else -> {
                        result.notImplemented()
                        return@setMethodCallHandler
                    }
                }
                result.success(null)
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "hypatia/multicast")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "acquire" -> multicastLock.acquire()
                    "release" -> if (multicastLock.isHeld) multicastLock.release()
                    else -> {
                        result.notImplemented()
                        return@setMethodCallHandler
                    }
                }
                result.success(null)
            }
    }
}
