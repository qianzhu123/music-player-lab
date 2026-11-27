package com.qianzhu.mini_player

import android.net.ConnectivityManager
import com.ryanheise.audioservice.AudioServiceActivity

import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : AudioServiceActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val connectivity = getSystemService(ConnectivityManager::class.java)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "mini_player/network")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasActiveNetwork" -> result.success(connectivity.activeNetwork != null)
                    else -> result.notImplemented()
                }
            }
    }
}
