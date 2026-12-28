import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Select one complete source; never mix keys or silently downgrade a partial configuration.
val signingEnv = mapOf(
    "storeFile" to System.getenv("ANDROID_KEYSTORE_PATH"),
    "storePassword" to System.getenv("ANDROID_KEYSTORE_PASSWORD"),
    "keyAlias" to System.getenv("ANDROID_KEY_ALIAS"),
    "keyPassword" to System.getenv("ANDROID_KEY_PASSWORD"),
)
val keyPropertiesFile = rootProject.file("key.properties")
val releaseKeys = when {
    signingEnv.values.any { !it.isNullOrEmpty() } -> signingEnv
    keyPropertiesFile.exists() -> {
        val properties = Properties()
        keyPropertiesFile.inputStream().use { properties.load(it) }
        signingEnv.keys.associateWith { properties.getProperty(it) }
    }
    else -> null
}

android {
    namespace = "com.huse.vpn"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = "28.2.13676358"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.huse.vpn"
        minSdk = maxOf(26, flutter.minSdkVersion)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        ndk {
            abiFilters += "arm64-v8a"
        }
    }

    sourceSets.getByName("main").jniLibs.setSrcDirs(listOf("src/main/jniLibs"))

    packaging.jniLibs.useLegacyPackaging = true
    packaging.jniLibs.excludes += listOf("lib/x86_64/**", "lib/armeabi-v7a/**")

    val releaseSigning = releaseKeys?.let { keys ->
        fun required(name: String) = keys[name]?.takeIf { it.isNotBlank() }
            ?: error("Missing $name in Android release signing configuration")

        signingConfigs.create("release") {
            // Resolve relative storeFile paths beside android/key.properties.
            storeFile = rootProject.file(required("storeFile"))
            storePassword = required("storePassword")
            keyAlias = required("keyAlias")
            keyPassword = required("keyPassword")
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            signingConfig = releaseSigning ?: signingConfigs.getByName("debug")
        }
    }
}

dependencies {
    testImplementation("junit:junit:4.13.2")
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
