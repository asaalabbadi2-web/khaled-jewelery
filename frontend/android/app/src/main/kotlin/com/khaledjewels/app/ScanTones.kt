package com.khaledjewels.app

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlin.math.PI
import kotlin.math.min
import kotlin.math.sin

/**
 * The count's tones in the reader app (`kj/scan/tone`; the owner, 13 Dec 2026: «التطبيق لا يصدر اصوات في
 * الجرد»). The browser made them (lib/src/scan_tone_web.dart); the app made none -- its Dart side was a stub,
 * and the counts moved to the app on 5 Dec. The same notes, the same lengths, made here as sound, no file:
 * added -- one high note; refused -- two low ones and a buzz; complete -- three rising and a short buzz;
 * stalled -- two falling, no buzz.
 */
class ScanTones(private val context: Context) : MethodChannel.MethodCallHandler {
    private data class Note(val atSeconds: Double, val hz: Double, val seconds: Double)

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "added" -> play(listOf(Note(0.0, 1320.0, 0.09)))
            "refused" -> {
                play(listOf(Note(0.0, 440.0, 0.14), Note(0.2, 330.0, 0.18)))
                buzz(longArrayOf(0, 120, 80, 160))
            }
            "complete" -> {
                play(listOf(Note(0.0, 880.0, 0.13), Note(0.15, 1175.0, 0.13), Note(0.30, 1568.0, 0.22)))
                buzz(longArrayOf(0, 90))
            }
            "stalled" -> play(listOf(Note(0.0, 784.0, 0.16), Note(0.2, 587.0, 0.22)))
            else -> {
                result.notImplemented()
                return
            }
        }
        result.success(null)
    }

    private fun play(notes: List<Note>) {
        try {
            val rate = 44100
            val total = notes.maxOf { it.atSeconds + it.seconds } + 0.03
            val samples = ShortArray((total * rate).toInt())
            for (note in notes) {
                val start = (note.atSeconds * rate).toInt()
                val length = (note.seconds * rate).toInt()
                for (i in 0 until length) {
                    val t = i.toDouble() / rate
                    // a quick rise and a fall to silence, as the browser's ramp: no click
                    val envelope = min(1.0, t / 0.01) * (1.0 - i.toDouble() / length)
                    val value = 0.3 * envelope * sin(2 * PI * note.hz * t)
                    val at = start + i
                    if (at < samples.size) samples[at] = (samples[at] + value * Short.MAX_VALUE).toInt().toShort()
                }
            }
            val track = AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build()
                )
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setSampleRate(rate)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                        .build()
                )
                .setTransferMode(AudioTrack.MODE_STATIC)
                .setBufferSizeInBytes(samples.size * 2)
                .build()
            track.write(samples, 0, samples.size)
            track.setNotificationMarkerPosition(samples.size)
            track.setPlaybackPositionUpdateListener(object : AudioTrack.OnPlaybackPositionUpdateListener {
                override fun onMarkerReached(t: AudioTrack) = t.release()
                override fun onPeriodicNotification(t: AudioTrack) {}
            })
            track.play()
        } catch (_: Exception) {
            // no sound here: the screen still says it in words
        }
    }

    private fun buzz(pattern: LongArray) {
        try {
            @Suppress("DEPRECATION")
            val vibrator = context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator ?: return
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                vibrator.vibrate(VibrationEffect.createWaveform(pattern, -1))
            } else {
                @Suppress("DEPRECATION")
                vibrator.vibrate(pattern, -1)
            }
        } catch (_: Exception) {
            // no vibrator, or not allowed: the tone alone
        }
    }
}
