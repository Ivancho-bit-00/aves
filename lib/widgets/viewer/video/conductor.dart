import 'dart:async';
import 'dart:math';

import 'package:aves/model/entry/entry.dart';
import 'package:aves/model/entry/extensions/props.dart';
import 'package:aves/model/settings/settings.dart';
import 'package:aves/model/source/collection_lens.dart';
import 'package:aves/services/common/services.dart';
import 'package:aves/widgets/viewer/video/db_playback_state_handler.dart';
import 'package:aves_video/aves_video.dart';
import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:leak_tracker/leak_tracker.dart';

class VideoConductor {
  final CollectionLens? _collection;
  final List<AvesVideoController> _controllers = [];
  final Map<AvesVideoController, StreamSubscription> _statusSubscriptions = {};
  final Map<AvesVideoController, StreamSubscription> _eventSubscriptions = {};
  final PlaybackStateHandler _playbackStateHandler = DatabasePlaybackStateHandler();

  final ValueNotifier<AvesVideoController?> playingVideoControllerNotifier = ValueNotifier(null);

  // whether a foreground service keeps the process alive for audio-only playback
  bool _backgroundPlaybackActive = false;

  static const _defaultMaxControllerCount = 3;

  new({this._collection}) {
    if (kFlutterMemoryAllocationsEnabled) {
      LeakTracking.dispatchObjectCreated(
        library: 'aves',
        className: '$VideoConductor',
        object: this,
      );
    }
  }

  Future<void> dispose() async {
    if (kFlutterMemoryAllocationsEnabled) {
      LeakTracking.dispatchObjectDisposed(object: this);
    }
    await _disposeAll();
    playingVideoControllerNotifier.dispose();
    _controllers.clear();
    await _updateBackgroundPlayback();
    if (settings.keepScreenOn == .videoPlayback) {
      await windowService.keepScreenOn(false);
    }
  }

  Future<AvesVideoController> getOrCreateController(AvesEntry entry, {int? maxControllerCount}) async {
    var controller = getController(entry);
    if (controller != null) {
      _controllers.remove(controller);
    } else {
      maxControllerCount = max(_defaultMaxControllerCount, maxControllerCount ?? 0);
      while (_controllers.length >= maxControllerCount) {
        await _disposeController(_controllers.removeLast());
      }
      await deviceService.requestGarbageCollection();
      controller = videoControllerFactory.buildController(
        entry,
        playbackStateHandler: _playbackStateHandler,
        settings: settings,
      );
      _statusSubscriptions[controller] = controller.statusStream.listen((event) => _onControllerStatusChanged(entry, controller!, event));
      _eventSubscriptions[controller] = controller.eventStream.listen((event) => _onControllerEvent(entry, controller!, event));
    }
    _controllers.insert(0, controller);
    return controller;
  }

  AvesVideoController? getPlayingController() => _controllers.firstWhereOrNull((c) => c.isPlaying);

  AvesVideoController? getController(AvesEntry entry) {
    return _controllers.firstWhereOrNull((c) => c.entry.uri == entry.uri && c.entry.pageId == entry.pageId);
  }

  Future<void> _onControllerStatusChanged(AvesEntry entry, AvesVideoController controller, PlaybackStatus status) async {
    await refreshMediaSession(entry, controller);
    if (settings.keepScreenOn == .videoPlayback) {
      // the screen is not needed to listen to audio-only playback
      await windowService.keepScreenOn(status == .playing && !controller.isAudioOnly);
    }

    playingVideoControllerNotifier.value = getPlayingController();
  }

  // push the current state (e.g. position and speed) to the platform media session,
  // which is also needed after actions that do not change the playback status, like seeking
  Future<void> refreshMediaSession(AvesEntry entry, AvesVideoController controller) async {
    bool canSkipToNext = false, canSkipToPrevious = false;
    final entries = _collection?.sortedEntries;
    if (entries != null) {
      final currentIndex = entries.indexOf(entry);
      if (currentIndex != -1) {
        bool isVideo(AvesEntry entry) => entry.isVideo;
        canSkipToPrevious = entries.take(currentIndex).lastWhereOrNull(isVideo) != null;
        canSkipToNext = entries.skip(currentIndex + 1).firstWhereOrNull(isVideo) != null;
      }
    }

    await mediaSessionService.update(
      entry: entry,
      controller: controller,
      canSkipToNext: canSkipToNext,
      canSkipToPrevious: canSkipToPrevious,
    );
  }

  // audio-only mode

  Future<void> setAudioMode(AvesEntry entry, AvesVideoController controller, bool enabled) async {
    if (enabled == controller.isAudioOnly) return;

    if (enabled) {
      if (!controller.canPlayAudioOnly || !controller.isReady) return;

      // keep the speed in the range supported by audio-only mode
      if (controller.canSetSpeedNotifier.value && controller.speed > AudioModeMixin.audioOnlyMaxSpeed) {
        await controller.setSpeed(AudioModeMixin.audioOnlyMaxSpeed);
      }
    }

    await controller.setAudioOnly(enabled);

    // the notifier is only used to update picture-in-picture, which does not apply to audio-only playback,
    // so we reset it to trigger an update even if the playing controller is the same
    playingVideoControllerNotifier.value = enabled ? null : getPlayingController();

    if (settings.keepScreenOn == .videoPlayback) {
      await windowService.keepScreenOn(controller.isPlaying && !enabled);
    }
    // the session must exist and be up to date before starting the foreground service
    await refreshMediaSession(entry, controller);
    await _updateBackgroundPlayback(title: entry.bestTitle ?? entry.uri);
  }

  Future<void> _updateBackgroundPlayback({String? title, AvesVideoController? except}) async {
    final needed = _controllers.any((c) => c != except && c.isAudioOnly);
    if (needed == _backgroundPlaybackActive) return;

    if (needed) {
      _backgroundPlaybackActive = await mediaSessionService.startBackgroundPlayback(title: title ?? '');
    } else {
      _backgroundPlaybackActive = false;
      await mediaSessionService.stopBackgroundPlayback();
    }
  }

  Future<void> _onControllerEvent(AvesEntry entry, AvesVideoController controller, VideoEvent event) async {
    if (event is LagEvent) {
      debugPrint('Video lag detected: disposing video controllers, keeping only the one for entry=$entry');
      final otherControllers = List.of(_controllers)..remove(controller);
      _controllers.removeWhere(otherControllers.contains);
      await Future.forEach<AvesVideoController>(otherControllers, _disposeController);
    }
  }

  Future<void> _applyToAll(Future Function(AvesVideoController controller) action) {
    // local copy to prevent concurrent modification
    return Future.forEach<AvesVideoController>(List.of(_controllers), action);
  }

  Future<void> _disposeAll() => _applyToAll(_disposeController);

  Future<void> pauseAll() => _applyToAll((controller) => controller.pause());

  // audio-only playback is meant to continue when the app goes to the background
  Future<void> pauseAllExceptAudioOnly() => _applyToAll((controller) => controller.isAudioOnly ? Future.value() : controller.pause());

  Future<void> muteAll(bool muted) => _applyToAll((controller) => controller.mute(muted));

  Future<void> _disposeController(AvesVideoController controller) async {
    await _statusSubscriptions.remove(controller)?.cancel();
    await _eventSubscriptions.remove(controller)?.cancel();
    await controller.dispose();
    await _updateBackgroundPlayback(except: controller);
  }
}
