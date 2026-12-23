import 'platform_bridge.dart';

/// Short, non-intrusive sound and haptic cues.
///
/// Sounds are Henka's own bundled Ogg Vorbis cues (CC0-1.0, see licenses/SOUNDS-LICENSE.md),
/// played by Android `SoundPool` on the sonification stream. Silent/vibrate mode, zero stream
/// volume, audio focus and the saved sound/haptic switches are all honoured on the platform
/// side. Here, per-kind and global gaps coalesce rapid repeats so double taps, chip selection
/// and scroll gestures never stack or buzz.
class FeedbackService {
  FeedbackService(this.bridge);

  final PlatformBridge bridge;
  final Map<String, DateTime> _lastFired = {};
  DateTime? _lastAny;

  bool soundEnabled = true;
  bool hapticsEnabled = true;

  static Duration gapFor(String kind) {
    switch (kind) {
      case 'tap':
      case 'select':
        return const Duration(milliseconds: 70);
      case 'complete':
      case 'saved':
      case 'start':
      case 'error':
        return const Duration(milliseconds: 120);
      default:
        return const Duration(milliseconds: 90);
    }
  }

  /// Minimum spacing between any two cues, so different kinds cannot overlap either.
  static const Duration globalGap = Duration(milliseconds: 28);

  /// Returns true when the cue was actually sent to the platform.
  Future<bool> trigger(String kind) async {
    if (!soundEnabled && !hapticsEnabled) return false;
    final now = DateTime.now();
    final last = _lastFired[kind];
    if (last != null && now.difference(last) < gapFor(kind)) return false;
    final lastAny = _lastAny;
    if (lastAny != null && now.difference(lastAny) < globalGap) return false;
    _lastFired[kind] = now;
    _lastAny = now;
    try {
      await bridge.feedback(kind: kind, sound: soundEnabled, haptics: hapticsEnabled);
      return true;
    } catch (_) {
      // Feedback is decorative; never let it interrupt a conversion or UI action.
      return false;
    }
  }
}
