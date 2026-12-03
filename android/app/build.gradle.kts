import java.util.Properties
import org.gradle.api.GradleException

plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

val releaseKey = Properties().apply {
    val file = rootProject.file("key.properties")
    if (file.exists()) file.inputStream().use { load(it) }
}

fun hasValidReleaseSigning(): Boolean {
    if (releaseKey.isEmpty) return false
    val rawStore = releaseKey.getProperty("storeFile")?.trim().orEmpty().removePrefix("../")
    if (rawStore.isEmpty()) return false
    val ksFile = rootProject.file(rawStore)
    return ksFile.exists() &&
        !releaseKey.getProperty("storePassword").isNullOrBlank() &&
        !releaseKey.getProperty("keyAlias").isNullOrBlank() &&
        !releaseKey.getProperty("keyPassword").isNullOrBlank()
}

android {
    namespace = "com.icedragon.apphub"
    compileSdk = flutter.compileSdkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.icedragon.apphub"
        minSdk = maxOf(26, flutter.minSdkVersion)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        val tgApiId = System.getenv("TELEGRAM_API_ID")?.toIntOrNull() ?: 0
        val tgApiHash = System.getenv("TELEGRAM_API_HASH")?.trim().orEmpty()
        buildConfigField("int", "TELEGRAM_API_ID", tgApiId.toString())
        buildConfigField("String", "TELEGRAM_API_HASH", "\"$tgApiHash\"")
    }

    buildFeatures {
        buildConfig = true
    }

    signingConfigs {
        create("release") {
            if (hasValidReleaseSigning()) {
                val rawStore = releaseKey.getProperty("storeFile").trim().removePrefix("../")
                storeFile = rootProject.file(rawStore)
                storePassword = releaseKey.getProperty("storePassword")
                keyAlias = releaseKey.getProperty("keyAlias")
                keyPassword = releaseKey.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")
        }
    }

    flavorDimensions += "edition"
    productFlavors {
        create("full") {
            dimension = "edition"
        }
        create("myket") {
            dimension = "edition"
        }
    }
}

dependencies {
    implementation("androidx.core:core-ktx:1.13.1")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.8.1")
    "fullImplementation"("io.github.tdlib-android:core:0.1.3")
    "fullImplementation"("io.github.tdlib-android:ktx:0.1.3")
}

gradle.taskGraph.whenReady {
    val runningReleaseTask = allTasks.any {
        it.name.contains("Release") &&
            !it.name.contains("UnitTest") &&
            !it.name.contains("AndroidTest")
    }
    if (runningReleaseTask && !hasValidReleaseSigning()) {
        throw GradleException(
            "Release build requires valid android/key.properties and keystore file; debug fallback is disabled.",
        )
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
