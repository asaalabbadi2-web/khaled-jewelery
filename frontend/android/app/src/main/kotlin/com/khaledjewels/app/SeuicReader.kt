package com.khaledjewels.app

import android.content.Context
import android.os.Handler
import android.os.Looper
import com.seuic.scankey.IKeyEventCallback
import com.seuic.scankey.ScanKeyService
import com.seuic.uhf.EPC
import com.seuic.uhf.IReadTagsListener
import com.seuic.uhf.UHFService
import io.flutter.plugin.common.EventChannel

/**
 * The reader read through its maker's library (ADR-111 ب1): on a Seuic reader the app opens the UHF module
 * itself and listens to its button -- pressed, the reading starts; let go, it stops -- and every tag read is
 * sent to Dart as it came (`kj/reader/sdk`), where the one reading takes it (services/reader_broadcast.dart).
 * Nothing is set in the reader's own app (UHFTool).
 *
 * Only touched after [available]: a device without the libraries never loads this class.
 * The module is powered off when the device sleeps, so it is closed when the app leaves the screen and opened
 * again when it returns (MainActivity).
 */
class SeuicReader(private val context: Context, private val events: EventChannel.EventSink) {
    private val main = Handler(Looper.getMainLooper())
    private var uhf: UHFService? = null
    private var keys: ScanKeyService? = null
    private var reading = false

    private val tags = object : IReadTagsListener {
        override fun tagsRead(list: List<EPC>?) {
            val read = list.orEmpty().map { mapOf("value" to it.getId(), "rssi" to it.rssi) }
            if (read.isNotEmpty()) main.post { events.success(mapOf("tags" to read)) }
        }
    }

    private val button = object : IKeyEventCallback.Stub() {
        override fun onKeyDown(code: Int) {
            main.post { press(code) }
        }

        override fun onKeyUp(code: Int) {
            main.post { release(code) }
        }
    }

    /** Opens the module and listens to its button; false when the module would not open. */
    fun open(): Boolean {
        val service = UHFService.getInstance(context)
        if (!service.isOpen && !service.open()) return false
        service.registerReadTags(tags)
        uhf = service
        val scanKeys = ScanKeyService.getInstance()
        scanKeys.registerCallback(button, KEYS)
        keys = scanKeys
        events.success(mapOf("state" to "open"))
        return true
    }

    private fun press(code: Int) {
        events.success(mapOf("key" to "down", "code" to code))
        if (!reading) reading = uhf?.inventoryStart() == true
    }

    private fun release(code: Int) {
        events.success(mapOf("key" to "up", "code" to code))
        if (reading) uhf?.inventoryStop()
        reading = false
    }

    fun close() {
        runCatching { if (reading) uhf?.inventoryStop() }
        reading = false
        runCatching { keys?.unregisterCallback(button) }
        keys = null
        runCatching { uhf?.unregisterReadTags(tags) }
        runCatching { uhf?.close() }
        uhf = null
    }

    companion object {
        /** The button's key codes, as the reader's own app registers them (UHFTool: «248,249», «248,250»). */
        const val KEYS = "248,249,250"

        /** The maker's libraries are on this device. */
        fun available(): Boolean = runCatching {
            Class.forName("com.seuic.uhf.UHFService")
            Class.forName("com.seuic.scankey.ScanKeyService")
        }.isSuccess
    }
}
