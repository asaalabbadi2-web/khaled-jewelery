package com.khaledjewels.app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest
import kotlin.concurrent.thread

/**
 * The reader app updated from the shop's server (ADR-112 م4ب), its device side over `kj/app/update`; what is
 * compared and said is Dart's (services/app_update.dart):
 *
 *   installedSha256          the fingerprint of the APK this app runs from
 *   installedVersion         the version it carries, as a release's label says it: «1.0.0+6»
 *   fileSha256 {path}        the fingerprint of a downloaded file
 *   install {path}           Android's installer opened on it -- «started» -- or, the first time, the setting
 *                            that allows installing from this app opened instead -- «needs_permission»
 *
 * Fingerprints are computed off the main thread (an APK is ~45 MB).
 */
class AppUpdater(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private val main = Handler(Looper.getMainLooper())

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "installedSha256" -> fingerprint(File(activity.applicationInfo.sourceDir), result)
            "installedVersion" -> result.success(installedVersion())
            "fileSha256" -> fingerprint(File(call.argument<String>("path") ?: ""), result)
            "install" -> result.success(install(File(call.argument<String>("path") ?: "")))
            else -> result.notImplemented()
        }
    }

    /** «name+build»: Flutter's code per ABI is the ABI's thousand plus the build (arm64: 2000 + 6). */
    @Suppress("DEPRECATION")
    private fun installedVersion(): String? = runCatching {
        val info = activity.packageManager.getPackageInfo(activity.packageName, 0)
        val code = if (android.os.Build.VERSION.SDK_INT >= 28) info.longVersionCode else info.versionCode.toLong()
        "${info.versionName}+${code % 1000}"
    }.getOrNull()

    private fun fingerprint(file: File, result: MethodChannel.Result) {
        thread {
            val sha = runCatching {
                val digest = MessageDigest.getInstance("SHA-256")
                file.inputStream().use { input ->
                    val buffer = ByteArray(1 shl 16)
                    while (true) {
                        val n = input.read(buffer)
                        if (n < 0) break
                        digest.update(buffer, 0, n)
                    }
                }
                digest.digest().joinToString("") { "%02x".format(it) }
            }
            main.post {
                sha.onSuccess { result.success(it) }
                    .onFailure { result.error("unreadable", "the file could not be read", null) }
            }
        }
    }

    private fun install(apk: File): String {
        if (!apk.isFile) return "missing"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !activity.packageManager.canRequestPackageInstalls()) {
            activity.startActivity(
                Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${activity.packageName}"))
            )
            return "needs_permission"
        }
        val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.update", apk)
        activity.startActivity(
            Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        )
        return "started"
    }
}
