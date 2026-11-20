import java.util.Properties
import java.io.FileInputStream
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("com.android.application")
    id("kotlin-android")
    id("dev.flutter.flutter-gradle-plugin")
}

val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties()
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

// Step 20B, Phase 4 — staging build isolation. Reads a Gradle project
// property, which Gradle automatically exposes from an
// ORG_GRADLE_PROJECT_<name> environment variable (a standard Gradle
// mechanism, no custom Flutter plumbing). Deliberately NOT a product
// flavor: defining any Android product flavor forces every single
// `flutter build`/`flutter run` invocation to pass `--flavor`, which would
// break every existing build command in this repo and any CI using it.
// Empty when unset, so the default `flutter build apk`/`flutter run`
// behaves exactly as before — verified empirically.
val solidcoreStagingSuffix: String = (project.findProperty("solidcoreStagingSuffix") as String?) ?: ""

// google-services.json only has a registered client for the production
// applicationId (com.solidcore.ams) — applying this plugin against a
// staging-suffixed id fails the build outright ("No matching client
// found…"), found empirically while verifying this very mechanism.
// Skipped entirely for a staging build: Google Sign-In just isn't
// available there, which is fine, since staging pilot testers always have
// email/password or OTP sign-in regardless (STAGING.md §2/§4).
if (solidcoreStagingSuffix.isEmpty()) {
    apply(plugin = "com.google.gms.google-services")
}

android {
    namespace = "com.example.fitness_app"
    // Pinned to 36 — ML Kit needs android:attr/lStar (API 31+) and several
    // plugins (camera_android, google_sign_in_android, …) require compiling
    // against SDK 36. The Flutter default was resolving lower and broke
    // release resource linking ("resource android:attr/lStar not found").
    compileSdk = 36
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.solidcore.ams$solidcoreStagingSuffix"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            if (keystorePropertiesFile.exists()) {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }

    buildTypes {
        release {
            // Falls back to the debug key only when key.properties is absent
            // (e.g. a fresh checkout without the release keystore), so local
            // release builds don't hard-fail — Play Store uploads always run
            // with key.properties present and use the real release signature.
            signingConfig = if (keystorePropertiesFile.exists())
                signingConfigs.getByName("release")
            else
                signingConfigs.getByName("debug")
            // R8 code shrinking was already on (via Flutter's Gradle plugin
            // default) with no rules file telling it what Flutter's own
            // Play Store integration and the native SDKs need kept — the
            // cause of "installs fine, crashes instantly, but only from the
            // Play Store" on real devices. See proguard-rules.pro for why.
            isMinifyEnabled = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            // Resource shrinking, however, is turned OFF. The notification
            // sound (raw/alarm_sound) and small icon (drawable/ic_stat_notify)
            // are only ever referenced dynamically by name string from
            // flutter_local_notifications, which the shrinker's static
            // analysis can't see — so it stripped them and every notification
            // failed at runtime (invalid_sound, then a NPE in setSmallIcon),
            // release builds only. It saves ~1 MB on a 110 MB app; not worth
            // the repeated production breakage.
            isShrinkResources = false
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = JvmTarget.JVM_17
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

flutter {
    source = "../.."
}
