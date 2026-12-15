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
import kotlin.concurrent.thread

/**
 * The reader read through its maker's library (ADR-111 ب1): on a Seuic reader the app opens the UHF module
 * itself and listens to its button -- pressed, the reading starts; let go, it stops -- and every tag read is
 * sent to Dart as it came (`kj/reader/sdk`), where the one reading takes it (services/reader_broadcast.dart).
 * Nothing is set in the reader's own app (UHFTool).
 *
 * Only touched after [available]: a device without the libraries never loads this class.
 * The module is powered off when the device sleeps, so it is closed when the app leaves the screen and opened
 * again when it returns (MainActivity).
 *
 * ب2: on every open the app sets the reading itself -- the power this device chose, and the preset for many
 * tags at once (session S1, target A, TagFocus), the one UHFTool calls «Read multiple labels completely» -- and
 * says what the reader then reads with, as it reports it: its power, region and module.
 *
 * ب3: the button no longer starts the reading itself. Pressed, it is told to Dart, which starts it ([start]) for
 * the screen shown at that screen's power -- or not at all when no reader screen is shown. Let go, the reading
 * stops here at once; a start that arrives after the button was let go is not obeyed.
 *
 * ب5: the count screen starts a reading itself, the button not held ([latch]), and stops it ([stop]); the
 * button pressed meanwhile ends it and reads as it always does.
 *
 * ب4: Seuic's driver, one of [ReaderDrivers] -- the app above it names no maker; the maker and power range are
 * said on opening, as facts.
 */
class SeuicReader(private val context: Context, private val events: EventChannel.EventSink) : ReaderDriver {
    private val main = Handler(Looper.getMainLooper())
    private var uhf: UHFService? = null
    private var keys: ScanKeyService? = null
    private var reading = false
    private var held = false
    private var latched = false
    private var power: Int? = null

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

    /** Opens the module at [power] dBm and listens to its button; false when the module would not open. */
    override fun open(power: Int): Boolean {
        val service = UHFService.getInstance(context)
        if (!service.isOpen && !service.open()) return false
        if (power in MIN_POWER..MAX_POWER && runCatching { service.setPower(power) }.getOrDefault(false)) {
            this.power = power
        }
        runCatching {
            service.setParameters(UHFService.PARAMETER_INVENTORY_SESSION, SESSION_S1)
            service.setParameters(UHFService.PARAMETER_INVENTORY_SESSION_TARGET, TARGET_A)
            service.setParameters(UHFService.PARAMETER_EXTENSIONS_TAGFOCUS, ON)
        }
        service.registerReadTags(tags)
        uhf = service
        val scanKeys = ScanKeyService.getInstance()
        scanKeys.registerCallback(button, KEYS)
        keys = scanKeys
        events.success(
            mapOf(
                "state" to "open",
                "maker" to MAKER,
                "power" to runCatching { service.power }.getOrNull(),
                "minPower" to MIN_POWER,
                "maxPower" to MAX_POWER,
            )
        )
        // The region asked the instant the module opened came back FCC, ETSI, then CHINA1 (the shop, 5 Dec 2026):
        // the module was still restoring its saved settings. Asked once it has settled, off the main thread.
        thread {
            Thread.sleep(SETTLE_MS)
            val open = uhf ?: return@thread
            val facts = mapOf(
                "region" to runCatching { open.region }.getOrNull(),
                "firmware" to runCatching { open.firmwareVersion }.getOrNull(),
            )
            main.post { if (uhf != null) events.success(mapOf("facts" to facts)) }
        }
        return true
    }

    private fun press(code: Int) {
        // a reading started from the screen ends at the button: from here the button reads as it always does
        if (latched) endLatched()
        held = true
        events.success(mapOf("key" to "down", "code" to code))
    }

    /** Dart's answer to a press: read at [power] dBm while the button is still held. */
    override fun start(power: Int): Boolean {
        val service = uhf ?: return false
        if (!held || reading) return reading
        if (power in MIN_POWER..MAX_POWER && power != this.power &&
            runCatching { service.setPower(power) }.getOrDefault(false)
        ) {
            this.power = power
        }
        reading = service.inventoryStart()
        return reading
    }

    /** The screen's own start (ب5): read at [power] dBm without the button held, until [stop] or the button. */
    override fun latch(power: Int): Boolean {
        val service = uhf ?: return false
        if (held || latched) return reading
        if (power in MIN_POWER..MAX_POWER && power != this.power &&
            runCatching { service.setPower(power) }.getOrDefault(false)
        ) {
            this.power = power
        }
        reading = service.inventoryStart()
        latched = reading
        if (latched) events.success(mapOf("latched" to true))
        return reading
    }

    /** The screen's stop (ب5): a reading it started ends; a press of the button is not touched. */
    override fun stop() {
        if (latched) endLatched()
    }

    private fun endLatched() {
        if (reading) runCatching { uhf?.inventoryStop() }
        reading = false
        latched = false
        events.success(mapOf("latched" to false))
    }

    private fun release(code: Int) {
        held = false
        // stopped first: one piece takes the nearest tag of the press when it hears the button let go
        if (reading) uhf?.inventoryStop()
        reading = false
        events.success(mapOf("key" to "up", "code" to code))
    }

    override fun close() {
        runCatching { if (reading) uhf?.inventoryStop() }
        reading = false
        held = false
        if (latched) {
            latched = false
            runCatching { events.success(mapOf("latched" to false)) }
        }
        runCatching { keys?.unregisterCallback(button) }
        keys = null
        runCatching { uhf?.unregisterReadTags(tags) }
        runCatching { uhf?.close() }
        uhf = null
    }

    companion object {
        /** The button's key codes, as the reader's own app registers them (UHFTool: «248,249», «248,250»). */
        const val KEYS = "248,249,250"

        const val MAKER = "Seuic"

        /** How long the module takes to restore its saved settings after opening (setSaveParameters). */
        const val SETTLE_MS = 1500L

        /** The module's power range, in dBm (UHFTool offers up to 33). */
        const val MIN_POWER = 5
        const val MAX_POWER = 33

        /** The preset for many tags at once: session S1, target A, TagFocus on. */
        const val SESSION_S1 = 1
        const val TARGET_A = 0
        const val ON = 1

        /** The maker's libraries are on this device. */
        fun available(): Boolean = runCatching {
            Class.forName("com.seuic.uhf.UHFService")
            Class.forName("com.seuic.scankey.ScanKeyService")
        }.isSuccess
    }
}
