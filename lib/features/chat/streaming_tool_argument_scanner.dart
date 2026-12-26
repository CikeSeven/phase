import 'dart:collection';
import 'dart:convert';

import '../browser/browser_tool.dart';
import '../tools/browser_tool_presentation.dart';
import '../tools/extension_tool_presentation.dart';
import '../tools/memory_history_redaction.dart';
import '../tools/subagent_tool_presentation.dart';
import '../tools/tool_ui_spec_panel.dart';
import 'streaming_tool_call.dart';

/// 增量式工具 JSON 参数扫描器：在流式接收期间均摊 O(1) 提取展示所需的轻量信息。
///
/// 输入：流式到达的 UTF-8 JSON 字符串片段（允许在任意字符或转义序列处截断）。
/// 输出：提取后的 [StreamingToolArgumentPreview]（目的描述、目标路径/摘要、行数/字数/字节数及固定尾部预览窗）。
/// 副作用：仅维护本对象内部的词法与滑动窗口状态，不参与最终可执行参数解析。
class StreamingToolArgumentScanner {
  static const _maxKeyChars = 64;
  static const _maxDescriptionChars = 200;
  static const _maxShortFieldChars = 512;

  final List<_ContainerFrame> _stack = [];
  bool _inString = false;
  bool _escaping = false;
  int _unicodeDigitsRemaining = 0;
  int _unicodeCodeUnit = 0;
  bool _collectingKey = false;
  final StringBuffer _keyBuffer = StringBuffer();
  _TrackedField _activeField = _TrackedField.none;

  int _rawBytes = 0;
  final StringBuffer _description = StringBuffer();
  final StringBuffer _path = StringBuffer();
  final StringBuffer _url = StringBuffer();
  final StringBuffer _method = StringBuffer();
  final StringBuffer _pattern = StringBuffer();
  final StringBuffer _skillId = StringBuffer();
  final StringBuffer _name = StringBuffer();
  final StringBuffer _action = StringBuffer();
  final StringBuffer _direction = StringBuffer();
  final StringBuffer _server = StringBuffer();
  final StringBuffer _tool = StringBuffer();
  final StringBuffer _query = StringBuffer();
  final StringBuffer _relativePath = StringBuffer();
  final StringBuffer _firstQuery = StringBuffer();
  final StringBuffer _firstQuestion = StringBuffer();
  final StringBuffer _profile = StringBuffer();
  final StringBuffer _topic = StringBuffer();

  int _contentLines = 0;
  int _contentChars = 0;
  final _TailPreviewBuffer _contentPreview = _TailPreviewBuffer();

  int _promptChars = 0;
  final _TailPreviewBuffer _promptPreview = _TailPreviewBuffer();

  int _editNewLines = 0;
  bool _editNewSectionStarted = false;
  final _TailPreviewBuffer _editNewPreview = _TailPreviewBuffer();

  int _editOldLines = 0;
  bool _editOldSectionStarted = false;
  final _TailPreviewBuffer _editOldPreview = _TailPreviewBuffer();

  /// 追加一段尚未闭合的 JSON 参数片段。
  void addFragment(String fragment) {
    if (fragment.isEmpty) return;
    _rawBytes += utf8.encode(fragment).length;
    for (var i = 0; i < fragment.length; i++) {
      final codeUnit = fragment.codeUnitAt(i);
      if (_inString) {
        _consumeStringCodeUnit(codeUnit);
      } else {
        _consumeStructuralCodeUnit(codeUnit);
      }
    }
  }

  /// 按当前已知工具名与来源生成轻量预览快照（与参数键顺序无关）。
  StreamingToolArgumentPreview snapshot({
    required String toolName,
    required bool isMcp,
  }) {
    final rawDescription = isMcp ? null : _normalizeSingleLine(_description);
    final description =
        rawDescription != null && isMemoryHistoryToolName(toolName)
        ? (_inString &&
                  _activeField == _TrackedField.description &&
                  mayContainUnclosedSecret(rawDescription)
              ? null
              : switch (redactMemoryHistoryText(rawDescription)) {
                  '' => null,
                  final safe => safe,
                })
        : rawDescription;
    final isCommand = StreamingToolCall.isCommandTool(toolName);
    final isFileWrite = StreamingToolCall.isFileWriteTool(toolName);
    final isLongText = StreamingToolCall.isLongTextTool(toolName);

    final String? target;
    if (isMcp || isCommand) {
      target = null;
    } else {
      target = _resolveTarget(toolName);
    }

    var lineCount = 0;
    var charCount = 0;
    var previewText = '';
    if (isFileWrite) {
      if (toolName == 'write_file') {
        lineCount = _contentLines;
        previewText = _contentPreview.build();
      } else {
        // edit_file 优先展示新代码替换段；尚未进入 newText 时回退展示 oldText 避免干等。
        if (_editNewLines > 0) {
          lineCount = _editNewLines;
          previewText = _editNewPreview.build();
        } else {
          lineCount = _editOldLines;
          previewText = _editOldPreview.build();
        }
      }
    } else if (isLongText) {
      if (toolName == 'write_memory' || toolName == 'update_memory') {
        // 记忆正文在参数未收口前无法可靠脱敏跨片 URL 与凭据，流式阶段仅显示已接收字数。
        charCount = _contentChars;
        previewText = '';
      } else {
        charCount = _promptChars;
        previewText = _promptPreview.build();
      }
    }

    return StreamingToolArgumentPreview(
      description: description,
      target: target,
      lineCount: lineCount,
      charCount: charCount,
      rawBytes: _rawBytes,
      previewText: previewText,
    );
  }

  String? _resolveTarget(String toolName) {
    final path = _normalizeSingleLine(_path);
    final url = _normalizeSingleLine(_url);
    final method = _normalizeSingleLine(_method);
    final pattern = _normalizeSingleLine(_pattern);
    final skillId = _normalizeSingleLine(_skillId);
    final name = _normalizeSingleLine(_name);
    final action = _normalizeSingleLine(_action);
    final direction = _normalizeSingleLine(_direction);
    final server = _normalizeSingleLine(_server);
    final tool = _normalizeSingleLine(_tool);
    final query = _normalizeSingleLine(_query);
    final relativePath = _normalizeSingleLine(_relativePath);
    final firstQuery = _normalizeSingleLine(_firstQuery);
    final firstQuestion = _normalizeSingleLine(_firstQuestion);
    final profile = _normalizeSingleLine(_profile);
    final topic = _normalizeSingleLine(_topic);
    final skillTarget = name ?? skillId;
    return switch (toolName) {
      'write_file' || 'edit_file' || 'read_file' || 'list_files' => path,
      'video_metadata' => '视频信息',
      'video_read' => '视频片段',
      'grep' || 'find' => pattern,
      'read_memory' || 'search_history' => _safeStreamingQueryTarget(query),
      'http_request' => switch ((method, url)) {
        (final String m, final String u) => '$m $u',
        (null, final String u) => u,
        (final String m, null) => m,
        _ => null,
      },
      'web_fetch' => url,
      'browser' => _formatStreamingActionTarget(
        action == null
            ? null
            : browserActionShortLabel(action, direction: direction),
        url == null
            ? null
            : switch (compactBrowserUrlForDisplay(url)) {
                '' => null,
                final compact => compact,
              },
      ),
      'web_search' => firstQuery,
      r'$web_search' => query ?? firstQuery,
      'read_skill' => switch ((skillTarget, relativePath)) {
        (final String id, final String rel) when rel != 'SKILL.md' =>
          '$id / $rel',
        (final String id, _) => id,
        _ => null,
      },
      'read_ui_spec' => topic == null ? null : uiSpecTopicLabel(topic),
      'manage_skill' => _formatStreamingActionTarget(
        action == null ? null : manageSkillActionShortLabel(action),
        name ?? (url == null ? null : shortenGitHubUrl(url)) ?? path,
      ),
      'manage_mcp' => _formatStreamingActionTarget(
        action == null ? null : manageMcpActionShortLabel(action),
        name ?? server,
      ),
      'tool_search' => tool ?? query ?? server,
      'mcp_search' => tool ?? query ?? server,
      'mcp_call' => switch ((server, tool)) {
        (final String s, final String t) => '$s · $t',
        (final String s, null) => s,
        (null, final String t) => t,
        _ => null,
      },
      'mcp_resource' => _formatStreamingActionTarget(
        action == 'read' ? '读取资源' : (action == 'list' ? '列出资源' : null),
        server ?? path,
      ),
      'mcp_prompt' => _formatStreamingActionTarget(
        action == 'get' ? '获取提示词' : (action == 'list' ? '列出提示词' : null),
        name ?? server,
      ),
      'delegate_task' =>
        profile == null ? null : subagentProfileShortLabel(profile),
      'ask_question' => firstQuestion,
      'generate_image' || 'generate_video' =>
        _promptPreview.build().trim().isEmpty
            ? null
            : _promptPreview.build().replaceAll(RegExp(r'\s+'), ' ').trim(),
      _ => null,
    };
  }

  void _consumeStructuralCodeUnit(int codeUnit) {
    switch (codeUnit) {
      case 0x7B: // {
        final parentKey = _stack.isNotEmpty && _stack.last.isObject
            ? _stack.last.currentKey
            : null;
        _stack.add(_ContainerFrame.object(parentKey: parentKey));
      case 0x5B: // [
        final parentKey = _stack.isNotEmpty && _stack.last.isObject
            ? _stack.last.currentKey
            : null;
        _stack.add(_ContainerFrame.array(parentKey: parentKey));
      case 0x7D: // }
      case 0x5D: // ]
        if (_stack.isNotEmpty) {
          _stack.removeLast();
        }
        if (_stack.isNotEmpty && _stack.last.isObject) {
          _stack.last.currentKey = null;
        }
      case 0x3A: // :
        if (_stack.isNotEmpty && _stack.last.isObject) {
          _stack.last.expectingKey = false;
        }
      case 0x2C: // ,
        if (_stack.isNotEmpty) {
          final top = _stack.last;
          if (top.isObject) {
            top.expectingKey = true;
            top.currentKey = null;
          } else {
            top.arrayIndex++;
          }
        }
      case 0x22: // "
        _beginString();
    }
  }

  void _beginString() {
    _inString = true;
    _escaping = false;
    _unicodeDigitsRemaining = 0;
    if (_stack.isNotEmpty && _stack.last.isObject && _stack.last.expectingKey) {
      _collectingKey = true;
      _keyBuffer.clear();
      _activeField = _TrackedField.none;
      return;
    }
    _collectingKey = false;
    _activeField = _resolveActiveField();
    if (_activeField == _TrackedField.editNewText) {
      _editNewSectionStarted = false;
      _editNewPreview.beginSection();
    } else if (_activeField == _TrackedField.editOldText) {
      _editOldSectionStarted = false;
      _editOldPreview.beginSection();
    }
  }

  _TrackedField _resolveActiveField() {
    if (_stack.length == 1 && _stack[0].isObject) {
      return switch (_stack[0].currentKey) {
        'description' => _TrackedField.description,
        'path' => _TrackedField.path,
        'url' => _TrackedField.url,
        'method' => _TrackedField.method,
        'pattern' => _TrackedField.pattern,
        'skillId' => _TrackedField.skillId,
        'name' => _TrackedField.name,
        'action' => _TrackedField.action,
        'direction' => _TrackedField.direction,
        'server' => _TrackedField.server,
        'tool' => _TrackedField.tool,
        'query' => _TrackedField.query,
        'relativePath' => _TrackedField.relativePath,
        'profile' => _TrackedField.profile,
        'topic' => _TrackedField.topic,
        'content' => _TrackedField.content,
        'prompt' => _TrackedField.prompt,
        _ => _TrackedField.none,
      };
    }
    if (_stack.length == 2 &&
        !_stack[1].isObject &&
        _stack[1].parentKey == 'queries' &&
        _stack[1].arrayIndex == 0) {
      return _TrackedField.firstQuery;
    }
    if (_stack.length == 3 &&
        !_stack[1].isObject &&
        _stack[1].parentKey == 'questions' &&
        _stack[1].arrayIndex == 0 &&
        _stack[2].isObject &&
        _stack[2].currentKey == 'question') {
      return _TrackedField.firstQuestion;
    }
    if (_stack.length == 3 &&
        !_stack[1].isObject &&
        _stack[1].parentKey == 'edits' &&
        _stack[2].isObject) {
      return switch (_stack[2].currentKey) {
        'newText' => _TrackedField.editNewText,
        'oldText' => _TrackedField.editOldText,
        _ => _TrackedField.none,
      };
    }
    return _TrackedField.none;
  }

  void _consumeStringCodeUnit(int codeUnit) {
    if (_unicodeDigitsRemaining > 0) {
      final hex = _hexDigit(codeUnit);
      if (hex < 0) {
        _unicodeDigitsRemaining = 0;
        _unicodeCodeUnit = 0;
        // 遇到非十六进制字符时按当前字符继续解析，避免卡死状态机。
        _consumeStringCodeUnit(codeUnit);
        return;
      }
      _unicodeCodeUnit = (_unicodeCodeUnit << 4) | hex;
      _unicodeDigitsRemaining--;
      if (_unicodeDigitsRemaining == 0) {
        _emitDecodedCodeUnit(_unicodeCodeUnit);
        _unicodeCodeUnit = 0;
      }
      return;
    }
    if (_escaping) {
      _escaping = false;
      switch (codeUnit) {
        case 0x6E: // n
          _emitDecodedCodeUnit(0x0A);
        case 0x72: // r
          _emitDecodedCodeUnit(0x0D);
        case 0x74: // t
          _emitDecodedCodeUnit(0x09);
        case 0x22: // "
          _emitDecodedCodeUnit(0x22);
        case 0x5C: // \
          _emitDecodedCodeUnit(0x5C);
        case 0x2F: // /
          _emitDecodedCodeUnit(0x2F);
        case 0x62: // b
          _emitDecodedCodeUnit(0x08);
        case 0x66: // f
          _emitDecodedCodeUnit(0x0C);
        case 0x75: // u
          _unicodeDigitsRemaining = 4;
          _unicodeCodeUnit = 0;
        default:
          _emitDecodedCodeUnit(codeUnit);
      }
      return;
    }
    if (codeUnit == 0x5C) {
      _escaping = true;
      return;
    }
    if (codeUnit == 0x22) {
      _inString = false;
      if (_collectingKey) {
        _collectingKey = false;
        if (_stack.isNotEmpty && _stack.last.isObject) {
          _stack.last.currentKey = _keyBuffer.toString();
        }
      }
      _activeField = _TrackedField.none;
      return;
    }
    _emitDecodedCodeUnit(codeUnit);
  }

  void _emitDecodedCodeUnit(int codeUnit) {
    if (_collectingKey) {
      if (_keyBuffer.length < _maxKeyChars) {
        _keyBuffer.writeCharCode(codeUnit);
      }
      return;
    }
    switch (_activeField) {
      case _TrackedField.none:
        return;
      case _TrackedField.description:
        if (_description.length < _maxDescriptionChars) {
          _description.writeCharCode(codeUnit);
        }
      case _TrackedField.path:
        if (_path.length < _maxShortFieldChars) _path.writeCharCode(codeUnit);
      case _TrackedField.url:
        if (_url.length < _maxShortFieldChars) _url.writeCharCode(codeUnit);
      case _TrackedField.method:
        if (_method.length < 24) _method.writeCharCode(codeUnit);
      case _TrackedField.pattern:
        if (_pattern.length < _maxShortFieldChars) {
          _pattern.writeCharCode(codeUnit);
        }
      case _TrackedField.skillId:
        if (_skillId.length < _maxShortFieldChars) {
          _skillId.writeCharCode(codeUnit);
        }
      case _TrackedField.name:
        if (_name.length < _maxShortFieldChars) {
          _name.writeCharCode(codeUnit);
        }
      case _TrackedField.action:
        if (_action.length < 64) {
          _action.writeCharCode(codeUnit);
        }
      case _TrackedField.direction:
        if (_direction.length < 32) {
          _direction.writeCharCode(codeUnit);
        }
      case _TrackedField.server:
        if (_server.length < _maxShortFieldChars) {
          _server.writeCharCode(codeUnit);
        }
      case _TrackedField.tool:
        if (_tool.length < _maxShortFieldChars) {
          _tool.writeCharCode(codeUnit);
        }
      case _TrackedField.query:
        if (_query.length < _maxShortFieldChars) {
          _query.writeCharCode(codeUnit);
        }
      case _TrackedField.relativePath:
        if (_relativePath.length < _maxShortFieldChars) {
          _relativePath.writeCharCode(codeUnit);
        }
      case _TrackedField.firstQuery:
        if (_firstQuery.length < _maxShortFieldChars) {
          _firstQuery.writeCharCode(codeUnit);
        }
      case _TrackedField.firstQuestion:
        if (_firstQuestion.length < _maxShortFieldChars) {
          _firstQuestion.writeCharCode(codeUnit);
        }
      case _TrackedField.profile:
        if (_profile.length < 32) {
          _profile.writeCharCode(codeUnit);
        }
      case _TrackedField.topic:
        if (_topic.length < 32) {
          _topic.writeCharCode(codeUnit);
        }
      case _TrackedField.content:
        if (_contentLines == 0) _contentLines = 1;
        if (codeUnit == 0x0A) _contentLines++;
        _contentChars++;
        _contentPreview.writeCodeUnit(codeUnit);
      case _TrackedField.prompt:
        _promptChars++;
        _promptPreview.writeCodeUnit(codeUnit);
      case _TrackedField.editNewText:
        if (!_editNewSectionStarted) {
          _editNewSectionStarted = true;
          _editNewLines++;
        }
        if (codeUnit == 0x0A) _editNewLines++;
        _editNewPreview.writeCodeUnit(codeUnit);
      case _TrackedField.editOldText:
        if (!_editOldSectionStarted) {
          _editOldSectionStarted = true;
          _editOldLines++;
        }
        if (codeUnit == 0x0A) _editOldLines++;
        _editOldPreview.writeCodeUnit(codeUnit);
    }
  }

  String? _safeStreamingQueryTarget(String? query) {
    if (query == null) return null;
    if (_inString &&
        _activeField == _TrackedField.query &&
        mayContainUnclosedSecret(query)) {
      return null;
    }
    final redacted = redactMemoryHistoryText(query);
    return redacted.isEmpty ? null : redacted;
  }

  static int _hexDigit(int codeUnit) {
    if (codeUnit >= 0x30 && codeUnit <= 0x39) return codeUnit - 0x30;
    if (codeUnit >= 0x41 && codeUnit <= 0x46) return codeUnit - 0x41 + 10;
    if (codeUnit >= 0x61 && codeUnit <= 0x66) return codeUnit - 0x61 + 10;
    return -1;
  }

  static String? _formatStreamingActionTarget(String? action, String? target) {
    if (action != null && target != null) return '$action · $target';
    return action ?? target;
  }

  static String? _normalizeSingleLine(StringBuffer buffer) {
    if (buffer.isEmpty) return null;
    final normalized = buffer
        .toString()
        .replaceAll(RegExp(r'[\r\n]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return normalized.isEmpty ? null : normalized;
  }
}

/// 扫描器对外产出的轻量参数预览。
class StreamingToolArgumentPreview {
  const StreamingToolArgumentPreview({
    this.description,
    this.target,
    this.lineCount = 0,
    this.charCount = 0,
    this.rawBytes = 0,
    this.previewText = '',
  });

  final String? description;
  final String? target;
  final int lineCount;
  final int charCount;
  final int rawBytes;
  final String previewText;
}

enum _TrackedField {
  none,
  description,
  path,
  url,
  method,
  pattern,
  skillId,
  name,
  action,
  server,
  tool,
  direction,
  query,
  relativePath,
  firstQuery,
  firstQuestion,
  profile,
  topic,
  content,
  prompt,
  editNewText,
  editOldText,
}

class _ContainerFrame {
  _ContainerFrame.object({this.parentKey}) : isObject = true;
  _ContainerFrame.array({this.parentKey}) : isObject = false;

  final bool isObject;
  final String? parentKey;
  bool expectingKey = true;
  String? currentKey;
  int arrayIndex = 0;
}

/// 固定行数的滑动尾部预览缓冲：控制内存与渲染成本恒定，防止长文件流卡顿界面。
class _TailPreviewBuffer {
  static const _maxLines = 28;
  static const _maxLineChars = 400;

  final Queue<String> _lines = Queue<String>();
  final StringBuffer _currentLine = StringBuffer();
  bool _hasAnyContent = false;
  bool _needsSectionBreak = false;

  void beginSection() {
    if (_hasAnyContent) {
      _needsSectionBreak = true;
    }
  }

  void writeCodeUnit(int codeUnit) {
    if (codeUnit == 0x0D) return;
    if (_needsSectionBreak) {
      _needsSectionBreak = false;
      _commitLine();
    }
    _hasAnyContent = true;
    if (codeUnit == 0x0A) {
      _commitLine();
      return;
    }
    if (_currentLine.length < _maxLineChars) {
      _currentLine.writeCharCode(codeUnit);
    }
  }

  void _commitLine() {
    _lines.addLast(_currentLine.toString());
    _currentLine.clear();
    while (_lines.length > _maxLines) {
      _lines.removeFirst();
    }
  }

  String build() {
    if (!_hasAnyContent) return '';
    if (_lines.isEmpty) return _currentLine.toString();
    final buffer = StringBuffer();
    for (final line in _lines) {
      buffer
        ..write(line)
        ..write('\n');
    }
    buffer.write(_currentLine.toString());
    return buffer.toString();
  }
}
