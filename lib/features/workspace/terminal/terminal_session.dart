import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:xterm2/xterm.dart';

import '../../../core/error/failure.dart';
import '../../../core/utils/logger.dart';
import 'terminal_backend.dart';

/// 交互式终端会话状态。
enum TerminalSessionStatus { connecting, connected, exited, error }

/// 移动端虚拟修饰键状态（关闭 / 单次触发 / 锁定）。
enum TerminalModifierState { off, armed, locked }

/// 轻量不可变终端会话元信息，用于标签栏、工作台徽章与顶栏渲染。
@immutable
class TerminalSessionSnapshot {
  const TerminalSessionSnapshot({
    required this.id,
    required this.status,
    required this.backendKind,
    required this.backendLabel,
    required this.cwd,
    required this.cols,
    required this.rows,
    this.title,
    this.exitInfo,
    this.errorMessage,
    this.ctrlState = TerminalModifierState.off,
    this.altState = TerminalModifierState.off,
  });

  final String id;
  final TerminalSessionStatus status;
  final TerminalBackendKind backendKind;
  final String backendLabel;
  final String cwd;
  final int cols;
  final int rows;
  final String? title;
  final TerminalExitInfo? exitInfo;
  final String? errorMessage;
  final TerminalModifierState ctrlState;
  final TerminalModifierState altState;

  bool get isActive =>
      status == TerminalSessionStatus.connecting ||
      status == TerminalSessionStatus.connected;

  String get displayTitle {
    final t = title?.trim();
    if (t != null && t.isNotEmpty) return t;
    return backendLabel;
  }

  TerminalSessionSnapshot copyWith({
    TerminalSessionStatus? status,
    TerminalBackendKind? backendKind,
    String? backendLabel,
    String? cwd,
    int? cols,
    int? rows,
    String? title,
    bool clearTitle = false,
    TerminalExitInfo? exitInfo,
    bool clearExitInfo = false,
    String? errorMessage,
    bool clearErrorMessage = false,
    TerminalModifierState? ctrlState,
    TerminalModifierState? altState,
  }) => TerminalSessionSnapshot(
    id: id,
    status: status ?? this.status,
    backendKind: backendKind ?? this.backendKind,
    backendLabel: backendLabel ?? this.backendLabel,
    cwd: cwd ?? this.cwd,
    cols: cols ?? this.cols,
    rows: rows ?? this.rows,
    title: clearTitle ? null : (title ?? this.title),
    exitInfo: clearExitInfo ? null : (exitInfo ?? this.exitInfo),
    errorMessage: clearErrorMessage
        ? null
        : (errorMessage ?? this.errorMessage),
    ctrlState: ctrlState ?? this.ctrlState,
    altState: altState ?? this.altState,
  );
}

class _ImmediateStringSink implements Sink<String> {
  _ImmediateStringSink(this._onChunk);
  final void Function(String chunk) _onChunk;

  @override
  void add(String chunk) {
    if (chunk.isNotEmpty) _onChunk(chunk);
  }

  @override
  void close() {}
}

/// 单个交互式 PTY 终端会话：管理 `xterm2` `Terminal` 缓冲、UTF-8 流式解码、
/// 防抖 `SIGWINCH`、有序写入队列以及移动端 `Ctrl`/`Alt` 虚拟修饰键转换。
class TerminalSession extends ChangeNotifier {
  TerminalSession({
    required this.id,
    required TerminalBackendKind initialKind,
    required String initialLabel,
    required String initialCwd,
    int maxLines = 5000,
    this.onMetaChanged,
  }) : controller = TerminalController(),
       _snapshot = TerminalSessionSnapshot(
         id: id,
         status: TerminalSessionStatus.connecting,
         backendKind: initialKind,
         backendLabel: initialLabel,
         cwd: initialCwd,
         cols: 80,
         rows: 24,
       ) {
    terminal = Terminal(
      maxLines: maxLines,
      platform: TerminalTargetPlatform.linux,
      onTitleChange: _handleTitleChange,
      onCurrentDirectoryChange: _handleCwdChange,
      onOutput: _handleTerminalOutput,
      onResize: _handleTerminalResize,
    );
    _utf8Sink = const Utf8Decoder(allowMalformed: true)
        .startChunkedConversion(_ImmediateStringSink(_writeToTerminal));
  }

  final String id;
  final VoidCallback? onMetaChanged;
  late final Terminal terminal;
  final TerminalController controller;

  late ByteConversionSink _utf8Sink;
  TerminalBackend? _backend;
  TerminalSessionSnapshot _snapshot;
  Timer? _resizeDebounce;
  Future<void> _writeChain = Future<void>.value();
  int _generation = 0;
  bool _disposed = false;

  TerminalSessionSnapshot get snapshot => _snapshot;

  void _update(TerminalSessionSnapshot next) {
    if (_disposed) return;
    _snapshot = next;
    notifyListeners();
    onMetaChanged?.call();
  }

  void _writeToTerminal(String chunk) {
    if (_disposed) return;
    terminal.write(chunk);
  }

  void _handleTitleChange(String title) {
    final trimmed = title.trim();
    if (trimmed == _snapshot.title) return;
    _update(_snapshot.copyWith(title: trimmed, clearTitle: trimmed.isEmpty));
  }

  void _handleCwdChange(String cwd) {
    final trimmed = cwd.trim();
    if (trimmed.isEmpty || trimmed == _snapshot.cwd) return;
    _update(_snapshot.copyWith(cwd: trimmed));
  }

  void _handleTerminalResize(int cols, int rows, int _, int _) {
    final clampedCols = cols.clamp(1, 500);
    final clampedRows = rows.clamp(1, 500);
    if (clampedCols == _snapshot.cols && clampedRows == _snapshot.rows) return;
    _update(_snapshot.copyWith(cols: clampedCols, rows: clampedRows));
    _resizeDebounce?.cancel();
    _resizeDebounce = Timer(const Duration(milliseconds: 40), () {
      if (_disposed) return;
      final backend = _backend;
      if (backend != null &&
          _snapshot.status == TerminalSessionStatus.connected) {
        unawaited(
          backend.resize(clampedRows, clampedCols).catchError((Object error) {
            AppLogger.warning('终端窗口尺寸同步失败 (${error.runtimeType})');
          }),
        );
      }
    });
  }

  void _handleTerminalOutput(String data) {
    if (_disposed || data.isEmpty) return;
    final transformed = _applySoftModifiers(data);
    sendRawBytes(Uint8List.fromList(utf8.encode(transformed)));
  }

  /// 将手机软键盘输入的单字符与虚拟 `Ctrl` / `Alt` 修饰键组合为标准控制序列。
  String _applySoftModifiers(String data) {
    final ctrlActive = _snapshot.ctrlState != TerminalModifierState.off;
    final altActive = _snapshot.altState != TerminalModifierState.off;
    if (!ctrlActive && !altActive) return data;
    if (data.length != 1) return data;

    var code = data.codeUnitAt(0);
    String result = data;

    if (ctrlActive) {
      if (code >= 0x61 && code <= 0x7A) {
        // a..z -> 0x01..0x1A
        code = code - 0x60;
        result = String.fromCharCode(code);
      } else if (code >= 0x41 && code <= 0x5A) {
        // A..Z -> 0x01..0x1A
        code = code - 0x40;
        result = String.fromCharCode(code);
      } else if (code >= 0x5B && code <= 0x5F) {
        // [ \ ] ^ _ -> 0x1B..0x1F
        code = code - 0x40;
        result = String.fromCharCode(code);
      } else if (code == 0x20 || code == 0x40) {
        // Space or @ -> NUL
        result = '\x00';
      }
    }

    if (altActive) {
      result = '\x1b$result';
    }

    final nextCtrl = _snapshot.ctrlState == TerminalModifierState.armed
        ? TerminalModifierState.off
        : _snapshot.ctrlState;
    final nextAlt = _snapshot.altState == TerminalModifierState.armed
        ? TerminalModifierState.off
        : _snapshot.altState;
    if (nextCtrl != _snapshot.ctrlState || nextAlt != _snapshot.altState) {
      _update(_snapshot.copyWith(ctrlState: nextCtrl, altState: nextAlt));
    }
    return result;
  }

  void toggleCtrl({bool lock = false}) {
    if (_disposed) return;
    final next = lock
        ? (_snapshot.ctrlState == TerminalModifierState.locked
              ? TerminalModifierState.off
              : TerminalModifierState.locked)
        : switch (_snapshot.ctrlState) {
            TerminalModifierState.off => TerminalModifierState.armed,
            TerminalModifierState.armed => TerminalModifierState.off,
            TerminalModifierState.locked => TerminalModifierState.off,
          };
    _update(_snapshot.copyWith(ctrlState: next));
  }

  void toggleAlt({bool lock = false}) {
    if (_disposed) return;
    final next = lock
        ? (_snapshot.altState == TerminalModifierState.locked
              ? TerminalModifierState.off
              : TerminalModifierState.locked)
        : switch (_snapshot.altState) {
            TerminalModifierState.off => TerminalModifierState.armed,
            TerminalModifierState.armed => TerminalModifierState.off,
            TerminalModifierState.locked => TerminalModifierState.off,
          };
    _update(_snapshot.copyWith(altState: next));
  }

  void sendKey(TerminalKey key) {
    if (_disposed) return;
    final ctrl = _snapshot.ctrlState != TerminalModifierState.off;
    final alt = _snapshot.altState != TerminalModifierState.off;
    terminal.keyInput(key, ctrl: ctrl, alt: alt);
    final nextCtrl = _snapshot.ctrlState == TerminalModifierState.armed
        ? TerminalModifierState.off
        : _snapshot.ctrlState;
    final nextAlt = _snapshot.altState == TerminalModifierState.armed
        ? TerminalModifierState.off
        : _snapshot.altState;
    if (nextCtrl != _snapshot.ctrlState || nextAlt != _snapshot.altState) {
      _update(_snapshot.copyWith(ctrlState: nextCtrl, altState: nextAlt));
    }
  }

  void sendText(String text) {
    if (_disposed || text.isEmpty) return;
    terminal.textInput(text);
  }

  void paste(String text) {
    if (_disposed || text.isEmpty) return;
    terminal.paste(text);
  }

  void sendInterrupt() {
    if (_disposed) return;
    sendRawBytes(Uint8List.fromList(const [0x03]));
  }

  void clearScreen() {
    if (_disposed) return;
    terminal.buffer.clear();
    terminal.buffer.setCursor(0, 0);
    if (_snapshot.status == TerminalSessionStatus.connected) {
      // 发送 Ctrl-L 触发交互式 Shell 重绘提示符。
      sendRawBytes(Uint8List.fromList(const [0x0C]));
    }
  }

  String? selectedText() {
    if (_disposed) return null;
    final selection = controller.selection;
    if (selection == null) return null;
    final text = terminal.buffer.getText(selection);
    return text.isEmpty ? null : text;
  }

  void sendRawBytes(Uint8List bytes) {
    if (_disposed || bytes.isEmpty) return;
    final backend = _backend;
    final gen = _generation;
    if (backend == null ||
        _snapshot.status != TerminalSessionStatus.connected) {
      return;
    }
    _writeChain = _writeChain.then((_) async {
      if (_disposed || _generation != gen) return;
      try {
        await backend.write(bytes);
      } on Object catch (error) {
        AppLogger.warning('终端写入失败 (${error.runtimeType})');
      }
    });
  }

  /// 启动或重启底层 PTY 后端；通过代际计数避免旧后端异步回调污染新会话。
  Future<void> attachAndStart(TerminalBackend backend) async {
    if (_disposed) return;
    final gen = ++_generation;
    final previous = _backend;
    _backend = backend;
    if (previous != null) {
      try {
        await previous.close();
      } on Object {
        // 旧后端关闭失败不阻塞重启。
      }
    }
    if (_disposed || _generation != gen) return;
    // 重置 UTF-8 增量解码器，避免残留半字节序列。
    _utf8Sink.close();
    _utf8Sink = const Utf8Decoder(allowMalformed: true)
        .startChunkedConversion(_ImmediateStringSink(_writeToTerminal));

    _update(
      _snapshot.copyWith(
        status: TerminalSessionStatus.connecting,
        backendKind: backend.kind,
        backendLabel: backend.label,
        cwd: backend.initialCwd,
        clearExitInfo: true,
        clearErrorMessage: true,
      ),
    );

    final initialRows = terminal.viewHeight > 0
        ? terminal.viewHeight
        : _snapshot.rows;
    final initialCols = terminal.viewWidth > 0
        ? terminal.viewWidth
        : _snapshot.cols;

    try {
      await backend.start(
        rows: initialRows,
        cols: initialCols,
        onOutput: (bytes) {
          if (_disposed || _generation != gen) return;
          _utf8Sink.add(bytes);
        },
        onExit: (exitInfo) {
          if (_disposed || _generation != gen) return;
          _utf8Sink.close();
          _utf8Sink = const Utf8Decoder(allowMalformed: true)
              .startChunkedConversion(_ImmediateStringSink(_writeToTerminal));
          _update(
            _snapshot.copyWith(
              status: TerminalSessionStatus.exited,
              exitInfo: exitInfo,
              errorMessage: exitInfo.error,
            ),
          );
        },
      );
      if (_disposed || _generation != gen) {
        await backend.close();
        return;
      }
      _update(
        _snapshot.copyWith(
          status: TerminalSessionStatus.connected,
          cols: initialCols,
          rows: initialRows,
        ),
      );
      // 启动完成后再同步一次当前视图尺寸，避免布局完成先于启动完成。
      final latestRows = terminal.viewHeight;
      final latestCols = terminal.viewWidth;
      if (latestRows > 0 &&
          latestCols > 0 &&
          (latestRows != initialRows || latestCols != initialCols)) {
        unawaited(
          backend.resize(latestRows, latestCols).catchError((Object _) {}),
        );
      }
    } on Failure catch (failure) {
      if (_disposed || _generation != gen) return;
      _update(
        _snapshot.copyWith(
          status: TerminalSessionStatus.error,
          errorMessage: failure.userMessage,
        ),
      );
    } on Object catch (error) {
      if (_disposed || _generation != gen) return;
      AppLogger.error('交互终端启动失败 (${error.runtimeType})');
      _update(
        _snapshot.copyWith(
          status: TerminalSessionStatus.error,
          errorMessage: '终端启动失败，请检查运行环境配置',
        ),
      );
    }
  }

  /// 显式终止 PTY 进程组并释放全部资源。
  Future<void> terminateAndDispose() async {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _resizeDebounce?.cancel();
    _resizeDebounce = null;
    final backend = _backend;
    _backend = null;
    if (backend != null) {
      try {
        await backend.close();
      } on Object catch (error) {
        AppLogger.warning('关闭终端后端时出现异常 (${error.runtimeType})');
      }
    }
    _utf8Sink.close();
    controller.dispose();
    terminal.dispose();
    super.dispose();
  }
}
