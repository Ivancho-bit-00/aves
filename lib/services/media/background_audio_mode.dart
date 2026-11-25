import 'package:flutter/foundation.dart';

/// Transient state: the user asked to keep playing the current video as audio only
/// (e.g. with the screen locked or the app in the background).
class BackgroundAudioMode {
  static final ValueNotifier<bool> enabled = ValueNotifier(false);
}
