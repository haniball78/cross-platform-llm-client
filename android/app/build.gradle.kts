import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasReleaseKeystore = keystorePropertiesFile.exists()
if (hasReleaseKeystore) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}
val allowDebugReleaseSigning =
    System.getenv("PRIVATELM_ALLOW_DEBUG_RELEASE_SIGNING") == "true"
val isReleaseBuild = gradle.startParameter.taskNames.any {
    it.contains("release", ignoreCase = true)
}
if (isReleaseBuild && !hasReleaseKeystore && !allowDebugReleaseSigning) {
    throw GradleException(
        "Release signing is not configured. Add android/key.properties using " +
            "android/key.properties.example. Do not publish an APK signed with a debug key."
    )
}

if (file("google-services.json").exists()) {
    apply(plugin = "com.google.gms.google-services")
    apply(plugin = "com.google.firebase.crashlytics")
}

android {
    namespace = "com.orailnoor.privatelm"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    packaging {
        jniLibs {
            // llama.cpp armv9 (SVE2/SME) CPU variants abort on some phones
            // (Pixel 8); the loader never picks them, so don't ship them.
            excludes += setOf("**/libggml-cpu-android_armv9*.so")
        }
        resources {
            // Kadb brings Bouncy Castle (bcpkix/bcutil/bcprov 1.79) and
            // jspecify, which all ship META-INF/versions/9/OSGI-INF/MANIFEST.MF
            // — :app:mergeDebugJavaResource fails on the duplicate path.
            excludes += "META-INF/versions/9/OSGI-INF/MANIFEST.MF"
        }
    }

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        applicationId = "com.orailnoor.privatelm"
        minSdk = 28
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        multiDexEnabled = true
    }


    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
            }
            // Debug builds use the SAME upload key when key.properties
            // exists, so the debug signature is stable across CI
            // runners. AGP's default debug keystore is generated fresh
            // on every runner, so every CI debug APK had a different
            // signature and could not install over the previous one.
            // Without key.properties (local dev) the pre-existing
            // debug config keeps AGP's default debug keystore.
            getByName("debug").apply {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        debug {
            // Explicitly the debug signing config: the upload key when
            // key.properties exists, AGP's default debug keystore
            // otherwise (the same as not declaring this block).
            signingConfig = signingConfigs.getByName("debug")
        }
        release {
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            isMinifyEnabled = false
            isShrinkResources = false
        }
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    // The adb client (pairing + shell) is the Kadb library — the same
    // one DroidDeck pairs with. No hand-written handshake lives here.
    implementation("com.flyfishxu:kadb-android:1.2.1")
    // Kadb.pair is a suspend function; runBlocking needs the coroutines
    // runtime on the app's compile classpath (Kadb only brings it as an
    // implementation dependency, so it is not visible here otherwise).
    // Version matches the one Kadb 1.2.1 itself pins (1.11.0).
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.11.0")
}

flutter {
    source = "../.."
}
