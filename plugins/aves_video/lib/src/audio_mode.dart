import 'package:aves_utils/aves_utils.dart';
import 'package:flutter/foundation.dart';

// Audio-only playback of a video (a.k.a. "play as audio"):
// the video output is turned off, and only the audio track is played.
// This is meant for listening to podcasts or audiobooks, possibly with the screen off.
//
// Controllers that cannot turn off the video output keep the default behavior,
// i.e. `canPlayAudioOnly` is `false` and `setAudioOnly` does nothing.
mixin AudioModeMixin on Disposer {
  // the playback speed range supported in audio-only mode
  static const double audioOnlyMinSpeed = .25;
  static const double audioOnlyMaxSpeed = 2;

  // the delay used to seek backward/forward in audio-only mode
  static const int audioOnlySeekMillis = 5000;

  final ValueNotifier<bool> audioOnlyNotifier = ValueNotifier(false);

  bool get isAudioOnly => audioOnlyNotifier.value;

  bool get canPlayAudioOnly => false;

  Future<void> setAudioOnly(bool enabled) async {}

  @override
  void dispose() {
    audioOnlyNotifier.dispose();
    super.dispose();
  }
}
