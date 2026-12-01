import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
    id("com.google.gms.google-services")
    id("com.google.firebase.crashlytics")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasReleaseKeystore =
    keystorePropertiesFile.exists().also { exists ->
        if (exists) {
            keystoreProperties.load(FileInputStream(keystorePropertiesFile))
        }
    }

android {
    namespace = "com.schwabenapps.mkz.fantasyColor"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        // flutter_local_notifications braucht Desugaring (java.time u. a.).
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.schwabenapps.mkz.fantasyColor"
        // Explizit pinnten: google_mobile_ads 9.x braucht minSdk 24+.
        minSdk = maxOf(flutter.minSdkVersion, 24)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }

    buildTypes {
        release {
            // Flutter setzt Minify standardmäßig an (Property `shrink`).
            // Wir erzwingen aus — siehe android/gradle.properties: shrink=false.
            isMinifyEnabled = false
            isShrinkResources = false
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                // Lokaler Fallback ohne key.properties — kein Store-Upload.
                signingConfigs.getByName("debug")
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

// Flutter-Plugin kann Minify per Default setzen — nachträglich wieder aus.
afterEvaluate {
    android.buildTypes.getByName("release").apply {
        isMinifyEnabled = false
        isShrinkResources = false
    }
}

dependencies {
    // AdMob/GMA zieht work-runtime 2.7.0 → StartupException / WorkDatabase-Crash
    // in Release (Android 16 / AGP 9). Bekannter Fix: neuere WorkManager-Version erzwingen.
    // https://github.com/googleads/googleads-mobile-flutter/issues/1444
    implementation("androidx.work:work-runtime:2.11.2")
    // flutter_local_notifications + R8: Gson ≥2.11 bringt Consumer-Keep-Rules für TypeToken.
    implementation("com.google.code.gson:gson:2.11.0")
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}
