package com.ellimate.ellimate

import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// FlutterFragmentActivity is required for fingerprint / face unlock
// (local_auth uses the AndroidX BiometricPrompt).
class MainActivity : FlutterFragmentActivity() {

    private var callChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Ongoing-call service for meetings (see CallService).
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.ellimate.ellimate/call")
        callChannel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> try {
                    CallService.start(
                        this,
                        call.argument<String>("title") ?: "Meeting",
                        call.argument<Boolean>("mic") ?: false,
                    )
                    result.success(true)
                } catch (e: Exception) {
                    // e.g. Android refused a foreground service: the call
                    // still works while the app is open.
                    result.error("start_failed", e.message, null)
                }
                "stop" -> {
                    CallService.stop(this)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
        CallService.onLeaveRequested = {
            runOnUiThread { callChannel?.invokeMethod("leave", null) }
        }
    }

    override fun onDestroy() {
        if (isFinishing) {
            CallService.onLeaveRequested = null
            CallService.stop(this)
        }
        super.onDestroy()
    }
}
