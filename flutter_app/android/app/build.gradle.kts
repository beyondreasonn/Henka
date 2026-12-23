import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.henka.app"
    compileSdk = 36
    ndkVersion = "28.2.13676358"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.henka.app"
        minSdk = 26
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        ndk {
            // The Rust core, FFmpegKit and Flutter engine are packaged for 64-bit ARM phones.
            abiFilters += listOf("arm64-v8a")
        }
    }

    buildTypes {
        release {
            // This build is signed with the standard debug key so it can be installed directly.
            // Configure a private release keystore outside source control for store distribution.
            signingConfig = signingConfigs.getByName("debug")
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
        debug {
            isMinifyEnabled = false
        }
    }

    lint {
        // Lint's bundled JavaDoc parser needs a newer JDK than this build host ships; the
        // release pipeline is still validated by analyze/tests instead of blocking on lint.
        checkReleaseBuilds = false
        abortOnError = false
    }

    packaging {
        jniLibs {
            // FFmpegKit's AAR also ships 32-bit ARM libraries, but the Flutter engine and Rust core
            // are packaged only for arm64-v8a. Exclude other ABIs so the APK never claims support
            // for architectures that cannot load its Dart/Rust native code.
            excludes += setOf("lib/armeabi-v7a/**", "lib/x86/**", "lib/x86_64/**")
            pickFirsts += setOf("lib/arm64-v8a/libc++_shared.so")
        }
        resources {
            excludes += setOf(
                "/META-INF/{AL2.0,LGPL2.1}",
                "META-INF/DEPENDENCIES",
                "META-INF/LICENSE*",
                "META-INF/NOTICE*",
            )
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = JvmTarget.JVM_17
    }
}

dependencies {
    implementation("androidx.core:core-ktx:1.16.0")
    implementation("androidx.documentfile:documentfile:1.0.1")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    // Community LGPLv3 rebuild of FFmpegKit 9.0.2 (FFmpeg LGPL build; no GPL libraries).
    implementation("io.github.maitrungduc1410:ffmpeg-kit-full:9.0.2")
}

flutter {
    source = "../.."
}
