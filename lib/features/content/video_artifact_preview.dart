import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/error/failure.dart';
import '../../core/media/local_video_player.dart';
import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_media_preview_panel.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../data/models/attachment.dart';
import 'content_file_saver.dart';
import 'external_file_opener.dart';
import 'video_playback_controls.dart';

/// 应用内本地视频预览与播放页面：复用巧月 `AppMediaPreviewPanel` 面板壳，
/// 底层经零拷贝硬件纹理播放任意体积本地视频，并支持全屏、拖动定位、静音、倍速、保存与外部打开。
///
/// - 输入：待播放的本地视频 [attachment]。
/// - 输出：交互式视频播放视图，退栈或退出全屏自动恢复系统栏与屏幕方向并释放底层解码器。
/// - 副作用：调用 [LocalVideoPlayerBackend] 管理硬件纹理会话与音频焦点。
class VideoArtifactPreviewPage extends StatefulWidget {
  const VideoArtifactPreviewPage({required this.attachment, super.key});

  final Attachment attachment;

  @override
  State<VideoArtifactPreviewPage> createState() =>
      _VideoArtifactPreviewPageState();
}

class _VideoArtifactPreviewPageState extends State<VideoArtifactPreviewPage> {
  static const List<double> _speedSteps = [0.75, 1.0, 1.25, 1.5, 2.0];

  final LocalVideoPlayerBackend _backend = localVideoPlayerBackend;
  StreamSubscription<VideoPlayerState>? _stateSub;
  VideoPlayerState? _playerState;
  String? _error;
  bool _loading = true;
  bool _saving = false;
  bool _savedRecently = false;
  Timer? _savedTimer;

  bool _scrubbing = false;
  int _scrubPositionMs = 0;

  bool _fullscreen = false;
  bool _showFullscreenControls = true;
  Timer? _hideControlsTimer;

  @override
  void initState() {
    super.initState();
    unawaited(_openPlayer());
  }

  @override
  void dispose() {
    _savedTimer?.cancel();
    _hideControlsTimer?.cancel();
    unawaited(_stateSub?.cancel());
    final playerId = _playerState?.playerId;
    if (playerId != null) {
      unawaited(_backend.disposePlayer(playerId));
    }
    if (_fullscreen) {
      unawaited(_restoreSystemChrome());
    }
    super.dispose();
  }

  Future<void> _openPlayer() async {
    final prevId = _playerState?.playerId;
    await _stateSub?.cancel();
    _stateSub = null;
    if (prevId != null) {
      await _backend.disposePlayer(prevId);
    }
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
      _playerState = null;
    });
    try {
      final initial = await _backend.openVideo(
        widget.attachment.localPath,
        autoPlay: true,
      );
      if (!mounted) {
        await _backend.disposePlayer(initial.playerId);
        return;
      }
      _stateSub = _backend.stateStream(initial.playerId).listen((next) {
        if (!mounted) return;
        setState(() {
          _playerState = next;
          if (next.status == VideoPlaybackStatus.error) {
            _error = next.errorMessage ?? '视频播放中断，可尝试使用其他应用打开';
          }
        });
      });
      setState(() {
        _playerState = initial;
        _loading = false;
        _error = initial.status == VideoPlaybackStatus.error
            ? (initial.errorMessage ?? '无法播放此视频，可尝试使用其他应用打开')
            : null;
      });
    } on Failure catch (failure) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = failure.userMessage;
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '无法加载此视频，可尝试使用其他应用打开';
      });
    }
  }

  Future<void> _restoreSystemChrome() async {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await SystemChrome.setPreferredOrientations(const []);
  }

  Future<void> _setFullscreen(bool enabled) async {
    if (_fullscreen == enabled) return;
    _hideControlsTimer?.cancel();
    setState(() {
      _fullscreen = enabled;
      _showFullscreenControls = true;
    });
    if (enabled) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      final size = _displayVideoSize();
      if (size != null && size.width > size.height) {
        await SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
      }
      _scheduleHideFullscreenControls();
    } else {
      await _restoreSystemChrome();
    }
  }

  void _scheduleHideFullscreenControls() {
    _hideControlsTimer?.cancel();
    if (!_fullscreen) return;
    if (_playerState?.status != VideoPlaybackStatus.playing) return;
    _hideControlsTimer = Timer(const Duration(seconds: 3), () {
      if (mounted &&
          _fullscreen &&
          !_scrubbing &&
          _playerState?.status == VideoPlaybackStatus.playing) {
        setState(() => _showFullscreenControls = false);
      }
    });
  }

  void _togglePlayPause() {
    final state = _playerState;
    if (state == null || _error != null) return;
    if (state.status == VideoPlaybackStatus.playing) {
      unawaited(_backend.pause(state.playerId));
      _hideControlsTimer?.cancel();
    } else {
      unawaited(_backend.play(state.playerId));
      _scheduleHideFullscreenControls();
    }
  }

  void _toggleMute() {
    final state = _playerState;
    if (state == null || _error != null) return;
    unawaited(_backend.setMuted(state.playerId, !state.muted));
  }

  void _cycleSpeed() {
    final state = _playerState;
    if (state == null || _error != null) return;
    final idx = _speedSteps.indexWhere((s) => (s - state.speed).abs() < 0.05);
    final next = _speedSteps[(idx + 1) % _speedSteps.length];
    unawaited(_backend.setSpeed(state.playerId, next));
  }

  void _handleScrubStart(double value) {
    _hideControlsTimer?.cancel();
    setState(() {
      _scrubbing = true;
      _scrubPositionMs = value.round();
    });
  }

  void _handleScrubChanged(double value) {
    setState(() => _scrubPositionMs = value.round());
  }

  Future<void> _handleScrubEnd(double value) async {
    final state = _playerState;
    final targetMs = value.round();
    setState(() {
      _scrubbing = false;
      _scrubPositionMs = targetMs;
    });
    if (state == null) return;
    try {
      final updated = await _backend.seekTo(state.playerId, targetMs);
      if (mounted) {
        setState(() => _playerState = updated);
      }
    } on Failure {
      // seek 失败保持原状态流快照，不崩溃。
    }
    _scheduleHideFullscreenControls();
  }

  Future<void> _saveVideo(BuildContext panelContext) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final saved = await saveContentFile(widget.attachment);
      if (!mounted) return;
      if (saved) {
        _savedTimer?.cancel();
        setState(() => _savedRecently = true);
        _savedTimer = Timer(const Duration(seconds: 2), () {
          if (mounted) setState(() => _savedRecently = false);
        });
        if (panelContext.mounted) {
          ScaffoldMessenger.maybeOf(panelContext)
            ?..hideCurrentSnackBar()
            ..showSnackBar(buildAppSnackBar(content: const Text('已保存视频')));
        }
      }
    } on Failure catch (error) {
      if (panelContext.mounted) {
        ScaffoldMessenger.maybeOf(panelContext)
          ?..hideCurrentSnackBar()
          ..showSnackBar(buildAppSnackBar(content: Text(error.userMessage)));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _openExternally(BuildContext panelContext) async {
    final state = _playerState;
    if (state != null && state.status == VideoPlaybackStatus.playing) {
      unawaited(_backend.pause(state.playerId));
    }
    await openFileExternallyWithFeedback(panelContext, widget.attachment);
  }

  Size? _displayVideoSize() {
    final state = _playerState;
    if (state == null || state.width <= 0 || state.height <= 0) return null;
    final turns = (state.rotationDegrees ~/ 90) % 4;
    if (turns == 1 || turns == 3) {
      return Size(state.height.toDouble(), state.width.toDouble());
    }
    return Size(state.width.toDouble(), state.height.toDouble());
  }

  String _subtitleLabel() {
    final sizeLabel = _formatSize(widget.attachment.size);
    final videoSize = _displayVideoSize();
    if (videoSize == null) return sizeLabel;
    return '${videoSize.width.round()}×${videoSize.height.round()} · $sizeLabel';
  }

  Widget _buildViewport(BuildContext panelContext) {
    final qy = context.qy;
    final state = _playerState;
    if (_loading) {
      return ColoredBox(
        color: qy.term,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const AppLoadingIndicator(semanticsLabel: '正在加载视频'),
              const SizedBox(height: AppSpacing.m),
              Text(
                '正在加载视频…',
                style: TextStyle(fontSize: 13, color: qy.termDim),
              ),
            ],
          ),
        ),
      );
    }

    if (_error != null || state == null || state.textureId == null) {
      return ColoredBox(
        color: qy.term,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 320),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.xl),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: qy.termLine,
                      borderRadius: AppRadius.controlAll,
                    ),
                    alignment: Alignment.center,
                    child: QiaoyueIcon(
                      QiaoyueIcons.video,
                      size: 24,
                      color: qy.termInk,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.m),
                  Text(
                    _error ?? '无法在应用内播放此视频',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 14,
                      height: 21 / 14,
                      color: qy.termInk,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.l),
                  Wrap(
                    spacing: AppSpacing.s,
                    runSpacing: AppSpacing.s,
                    alignment: WrapAlignment.center,
                    children: [
                      FilledButton.icon(
                        key: const ValueKey('video-error-open-external'),
                        style: AppControlStyle.inkPrimary(
                          context,
                          compact: true,
                        ),
                        onPressed: () =>
                            unawaited(_openExternally(panelContext)),
                        icon: const QiaoyueIcon(
                          QiaoyueIcons.externalOpen,
                          size: 16,
                        ),
                        label: const Text('用其他应用打开'),
                      ),
                      OutlinedButton.icon(
                        key: const ValueKey('video-error-retry'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: qy.termInk,
                          side: BorderSide(color: qy.termLine),
                          shape: const RoundedRectangleBorder(
                            borderRadius: AppRadius.controlAll,
                          ),
                        ),
                        onPressed: () => unawaited(_openPlayer()),
                        icon: QiaoyueIcon(
                          QiaoyueIcons.retry,
                          size: 15,
                          color: qy.termInk,
                        ),
                        label: const Text('重试'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final videoSize = _displayVideoSize();
    final aspect = videoSize == null || videoSize.height <= 0
        ? (16 / 9)
        : (videoSize.width / videoSize.height).clamp(0.25, 4.0);
    final quarterTurns = ((state.rotationDegrees ~/ 90) % 4 + 4) % 4;
    final playing = state.status == VideoPlaybackStatus.playing;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        if (_fullscreen) {
          setState(() => _showFullscreenControls = !_showFullscreenControls);
          if (_showFullscreenControls) _scheduleHideFullscreenControls();
        } else {
          _togglePlayPause();
        }
      },
      child: ColoredBox(
        color: qy.term,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Center(
              child: AspectRatio(
                aspectRatio: aspect,
                child: RotatedBox(
                  quarterTurns: quarterTurns,
                  child: Texture(
                    key: ValueKey('video-texture-${state.textureId}'),
                    textureId: state.textureId!,
                  ),
                ),
              ),
            ),
            if (!playing)
              GestureDetector(
                onTap: _togglePlayPause,
                child: Container(
                  key: const ValueKey('video-center-play'),
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    color: qy.surface,
                    borderRadius: AppRadius.cardAll,
                    border: Border.all(color: qy.line),
                  ),
                  alignment: Alignment.center,
                  child: QiaoyueIcon(
                    QiaoyueIcons.resume,
                    size: 24,
                    color: qy.ink,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildControls({required bool darkChrome}) {
    final state = _playerState;
    final hasVideo = !_loading && _error == null && state != null;
    final pos = _scrubbing ? _scrubPositionMs : (state?.positionMs ?? 0);
    return VideoPlaybackControls(
      playing: state?.status == VideoPlaybackStatus.playing,
      muted: state?.muted ?? false,
      positionMs: pos,
      durationMs: state?.durationMs ?? 0,
      speed: state?.speed ?? 1.0,
      fullscreen: _fullscreen,
      enabled: hasVideo,
      darkChrome: darkChrome,
      onTogglePlay: _togglePlayPause,
      onToggleMute: _toggleMute,
      onCycleSpeed: _cycleSpeed,
      onToggleFullscreen: () => unawaited(_setFullscreen(!_fullscreen)),
      onScrubStart: _handleScrubStart,
      onScrubChanged: _handleScrubChanged,
      onScrubEnd: (v) => unawaited(_handleScrubEnd(v)),
    );
  }

  Widget _buildFullscreenView() {
    final qy = context.qy;
    return ScaffoldMessenger(
      child: Scaffold(
        backgroundColor: qy.term,
        body: Builder(
          builder: (fsContext) => SafeArea(
            child: Column(
              children: [
                if (_showFullscreenControls)
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: qy.term,
                      border: Border(bottom: BorderSide(color: qy.termLine)),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.s,
                        vertical: AppSpacing.xs,
                      ),
                      child: Row(
                        children: [
                          IconButton(
                            key: const ValueKey('video-fullscreen-back'),
                            tooltip: '退出全屏',
                            onPressed: () => unawaited(_setFullscreen(false)),
                            icon: QiaoyueIcon(
                              QiaoyueIcons.exitFullscreen,
                              size: 20,
                              color: qy.termInk,
                            ),
                          ),
                          Expanded(
                            child: Text(
                              widget.attachment.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: QiaoyueTypography.serif(
                                fontSize: 16,
                                height: 22,
                                fontWeight: FontWeight.w600,
                                color: qy.termInk,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: '用其他应用打开',
                            onPressed: () =>
                                unawaited(_openExternally(fsContext)),
                            icon: QiaoyueIcon(
                              QiaoyueIcons.externalOpen,
                              size: 19,
                              color: qy.termInk,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                Expanded(child: _buildViewport(fsContext)),
                if (_showFullscreenControls) _buildControls(darkChrome: true),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return PopScope<void>(
      canPop: !_fullscreen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _fullscreen) {
          unawaited(_setFullscreen(false));
        }
      },
      child: _fullscreen
          ? _buildFullscreenView()
          : AppMediaPreviewPanel(
              title: widget.attachment.name,
              subtitle: _subtitleLabel(),
              actions: [
                Builder(
                  builder: (panelContext) => IconButton(
                    key: const ValueKey('video-open-external'),
                    tooltip: '用其他应用打开',
                    onPressed: () => unawaited(_openExternally(panelContext)),
                    icon: QiaoyueIcon(
                      QiaoyueIcons.externalOpen,
                      size: 18,
                      color: qy.ink2,
                    ),
                  ),
                ),
                Builder(
                  builder: (panelContext) => IconButton(
                    key: const ValueKey('video-save-file'),
                    tooltip: _savedRecently ? '已保存视频' : '保存视频',
                    onPressed: _saving
                        ? null
                        : () => unawaited(_saveVideo(panelContext)),
                    icon: _saving
                        ? const AppLoadingIndicator.small(
                            semanticsLabel: '正在保存视频',
                          )
                        : QiaoyueIcon(
                            _savedRecently
                                ? QiaoyueIcons.confirm
                                : QiaoyueIcons.exportOut,
                            size: 19,
                            color: _savedRecently ? qy.ready : qy.ink2,
                          ),
                  ),
                ),
              ],
              body: Builder(builder: _buildViewport),
              footer: _buildControls(darkChrome: false),
            ),
    );
  }
}

String _formatSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}
