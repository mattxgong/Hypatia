package com.mattxgong.hypatia

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // services/upload_keep_alive.dart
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
    }
}
