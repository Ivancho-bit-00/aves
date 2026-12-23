import 'package:aves/l10n/l10n.dart';
import 'package:aves/model/entry/entry.dart';
import 'package:aves/theme/format.dart';
import 'package:aves/theme/icons.dart';
import 'package:aves/widgets/common/extensions/build_context.dart';
import 'package:aves/widgets/dialogs/aves_dialog.dart';
import 'package:aves/widgets/dialogs/video_speed_dialog.dart';
import 'package:aves/widgets/viewer/video/conductor.dart';
import 'package:aves_video/aves_video.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

// Replaces the video output when playing a video as audio only (e.g. podcast, audiobook):
// position and duration, seek bar, seek by 5 seconds, play/pause, playback speed.
class AudioModeView extends StatefulWidget {
  final AvesEntry entry;
  final AvesVideoController controller;
  final VoidCallback? onTap;

  const AudioModeView({
    super.key,
    required this.entry,
    required this.controller,
    this.onTap,
  });

  @override
  State<AudioModeView> createState() => _AudioModeViewState();
}

class _AudioModeViewState extends State<AudioModeView> {
  // position (ms) while the seek bar is being dragged
  int? _dragMillis;

  AvesVideoController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    // the video view, which usually handles this, is not displayed in audio-only mode
    controller.playCompletedListenable.addListener(_onPlayCompleted);
  }

  @override
  void didUpdateWidget(covariant AudioModeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.playCompletedListenable.removeListener(_onPlayCompleted);
      widget.controller.playCompletedListenable.addListener(_onPlayCompleted);
    }
  }

  @override
  void dispose() {
    controller.playCompletedListenable.removeListener(_onPlayCompleted);
    super.dispose();
  }

  void _onPlayCompleted() {
    controller.seekTo(0);
  }

  static String _formatSpeed(double speed) {
    final text = speed.toStringAsFixed(2);
    return text.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }

  static String _formatMillis(int millis) => formatFriendlyDuration(Duration(milliseconds: millis < 0 ? 0 : millis));

  Future<void> _refreshMediaSession() async {
    if (!mounted) return;
    await context.read<VideoConductor>().refreshMediaSession(widget.entry, controller);
  }

  Future<void> _seekTo(int millis) async {
    await controller.seekTo(millis);
    await _refreshMediaSession();
  }

  Future<void> _seekBy(int deltaMillis) async {
    final duration = controller.duration;
    var target = controller.currentPosition + deltaMillis;
    if (target < 0) target = 0;
    if (duration > 0 && target > duration) target = duration;
    await _seekTo(target);
  }

  Future<void> _togglePlay() async {
    if (controller.isPlaying) {
      await controller.pause();
    } else {
      await controller.play();
    }
  }

  Future<void> _showSpeedDialog() async {
    const min = AudioModeMixin.audioOnlyMinSpeed;
    const max = AudioModeMixin.audioOnlyMaxSpeed;
    final newSpeed = await showAvesDialog<double>(
      context: context,
      builder: (context) => VideoSpeedDialog(
        // the current speed may be out of the audio-only range, e.g. if set before switching to this mode
        current: controller.speed.clamp(min, max).toDouble(),
        min: min,
        max: max,
      ),
      routeSettings: const RouteSettings(name: VideoSpeedDialog.routeName),
    );
    if (newSpeed == null) return;

    await controller.setSpeed(newSpeed);
    await _refreshMediaSession();
  }

  Future<void> _backToVideo() async {
    await context.read<VideoConductor>().setAudioMode(widget.entry, controller, false);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final textTheme = Theme.of(context).textTheme;
    const foreground = Colors.white;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      child: ColoredBox(
        color: Colors.black,
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 72, 24, 120),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(AIcons.playAsAudio, size: 80, color: Colors.white70),
                  const SizedBox(height: 24),
                  Text(
                    widget.entry.bestTitle ?? '',
                    textAlign: TextAlign.center,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.titleLarge?.copyWith(color: foreground),
                  ),
                  const SizedBox(height: 24),
                  _buildProgress(textTheme),
                  const SizedBox(height: 8),
                  _buildTransport(l10n),
                  const SizedBox(height: 16),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 8,
                    children: [
                      _buildSpeedButton(),
                      TextButton.icon(
                        onPressed: _backToVideo,
                        icon: const Icon(AIcons.playAsVideo),
                        label: Text(l10n.videoActionPlayAsVideo),
                        style: TextButton.styleFrom(foregroundColor: foreground),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildProgress(TextTheme textTheme) {
    final timeStyle = textTheme.bodyMedium?.copyWith(color: Colors.white70);
    return StreamBuilder<int>(
      stream: controller.positionStream,
      builder: (context, snapshot) {
        final duration = controller.duration;
        final position = _dragMillis ?? controller.currentPosition;
        final max = duration > 0 ? duration.toDouble() : 1.0;
        return Column(
          children: [
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                activeTrackColor: Colors.white,
                inactiveTrackColor: Colors.white24,
                thumbColor: Colors.white,
              ),
              child: Slider(
                value: position.toDouble().clamp(0.0, max).toDouble(),
                min: 0,
                max: max,
                onChanged: duration > 0 ? (v) => setState(() => _dragMillis = v.round()) : null,
                onChangeEnd: duration > 0
                    ? (v) async {
                        await _seekTo(v.round());
                        if (mounted) setState(() => _dragMillis = null);
                      }
                    : null,
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(_formatMillis(position), style: timeStyle),
                  Text(_formatMillis(duration), style: timeStyle),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildTransport(AppLocalizations l10n) {
    const seekMillis = AudioModeMixin.audioOnlySeekMillis;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton(
          iconSize: 40,
          color: Colors.white,
          tooltip: l10n.videoActionReplay5,
          icon: const Icon(AIcons.replay5),
          onPressed: () => _seekBy(-seekMillis),
        ),
        const SizedBox(width: 16),
        StreamBuilder<PlaybackStatus>(
          stream: controller.statusStream,
          builder: (context, snapshot) {
            final playing = controller.isPlaying;
            return IconButton(
              iconSize: 72,
              color: Colors.white,
              icon: Icon(playing ? AIcons.pause : AIcons.play),
              onPressed: _togglePlay,
            );
          },
        ),
        const SizedBox(width: 16),
        IconButton(
          iconSize: 40,
          color: Colors.white,
          tooltip: l10n.videoActionSkip5,
          icon: const Icon(AIcons.skip5),
          onPressed: () => _seekBy(seekMillis),
        ),
      ],
    );
  }

  Widget _buildSpeedButton() {
    return ValueListenableBuilder<bool>(
      valueListenable: controller.canSetSpeedNotifier,
      builder: (context, canSetSpeed, child) {
        return StreamBuilder<double>(
          stream: controller.speedStream,
          builder: (context, snapshot) {
            return TextButton.icon(
              onPressed: canSetSpeed ? _showSpeedDialog : null,
              icon: const Icon(AIcons.setSpeed),
              label: Text('${_formatSpeed(controller.speed)}x'),
              style: TextButton.styleFrom(foregroundColor: Colors.white),
            );
          },
        );
      },
    );
  }
}
