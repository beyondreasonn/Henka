# Henka release keep rules.
#
# Flutter's embedding, the FlutterActivity/FlutterFragmentActivity hooks and FFmpegKit are
# all loaded reflectively or by name from the Android platform, so keep their entry points.

-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }

-keep class com.arthenica.ffmpegkit.** { *; }
-dontwarn com.arthenica.ffmpegkit.**

# The platform host is reached only through the henka/platform MethodChannel.
-keep class com.henka.app.** { *; }

# Deferred Play Store component support is not used by this offline-first build.
-dontwarn com.google.android.play.core.**
