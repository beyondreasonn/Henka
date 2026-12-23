package com.henka.app.convert

import android.os.Build

/**
 * FFmpegKit 9.0.2 (community rebuild) ships native libraries for arm64-v8a and armeabi-v7a only.
 * Henka packages the arm64-v8a slice (plus an x86_64 Rust core for emulators). This helper lets
 * the UI explain the limitation honestly instead of offering a conversion that cannot run.
 */
object MediaEngineSupport {
    val isPackaged: Boolean
        get() = Build.SUPPORTED_ABIS.firstOrNull()?.startsWith("arm64") == true
}
