import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show SelectedContent;

/// 会话内的临时选区；与菜单、侧栏共用当前页面的本地返回层级。
class ChatSelectionController extends ChangeNotifier {
  _ChatSelectionAreaState? _selectedArea;
  LocalHistoryEntry? _history;

  bool get hasSelection => _selectedArea != null;

  void _select(_ChatSelectionAreaState area) {
    if (_selectedArea == area) return;
    // SDK 已请求新选区的焦点，清理旧选区不撤销这次焦点交接。
    clearSelection(unfocus: false);
    _selectedArea = area;
    final route = ModalRoute.of(area.context);
    if (route != null) {
      late final LocalHistoryEntry entry;
      entry = LocalHistoryEntry(
        impliesAppBarDismissal: false,
        onRemove: () {
          if (_history != entry) return;
          _history = null;
          clearSelection();
        },
      );
      _history = entry;
      route.addLocalHistoryEntry(entry);
    }
    notifyListeners();
  }

  void _deselect(_ChatSelectionAreaState area) {
    if (_selectedArea != area) return;
    _selectedArea = null;
    final entry = _history;
    _history = null;
    entry?.remove();
    notifyListeners();
  }

  void clearSelection({bool unfocus = true}) {
    final area = _selectedArea;
    if (area == null) return;
    _deselect(area);
    if (area.mounted) area._clearSelection(unfocus: unfocus);
  }

  @override
  void dispose() {
    _selectedArea = null;
    final entry = _history;
    _history = null;
    entry?.remove();
    super.dispose();
  }
}

class ChatSelectionScope extends InheritedWidget {
  const ChatSelectionScope({
    required this.controller,
    required super.child,
    super.key,
  });

  final ChatSelectionController controller;

  static ChatSelectionController? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<ChatSelectionScope>()
      ?.controller;

  @override
  bool updateShouldNotify(ChatSelectionScope oldWidget) =>
      controller != oldWidget.controller;
}

/// 保留 SDK 的长按、选择手柄和复制菜单，不让触摸横拖抢占阅读手势。
class ChatSelectionArea extends StatefulWidget {
  const ChatSelectionArea({required this.child, super.key});

  final Widget child;

  @override
  State<ChatSelectionArea> createState() => _ChatSelectionAreaState();
}

class _ChatSelectionAreaState extends State<ChatSelectionArea> {
  final _selectionKey = GlobalKey<SelectionAreaState>();
  final _childKey = GlobalKey();
  FocusNode? _focusNode;
  ChatSelectionController? _controller;
  ValueNotifier<bool>? _scrollingNotifier;
  bool _selectionMounted = false;
  bool _hasSelection = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final controller = ChatSelectionScope.maybeOf(context);
    if (_controller != controller) {
      _controller?._deselect(this);
      _controller = controller;
      if (_hasSelection) _controller?._select(this);
    }

    if (!_selectionMounted) {
      final scrolling = Scrollable.maybeOf(context)
          ?.position
          .isScrollingNotifier;
      if (scrolling == null || !scrolling.value) {
        _detachScrollListener();
        _selectionMounted = true;
      } else if (_scrollingNotifier != scrolling) {
        _detachScrollListener();
        _scrollingNotifier = scrolling;
        scrolling.addListener(_onScrollingChanged);
      }
    }
  }

  void _onScrollingChanged() {
    if (_scrollingNotifier?.value == false) {
      _detachScrollListener();
      if (mounted && !_selectionMounted) {
        setState(() => _selectionMounted = true);
      }
    }
  }

  void _detachScrollListener() {
    _scrollingNotifier?.removeListener(_onScrollingChanged);
    _scrollingNotifier = null;
  }

  void _onSelectionChanged(SelectedContent? content) {
    _hasSelection = content != null && content.plainText.isNotEmpty;
    if (_hasSelection) {
      _controller?._select(this);
    } else {
      _controller?._deselect(this);
    }
  }

  void _clearSelection({bool unfocus = true}) {
    final region = _selectionKey.currentState?.selectableRegion;
    region?.hideToolbar();
    region?.clearSelection();
    if (unfocus) _focusNode?.unfocus();
  }

  @override
  void dispose() {
    _detachScrollListener();
    _controller?._deselect(this);
    _focusNode?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final keyedChild = KeyedSubtree(key: _childKey, child: widget.child);
    if (!_selectionMounted) return keyedChild;
    final focusNode = _focusNode ??= FocusNode(
      debugLabel: 'Chat message selection',
    );
    return SelectionArea(
      key: _selectionKey,
      focusNode: focusNode,
      onSelectionChanged: _onSelectionChanged,
      child: _ChatSelectionGestures(child: keyedChild),
    );
  }
}

class _ChatSelectionGestures extends StatefulWidget {
  const _ChatSelectionGestures({required this.child});

  final Widget child;

  @override
  State<_ChatSelectionGestures> createState() => _ChatSelectionGesturesState();
}

class _ChatSelectionGesturesState extends State<_ChatSelectionGestures> {
  RawGestureDetectorState? _patchedDetector;
  RawGestureDetector? _patchedWidget;
  DeviceGestureSettings? _patchedSettings;

  @override
  Widget build(BuildContext context) {
    if (Theme.of(context).platform != TargetPlatform.android) {
      _patchedDetector = null;
      _patchedWidget = null;
      _patchedSettings = null;
      return widget.child;
    }
    final settings = MediaQuery.gestureSettingsOf(context);
    // SelectableRegion 会随屏幕方向变化重建 RawGestureDetector，此处同步订阅以防漏补丁。
    MediaQuery.maybeOrientationOf(context);
    // replaceGestureRecognizers 是 SDK 的布局期 API；此处只适配紧邻的
    // SelectionArea，不遍历或修改正文内的横滚、按钮和文本输入识别器。
    return LayoutBuilder(
      builder: (context, _) {
        final detector = context
            .findAncestorStateOfType<RawGestureDetectorState>()!;
        final detectorWidget = detector.widget;
        // RawGestureDetector.didUpdateWidget 每次都会用 SelectableRegion 持有的同一个
        // gestures Map 重跑初始化并把 eagerVictoryOnDrag 重置为 true；必须按
        // RawGestureDetector 实例本身去重，而非按 Map 引用去重。
        if (identical(detector, _patchedDetector) &&
            identical(detectorWidget, _patchedWidget) &&
            _patchedSettings == settings) {
          return widget.child;
        }
        _patchedDetector = detector;
        _patchedWidget = detectorWidget;
        _patchedSettings = settings;
        final gestures = Map<Type, GestureRecognizerFactory>.of(
          detectorWidget.gestures,
        );
        if (gestures[TapAndHorizontalDragGestureRecognizer]
            case final GestureRecognizerFactory<
                  TapAndHorizontalDragGestureRecognizer
                >
                factory) {
          gestures[TapAndHorizontalDragGestureRecognizer] =
              GestureRecognizerFactoryWithHandlers<
                TapAndHorizontalDragGestureRecognizer
              >(factory.constructor, (instance) {
                factory.initializer(instance);
                // SDK 的 Android 选择器在普通横拖时也会抢先胜出，即便
                // 该次触摸不支持拖动选择；等待侧栏/局部横滚决定手势归属。
                instance
                  ..eagerVictoryOnDrag = false
                  ..gestureSettings = settings;
              });
        }
        if (gestures[LongPressGestureRecognizer]
            case final GestureRecognizerFactory<LongPressGestureRecognizer>
                factory) {
          gestures[LongPressGestureRecognizer] =
              GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                factory.constructor,
                (instance) {
                  factory.initializer(instance);
                  instance.gestureSettings = settings;
                },
              );
        }
        detector.replaceGestureRecognizers(gestures);
        return widget.child;
      },
    );
  }
}
