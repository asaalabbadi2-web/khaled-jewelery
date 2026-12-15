package com.khaledjewels.app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/**
 * The reader app (the owner, 3 Dec 2026: «نريد تطبيق خاص بالقارئ»), stage م1: the handheld's own send mode
 * Broadcast, heard. Its reader service sends each value it reads as a broadcast -- an action, and the value
 * in one of its extras -- instead of typing it into the focused field (send mode Focus, the browser's only
 * way). The action and the extra are the reader's settings, said on the device and sent here by Dart
 * (services/reader_broadcast.dart); every broadcast of that action is passed on, its value as it came, or,
 * when the extra named holds none, the names of the extras it did hold -- so the right one can be found.
 * The value is read in Dart, by the one reading (widgets/reader_capture.dart), never here.
 *
 * Or its maker's library (ADR-111, `kj/reader/sdk`): the app opens the reader itself through the first driver whose
 * library is on the device ([ReaderDrivers]; ب4), closed when the app leaves the screen and opened again when it
 * returns.
 */
class MainActivity : FlutterActivity() {
    private var receiver: BroadcastReceiver? = null
    private var sdkSink: EventChannel.EventSink? = null
    private var driver: ReaderDriver? = null
    private var sdkPower: Int = 33

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "kj/reader/broadcast").setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    val args = arguments as? Map<*, *>
                    val action = (args?.get("action") as? String)?.trim().orEmpty()
                    val extra = (args?.get("extra") as? String)?.trim().orEmpty()
                    if (action.isEmpty()) {
                        events.error("no_action", "the reader's broadcast action is not set", null)
                        return
                    }
                    stopHearing()
                    val heard = object : BroadcastReceiver() {
                        override fun onReceive(context: Context, intent: Intent) {
                            val bundle = intent.extras
                            val value: String? = when (val raw = bundle?.get(extra)) {
                                is String -> raw
                                is ByteArray -> String(raw, Charsets.UTF_8)
                                is Array<*> -> raw.filterIsInstance<String>().joinToString("\n")
                                is ArrayList<*> -> raw.filterIsInstance<String>().joinToString("\n")
                                else -> null
                            }
                            events.success(
                                mapOf(
                                    "value" to value,
                                    "keys" to (bundle?.keySet()?.toList() ?: emptyList<String>()),
                                )
                            )
                        }
                    }
                    val filter = IntentFilter(action)
                    // Android 13+: a receiver of another app's broadcasts says so (the reader's service is not us).
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        registerReceiver(heard, filter, Context.RECEIVER_EXPORTED)
                    } else {
                        @Suppress("UnspecifiedRegisterReceiverFlag")
                        registerReceiver(heard, filter)
                    }
                    receiver = heard
                }

                override fun onCancel(arguments: Any?) {
                    stopHearing()
                }
            }
        )
        // ADR-112 م4ب: the reader app updated from the shop's server -- its fingerprints and the installer
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kj/app/update").setMethodCallHandler(AppUpdater(this))
        // the count's tones, as the browser made them (the owner, 13 Dec 2026: «التطبيق لا يصدر اصوات في الجرد»)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kj/scan/tone").setMethodCallHandler(ScanTones(this))
        // ب3: Dart starts the reading for the screen shown, at its power, once the button is pressed
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kj/reader/sdk-control").setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    val power = (call.argument<Number>("power"))?.toInt() ?: sdkPower
                    result.success(driver?.start(power) ?: false)
                }
                // ب5: the count screen's own button -- a reading with the reader's button not held, and its end
                "latch" -> {
                    val power = (call.argument<Number>("power"))?.toInt() ?: sdkPower
                    result.success(driver?.latch(power) ?: false)
                }
                "stop" -> {
                    driver?.stop()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "kj/reader/sdk").setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    sdkSink = events
                    if (ReaderDrivers.forDevice(this@MainActivity, events) == null) {
                        sdkSink = null
                        events.error("sdk_missing", "no reader library this app knows is on this device", null)
                        return
                    }
                    sdkPower = ((arguments as? Map<*, *>)?.get("power") as? Number)?.toInt() ?: 33
                    openReader()
                }

                override fun onCancel(arguments: Any?) {
                    closeReader()
                    sdkSink = null
                }
            }
        )
    }

    private fun openReader() {
        val events = sdkSink ?: return
        if (driver != null) return
        val reader = ReaderDrivers.forDevice(this, events) ?: return
        val opened = runCatching { reader.open(sdkPower) }.getOrDefault(false)
        if (opened) {
            driver = reader
        } else {
            runCatching { reader.close() }
            events.error("open_failed", "the reader's module would not open", null)
        }
    }

    private fun closeReader() {
        driver?.close()
        driver = null
    }

    override fun onResume() {
        super.onResume()
        openReader()
    }

    override fun onPause() {
        closeReader()
        super.onPause()
    }

    private fun stopHearing() {
        receiver?.let { runCatching { unregisterReceiver(it) } }
        receiver = null
    }

    override fun onDestroy() {
        stopHearing()
        closeReader()
        super.onDestroy()
    }
}
