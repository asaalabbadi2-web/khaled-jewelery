import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// The release key (م4أ): android/key.properties -- outside git -- names the keystore and its alias; the password
// is never written: scripts/build_reader_release.sh reads it from the Mac's keychain into KJ_ANDROID_KEY_PASSWORD.
// Without both, a release build is signed with the debug key, and the script refuses to ship it.
val releaseKey = Properties().apply {
    val file = rootProject.file("key.properties")
    if (file.exists()) file.inputStream().use { load(it) }
}
val releaseKeyPassword: String? = System.getenv("KJ_ANDROID_KEY_PASSWORD")
val hasReleaseKey = releaseKey.getProperty("storeFile") != null && !releaseKeyPassword.isNullOrEmpty()

android {
    namespace = "com.khaledjewels.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        // NOTE: Hyphens are not allowed in Android applicationId.
        applicationId = "com.khaledjewels.app"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            if (hasReleaseKey) {
                storeFile = file(releaseKey.getProperty("storeFile"))
                keyAlias = releaseKey.getProperty("keyAlias")
                storePassword = releaseKeyPassword
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName(if (hasReleaseKey) "release" else "debug")
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    // The reader read through its maker's library (ADR-111): Seuic's own interfaces, from Maven Central
    // (com.seuic.sdk, published by Seuic). Every method in them is a stub -- built against, never shipped:
    // the reader carries the real ones as system libraries (com.seuic.uhf, com.seuic.scankey).
    compileOnly("com.seuic.sdk:uhf:1.0.0")
    compileOnly("com.seuic.sdk:scankey:1.0.0")
}
