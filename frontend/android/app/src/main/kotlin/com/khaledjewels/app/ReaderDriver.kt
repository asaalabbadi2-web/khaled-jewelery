package com.khaledjewels.app

/**
 * A reader read through its maker's library (ADR-111 ب4): one driver per maker, the app above it knowing none.
 * A driver opens the reader at a power, starts a reading when Dart answers a press of its button, stops it when the
 * button is let go, and says on opening what it reads with -- its maker, its power and power range, and what else
 * it reports -- over `kj/reader/sdk`, in one shape for every maker:
 *
 *   {state: open, maker, power, minPower, maxPower, region?, firmware?}
 *   {key: down|up, code}            the button
 *   {tags: [{value, rssi}]}         what it read
 *   {latched: true|false}           a reading the screen started (ب5), begun or ended
 *
 * Another maker is another driver -- one file and its library's uses-library line -- and one line in [drivers].
 */
interface ReaderDriver {
    /** Opens the reader at [power] dBm (held within its range) and listens to its button; false when it would not. */
    fun open(power: Int): Boolean

    /** Dart's answer to a press: read at [power] dBm while the button is still held. */
    fun start(power: Int): Boolean

    /** The screen's own start (ب5): read at [power] dBm with the button not held, until [stop] or a press. */
    fun latch(power: Int): Boolean

    /** Ends a reading [latch] started; a press of the button is not touched. */
    fun stop()

    fun close()
}

/** The drivers this app carries, the first whose library is on the device chosen. */
object ReaderDrivers {
    fun forDevice(activity: android.content.Context, events: io.flutter.plugin.common.EventChannel.EventSink): ReaderDriver? =
        when {
            SeuicReader.available() -> SeuicReader(activity, events)
            else -> null
        }
}
