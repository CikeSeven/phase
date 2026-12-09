import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/models/tool_source.dart';
import 'package:phase/data/repositories/tool_call_repository.dart';
import 'package:phase/features/chat/chat_transcript.dart';
import 'package:phase/features/chat/choreography_primitives.dart';
import 'package:phase/features/chat/tool_confirmation_host.dart';
import 'package:phase/features/execution/application_names.dart';
import 'package:phase/features/execution/execution_controller.dart';
import 'package:phase/features/tools/ask_question_models.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/tools/tool_card.dart';
import 'package:phase/features/tools/tool_executor.dart';

class _MemoryToolCalls implements ToolCallRepository {
  _MemoryToolCalls(this._records);

  final Map<String, ToolCallRecord> _records;

  @override
  Stream<ToolCallRecord> watchById(String id) {
    final record = _records[id];
    if (record == null) return const Stream.empty();
    return Stream.value(record);
  }

  @override
  Stream<Map<String, ToolCallRecord>> watchByIds(List<String> ids) =>
      Stream.value({
        for (final id in ids)
          if (_records[id] != null) id: _records[id]!,
      });

  @override
  Future<ToolCallRecord> getById(String id) async => _records[id]!;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CardCase {
  const _CardCase({
    required this.label,
    required this.record,
    this.expectScrollablePreview = true,
    this.expectPinnedExpansion = true,
    this.requireFrame = true,
    this.maxPreviewScrollViewportHeight = 108.5,
  });

  final String label;
  final ToolCallRecord record;

  /// 是否具备可溢出长内容（预期在 windowPreview 下至少有一个内层垂直滚动区可滚动且受限高）。
  final bool expectScrollablePreview;

  /// 切换到 windowPinned 后内层滚动视口是否应比 windowPreview 更高。
  final bool expectPinnedExpansion;

  /// 是否必须检测到通栏边框/圆角面板外框（仅无截图纯文本 `capture_screen` 走无框纯文本布局）。
  final bool requireFrame;

  /// 预览态下内层滚动视口的合理上限（普通工具 108dp，浏览器 96dp，提问回看 180dp）。
  final double maxPreviewScrollViewportHeight;
}

/// 几何与结构双维度反截断断言：
/// 1. `ToolCard` 内绝不存在「垂直 Scrollable 嵌套另一个垂直 Scrollable」（防止外层 108dp
///    滚动壳包住已自带内层滚动区的面板）；
/// 2. 面板中每一个通栏边框卡片容器（`DecoratedBox` 含边框或圆角 / `Material` 含圆角）都不得
///    位于 `ToolCard` 内部的任何垂直 `Scrollable` 或 `AnimatedMaxHeightBox` 之下；
/// 3. 上述每一个面板外框在其到 `ToolCard` 之间的所有祖先 `RenderBox` 中必须完整落入垂直边界内
///    （`frameRect.bottom <= ancestorRect.bottom + 0.5` 且 `ancestorRect.height >= frameRect.height - 0.5`），
///    保证下半部分边框与圆角绝不被裁切。
void expectToolCardFrameUnclipped(
  WidgetTester tester,
  String recordId, {
  required String reason,
  bool requireFrame = true,
}) {
  final cardFinder = find.byKey(ValueKey('tool-card-$recordId'));
  final expansionFinder = find.byKey(ValueKey('tool-expansion-$recordId'));
  expect(cardFinder, findsOneWidget, reason: '$reason: 缺少 ToolCard');
  expect(expansionFinder, findsOneWidget, reason: '$reason: 缺少展开体部');

  final cardElement = tester.element(cardFinder);
  final expansionElement = tester.element(expansionFinder);
  final cardRect = tester.getRect(cardFinder);
  final expansionRect = tester.getRect(expansionFinder);
  expect(expansionRect.height, greaterThan(0), reason: '$reason: 展开区高度应 > 0');
  expect(
    expansionRect.bottom,
    lessThanOrEqualTo(cardRect.bottom + 0.5),
    reason: '$reason: 展开区底边超出 ToolCard',
  );

  // 1) 收集 ToolCard 内部全部垂直 Scrollable，校验不存在垂直 Scrollable 彼此嵌套。
  final verticalScrollElements = <Element>[];
  final scrollableFinder = find.descendant(
    of: cardFinder,
    matching: find.byType(Scrollable),
  );
  for (final element in scrollableFinder.evaluate()) {
    final widget = element.widget as Scrollable;
    if (widget.axis == Axis.vertical) {
      verticalScrollElements.add(element);
    }
  }
  final verticalScrollSet = verticalScrollElements.toSet();
  for (final scrollEl in verticalScrollElements) {
    scrollEl.visitAncestorElements((ancestor) {
      if (identical(ancestor, cardElement)) return false;
      expect(
        verticalScrollSet.contains(ancestor),
        isFalse,
        reason: '$reason: ToolCard 内部出现嵌套垂直 Scrollable，说明面板外框仍被外层滚动壳包裹',
      );
      return true;
    });
  }

  // 2) 查找展开区内所有通栏面板外框，校验：
  //    - 不处于 ToolCard 内任何垂直 Scrollable 或 AnimatedMaxHeightBox 之下；
  //    - 到 ToolCard 为止的每个祖先 RenderBox 都完整容纳该外框，不裁切其底边。
  final minFrameWidth = expansionRect.width * 0.72;
  final frameElements = <Element>[];

  void collectFrames(Element element) {
    final widget = element.widget;
    var isFrame = false;
    if (widget is DecoratedBox) {
      final dec = widget.decoration;
      if (dec is BoxDecoration &&
          (dec.border != null || dec.borderRadius != null)) {
        isFrame = true;
      }
    } else if (widget is Material && widget.borderRadius != null) {
      isFrame = true;
    }
    if (isFrame) {
      final ro = element.renderObject;
      if (ro is RenderBox &&
          ro.hasSize &&
          ro.size.width >= minFrameWidth &&
          ro.size.height >= 36.0) {
        frameElements.add(element);
      }
    }
    element.visitChildren(collectFrames);
  }

  expansionElement.visitChildren(collectFrames);

  if (requireFrame) {
    expect(
      frameElements,
      isNotEmpty,
      reason: '$reason: 展开区内应至少检测到一个面板外框，防止反截断检查空跑',
    );
  }

  for (final frameEl in frameElements) {
    final frameBox = frameEl.renderObject! as RenderBox;
    final frameTopLeft = frameBox.localToGlobal(Offset.zero);
    final frameRect = frameTopLeft & frameBox.size;

    frameEl.visitAncestorElements((ancestor) {
      if (identical(ancestor, cardElement)) return false;

      if (ancestor.widget is Scrollable &&
          (ancestor.widget as Scrollable).axis == Axis.vertical) {
        fail(
          '$reason: 面板外框(${frameEl.widget.runtimeType}, height=${frameRect.height.toStringAsFixed(1)}) '
          '被 ToolCard 内层垂直 Scrollable 包裹，底边会被视口截断',
        );
      }
      if (ancestor.widget is AnimatedMaxHeightBox) {
        fail(
          '$reason: 面板外框(${frameEl.widget.runtimeType}, height=${frameRect.height.toStringAsFixed(1)}) '
          '被外层 AnimatedMaxHeightBox 包裹，限高切换或预览态会截断面板外框底边',
        );
      }

      final ro = ancestor.renderObject;
      if (ro is RenderBox && ro.hasSize) {
        final ancTopLeft = ro.localToGlobal(Offset.zero);
        final ancRect = ancTopLeft & ro.size;
        expect(
          frameRect.top,
          greaterThanOrEqualTo(ancRect.top - 0.5),
          reason:
              '$reason: 面板外框顶边(${frameRect.top})被祖先 ${ancestor.widget.runtimeType}(top=${ancRect.top}) 截断',
        );
        expect(
          frameRect.bottom,
          lessThanOrEqualTo(ancRect.bottom + 0.5),
          reason:
              '$reason: 面板外框底边(${frameRect.bottom})超出祖先 ${ancestor.widget.runtimeType}(bottom=${ancRect.bottom})，下半部分被截断',
        );
        expect(
          ancRect.height,
          greaterThanOrEqualTo(frameRect.height - 0.5),
          reason:
              '$reason: 祖先 ${ancestor.widget.runtimeType} 高度(${ancRect.height})小于面板外框(${frameRect.height})，导致裁切',
        );
      }
      return true;
    });

    expect(
      frameRect.bottom,
      lessThanOrEqualTo(cardRect.bottom + 0.5),
      reason:
          '$reason: 面板外框底边(${frameRect.bottom})超出 ToolCard 底边(${cardRect.bottom})',
    );
  }
}

List<ScrollableState> _verticalScrollablesInCard(
  WidgetTester tester,
  String recordId,
) {
  final finder = find.descendant(
    of: find.byKey(ValueKey('tool-card-$recordId')),
    matching: find.byType(Scrollable),
  );
  return tester
      .stateList<ScrollableState>(finder)
      .where((s) => s.widget.axis == Axis.vertical)
      .toList();
}

void main() {
  final baseTime = DateTime(2026, 12, 9, 20, 0);

  ToolCallRecord makeRecord({
    required String id,
    required String toolName,
    Map<String, dynamic> arguments = const {},
    String? result,
    ToolCallStatus status = ToolCallStatus.succeeded,
    ExecutionChannel channel = ExecutionChannel.app,
    ToolPolicy defaultPolicy = ToolPolicy.allow,
    ToolSource? source,
    String? target,
    String? errorCode,
  }) => ToolCallRecord(
    id: id,
    runId: 'run-trunc',
    assistantMessageId: 'a-trunc',
    toolName: toolName,
    target: target,
    arguments: arguments,
    channel: channel,
    defaultPolicy: defaultPolicy,
    status: status,
    result: result,
    errorCode: errorCode,
    source: source,
    createdAt: baseTime,
    startedAt: baseTime,
    finishedAt:
        status == ToolCallStatus.succeeded || status == ToolCallStatus.failed
        ? baseTime.add(const Duration(seconds: 1))
        : null,
  );

  List<_CardCase> buildExhaustiveCases() {
    final longLines = List.generate(
      28,
      (i) => '第 ${i + 1} 行结构化内容数据记录 payload-${i + 1}',
    ).join('\n');

    final appItems = List.generate(
      25,
      (i) => {
        'name': '示例应用 ${i + 1}',
        'packageName': 'com.example.app${i + 1}',
        'installedAtMs': 1700000000000 + i * 1000,
        'sizeBytes': 1024 * (i + 1),
      },
    );

    final uiNodes = List.generate(
      25,
      (i) => {'id': 'n${i + 1}', 'text': '界面按钮控件 ${i + 1}', 'clickable': true},
    );

    final grepOutput = List.generate(
      20,
      (i) =>
          'lib/features/demo/file_${i + 1}.dart:${10 + i}: final hit$i = true;',
    ).join('\n');

    final findOutput = List.generate(
      22,
      (i) => 'lib/features/demo/module_${i + 1}/service_${i + 1}.dart',
    ).join('\n');

    final listFilesOutput = List.generate(
      22,
      (i) => i.isEven ? 'dir_${i + 1}/' : 'file_${i + 1}.dart',
    ).join('\n');

    return [
      // 1. 应用列表（用户明确反馈的典型截断场景：无查询参数 / 带查询参数 / 失败态）
      _CardCase(
        label: 'list_apps（纯应用列表）',
        record: makeRecord(
          id: 'case-list-apps',
          toolName: 'list_apps',
          result: jsonEncode({
            'applications': appItems,
            'total': 50,
            'nextOffset': 25,
          }),
        ),
      ),
      _CardCase(
        label: 'list_apps（带搜索条件+排序）',
        record: makeRecord(
          id: 'case-list-apps-query',
          toolName: 'list_apps',
          arguments: const {'query': '示例', 'sort': 'installedAt', 'offset': 5},
          result: jsonEncode({'applications': appItems, 'total': 25}),
        ),
      ),
      _CardCase(
        label: 'list_apps（失败长诊断）',
        record: makeRecord(
          id: 'case-list-apps-fail',
          toolName: 'list_apps',
          status: ToolCallStatus.failed,
          result: longLines,
        ),
      ),

      // 2. 其他无障碍与结构化信息工具（ToolStructuredInfoPanel 全覆盖）
      _CardCase(
        label: 'inspect_ui（长控件树）',
        record: makeRecord(
          id: 'case-inspect-ui',
          toolName: 'inspect_ui',
          arguments: const {'packageName': 'com.example.demo'},
          result: jsonEncode({
            'snapshot': {'nodes': uiNodes, 'truncated': true},
          }),
        ),
      ),
      _CardCase(
        label: 'click_node',
        record: makeRecord(
          id: 'case-click-node',
          toolName: 'click_node',
          arguments: const {'nodeId': 'n7'},
          result: jsonEncode({'actionAccepted': true, 'reason': longLines}),
        ),
      ),
      _CardCase(
        label: 'scroll',
        record: makeRecord(
          id: 'case-scroll',
          toolName: 'scroll',
          arguments: const {'nodeId': 'n3', 'direction': 'forward'},
          result: jsonEncode({'actionAccepted': true, 'reason': longLines}),
        ),
      ),
      _CardCase(
        label: 'input_text',
        record: makeRecord(
          id: 'case-input-text',
          toolName: 'input_text',
          arguments: {'nodeId': 'n5', 'text': longLines},
          result: jsonEncode({'actionAccepted': true}),
        ),
      ),
      _CardCase(
        label: 'system_info',
        record: makeRecord(
          id: 'case-system-info',
          toolName: 'system_info',
          result: longLines,
        ),
      ),
      _CardCase(
        label: 'wait_for_user',
        record: makeRecord(
          id: 'case-wait-for-user',
          toolName: 'wait_for_user',
          arguments: {'message': longLines},
          result: '用户已继续操作',
        ),
      ),
      _CardCase(
        label: 'generate_image（长提示词）',
        record: makeRecord(
          id: 'case-generate-image',
          toolName: 'generate_image',
          arguments: {'prompt': longLines, 'aspectRatio': '16:9'},
          result: '图片已生成',
        ),
      ),
      _CardCase(
        label: 'generate_video（长提示词）',
        record: makeRecord(
          id: 'case-generate-video',
          toolName: 'generate_video',
          arguments: {
            'prompt': longLines,
            'resolution': '1080p',
            'duration': 8,
          },
          result: '视频已生成',
        ),
      ),

      // 3. 终端命令工具
      _CardCase(
        label: 'shell',
        record: makeRecord(
          id: 'case-shell',
          toolName: 'shell',
          arguments: const {'command': 'seq 1 30'},
          result: jsonEncode({
            'stdout': longLines,
            'stderr': '',
            'exitCode': 0,
          }),
        ),
      ),
      _CardCase(
        label: 'android_shell',
        record: makeRecord(
          id: 'case-android-shell',
          toolName: 'android_shell',
          arguments: const {'command': 'pm list packages'},
          result: jsonEncode({
            'stdout': longLines,
            'stderr': '',
            'exitCode': 0,
          }),
        ),
      ),
      _CardCase(
        label: 'root_device',
        record: makeRecord(
          id: 'case-root-device',
          toolName: 'root_device',
          channel: ExecutionChannel.root,
          arguments: const {'command': 'dumpsys window'},
          result: jsonEncode({
            'stdout': longLines,
            'stderr': '',
            'exitCode': 0,
          }),
        ),
      ),

      // 4. 文件读写与编辑（含失败态）
      _CardCase(
        label: 'read_file',
        record: makeRecord(
          id: 'case-read-file',
          toolName: 'read_file',
          arguments: const {'path': 'lib/main.dart'},
          result: longLines,
        ),
      ),
      _CardCase(
        label: 'read_file（失败长错误）',
        record: makeRecord(
          id: 'case-read-file-fail',
          toolName: 'read_file',
          status: ToolCallStatus.failed,
          arguments: const {'path': 'lib/missing.dart'},
          result: longLines,
        ),
      ),
      _CardCase(
        label: 'write_file',
        record: makeRecord(
          id: 'case-write-file',
          toolName: 'write_file',
          arguments: {'path': 'lib/out.dart', 'content': longLines},
          result: '已写入',
        ),
      ),
      _CardCase(
        label: 'edit_file',
        record: makeRecord(
          id: 'case-edit-file',
          toolName: 'edit_file',
          arguments: {
            'path': 'lib/edit.dart',
            'edits': [
              {'oldText': 'old\nline', 'newText': longLines},
            ],
          },
          result: '已更新',
        ),
      ),

      // 5. 目录浏览与搜索
      _CardCase(
        label: 'list_files',
        record: makeRecord(
          id: 'case-list-files',
          toolName: 'list_files',
          arguments: const {'path': 'lib/features'},
          result: listFilesOutput,
        ),
      ),
      _CardCase(
        label: 'grep',
        record: makeRecord(
          id: 'case-grep',
          toolName: 'grep',
          arguments: const {'pattern': 'hit', 'path': 'lib'},
          result: grepOutput,
        ),
      ),
      _CardCase(
        label: 'find',
        record: makeRecord(
          id: 'case-find',
          toolName: 'find',
          arguments: const {'pattern': '*.dart', 'path': 'lib'},
          result: findOutput,
        ),
      ),

      // 6. 网页搜索与抓取（结构化视图 + 回退预览视图）
      _CardCase(
        label: 'web_search（结构化结果）',
        record: makeRecord(
          id: 'case-web-search',
          toolName: 'web_search',
          arguments: const {
            'queries': ['Flutter 滚动窗口布局'],
          },
          result: jsonEncode({
            'kind': 'web_search',
            'queries': ['Flutter 滚动窗口布局'],
            'retrievedAt': '2026-12-09T12:00:00Z',
            'truncated': false,
            'sources': List.generate(
              6,
              (i) => {
                'url': 'https://docs.example.com/article-${i + 1}',
                'title': 'Flutter 布局与滚动深度指南 #${i + 1}',
                'snippet': '详细说明嵌套滚动移交、限高视口与无截断卡片外框设计方案。',
              },
            ),
            'answers': const [],
          }),
        ),
      ),
      _CardCase(
        label: 'web_fetch（结构化正文）',
        record: makeRecord(
          id: 'case-web-fetch',
          toolName: 'web_fetch',
          arguments: const {'url': 'https://docs.example.com/guide'},
          result: jsonEncode({
            'kind': 'web_fetch',
            'url': 'https://docs.example.com/guide',
            'title': '长篇技术文档示例',
            'statusCode': 200,
            'retrievedAt': '2026-12-09T12:00:00Z',
            'content': longLines,
            'truncated': true,
          }),
        ),
      ),
      _CardCase(
        label: 'web_search（纯文本/失败回退面板）',
        record: makeRecord(
          id: 'case-web-preview-fail',
          toolName: 'web_search',
          status: ToolCallStatus.failed,
          arguments: {'queries': List.generate(12, (i) => '检索关键词 #$i')},
          result: longLines,
        ),
      ),

      // 7. 内置浏览器
      _CardCase(
        label: 'browser（snapshot）',
        maxPreviewScrollViewportHeight: 96.5,
        record: makeRecord(
          id: 'case-browser-snap',
          toolName: 'browser',
          arguments: const {'action': 'snapshot'},
          result: jsonEncode({
            'action': 'snapshot',
            'title': '长文档快照',
            'url': 'https://example.com/docs',
            'text': longLines,
            'totalElements': 0,
            'elements': const [],
          }),
        ),
      ),
      _CardCase(
        label: 'browser（console）',
        maxPreviewScrollViewportHeight: 96.5,
        record: makeRecord(
          id: 'case-browser-console',
          toolName: 'browser',
          arguments: const {'action': 'console'},
          result: jsonEncode({
            'action': 'console',
            'entries': List.generate(
              12,
              (i) => {'level': 'log', 'message': 'console line $i'},
            ),
          }),
        ),
      ),
      _CardCase(
        label: 'browser（tabs）',
        maxPreviewScrollViewportHeight: 96.5,
        record: makeRecord(
          id: 'case-browser-tabs',
          toolName: 'browser',
          arguments: const {'action': 'tabs'},
          result: jsonEncode({
            'action': 'tabs',
            'tabs': List.generate(
              10,
              (i) => {
                'tabId': 't$i',
                'title': '标签页 $i',
                'url': 'https://example.com/tab/$i',
                'active': i == 0,
              },
            ),
          }),
        ),
      ),

      // 8. HTTP 请求（完成态 + 待确认态）
      _CardCase(
        label: 'http_request（长响应）',
        record: makeRecord(
          id: 'case-http',
          toolName: 'http_request',
          arguments: const {
            'method': 'GET',
            'url': 'https://api.example.com/items',
          },
          result: 'HTTP 200 OK\n$longLines',
        ),
      ),
      _CardCase(
        label: 'http_request（待确认长头与正文）',
        expectPinnedExpansion: false,
        record: makeRecord(
          id: 'case-http-confirm',
          toolName: 'http_request',
          status: ToolCallStatus.awaitingConfirmation,
          defaultPolicy: ToolPolicy.ask,
          arguments: {
            'method': 'POST',
            'url': 'https://api.example.com/items',
            'headers': {for (var i = 0; i < 10; i++) 'X-Header-$i': 'value-$i'},
            'body': longLines,
          },
        ),
      ),

      // 9. 打开应用（成功 + 失败长错误）
      _CardCase(
        label: 'open_app（成功）',
        expectScrollablePreview: false,
        expectPinnedExpansion: false,
        record: makeRecord(
          id: 'case-open-app',
          toolName: 'open_app',
          arguments: const {'packageName': 'com.example.calendar'},
          result: jsonEncode({'actionAccepted': true}),
        ),
      ),
      _CardCase(
        label: 'open_app（失败长诊断）',
        record: makeRecord(
          id: 'case-open-app-fail',
          toolName: 'open_app',
          status: ToolCallStatus.failed,
          arguments: const {'packageName': 'com.example.calendar'},
          result: longLines,
        ),
      ),

      // 10. 截图 / 手势 / 虚拟屏
      _CardCase(
        label: 'capture_screen（无图文本结果）',
        requireFrame: false,
        record: makeRecord(
          id: 'case-capture-screen',
          toolName: 'capture_screen',
          result: longLines,
        ),
      ),
      _CardCase(
        label: 'perform_gestures（多步手势+输出）',
        record: makeRecord(
          id: 'case-perform-gestures',
          toolName: 'perform_gestures',
          arguments: {
            'actions': List.generate(
              15,
              (i) => {'type': 'tap', 'x': 100 + i * 5, 'y': 200 + i * 5},
            ),
          },
          result: jsonEncode({'completedCount': 15, 'reason': longLines}),
        ),
      ),
      _CardCase(
        label: 'shizuku_display',
        record: makeRecord(
          id: 'case-shizuku-display',
          toolName: 'shizuku_display',
          channel: ExecutionChannel.shizuku,
          arguments: const {'action': 'tap', 'x': 120, 'y': 240},
          result: jsonEncode({'actionAccepted': true, 'reason': longLines}),
        ),
      ),
      _CardCase(
        label: 'root_display',
        record: makeRecord(
          id: 'case-root-display',
          toolName: 'root_display',
          channel: ExecutionChannel.root,
          arguments: const {
            'action': 'swipe',
            'x': 10,
            'y': 20,
            'endX': 30,
            'endY': 40,
          },
          result: jsonEncode({'actionAccepted': true, 'reason': longLines}),
        ),
      ),

      // 11. 记忆读写
      _CardCase(
        label: 'read_memory',
        record: makeRecord(
          id: 'case-read-memory',
          toolName: 'read_memory',
          arguments: const {'scope': 'global', 'query': '偏好'},
          result: longLines,
        ),
      ),
      _CardCase(
        label: 'write_memory',
        record: makeRecord(
          id: 'case-write-memory',
          toolName: 'write_memory',
          arguments: {'scope': 'project', 'content': longLines},
          result: '已保存',
        ),
      ),

      // 12. 依赖安装
      _CardCase(
        label: 'install_packages',
        record: makeRecord(
          id: 'case-install-packages',
          toolName: 'install_packages',
          result: jsonEncode({
            'profiles': List.generate(
              8,
              (i) => {'id': 'pkg-$i', 'label': '开发组件 $i', 'version': '1.$i.0'},
            ),
            'outputTail': List.generate(20, (i) => 'Setting up pkg-$i ...'),
          }),
        ),
      ),

      // 13. 历史详情读取
      _CardCase(
        label: 'read_history',
        record: makeRecord(
          id: 'case-read-history',
          toolName: 'read_history',
          arguments: const {'sourceId': 'msg-1', 'offset': 0},
          result: jsonEncode({
            'sourceId': 'msg-1',
            'content': longLines,
            'complete': false,
          }),
        ),
      ),

      // 14. 后台任务管理
      _CardCase(
        label: 'task_list',
        record: makeRecord(
          id: 'case-task-list',
          toolName: 'task_list',
          result: jsonEncode({
            'tasks': List.generate(
              12,
              (i) => {
                'id': 't-$i',
                'title': '后台构建任务 #$i',
                'status': i == 0 ? 'running' : 'exited',
              },
            ),
          }),
        ),
      ),
      _CardCase(
        label: 'task_output',
        record: makeRecord(
          id: 'case-task-output',
          toolName: 'task_output',
          result: jsonEncode({
            'title': '编译日志',
            'status': 'exited',
            'stdout': longLines,
          }),
        ),
      ),
      _CardCase(
        label: 'task_stop',
        record: makeRecord(
          id: 'case-task-stop',
          toolName: 'task_stop',
          result: jsonEncode({
            'title': '停止构建任务',
            'status': 'stopped',
            'stdout': longLines,
          }),
        ),
      ),

      // 15. 询问用户（已完成多题回看）
      _CardCase(
        label: 'ask_question（已完成多题）',
        maxPreviewScrollViewportHeight: 180.5,
        record: makeRecord(
          id: 'case-ask-question',
          toolName: 'ask_question',
          arguments: {
            'questions': List.generate(
              6,
              (i) => {
                'id': 'q$i',
                'question': '第 ${i + 1} 个确认问题，请核对详细实现方案？',
                'options': [
                  {'label': '选项 A-$i'},
                ],
              },
            ),
          },
          result: AskQuestionResponse.answered([
            for (var i = 0; i < 6; i++)
              AskQuestionAnswer(
                id: 'q$i',
                question: '第 ${i + 1} 个确认问题，请核对详细实现方案？',
                selected: ['选项 A-$i'],
                custom: '补充说明内容 $i',
              ),
          ]).toResultJson(),
        ),
      ),

      // 16. Skill 管理与读取
      _CardCase(
        label: 'read_skill',
        record: makeRecord(
          id: 'case-read-skill',
          toolName: 'read_skill',
          arguments: const {'name': 'demo-skill'},
          result: jsonEncode({
            'name': 'demo-skill',
            'path': '/skills/demo-skill',
            'relativePath': 'SKILL.md',
            'content': longLines,
            'offset': 0,
            'nextOffset': 512,
            'files': ['SKILL.md', 'scripts/run.sh', 'references/guide.md'],
          }),
        ),
      ),
      _CardCase(
        label: 'manage_skill（list）',
        record: makeRecord(
          id: 'case-manage-skill-list',
          toolName: 'manage_skill',
          arguments: const {'action': 'list'},
          result: jsonEncode({
            'action': 'list',
            'skillsRoot': '/skills',
            'count': 12,
            'skills': List.generate(
              12,
              (i) => {
                'name': 'skill-$i',
                'slug': 'skill-$i',
                'description': '用于自动化处理第 $i 类工作流任务。',
                'enabled': true,
                'boundToAssistant': true,
              },
            ),
          }),
        ),
      ),
      _CardCase(
        label: 'manage_skill（create + 长正文 + 辅助文件）',
        record: makeRecord(
          id: 'case-manage-skill-create',
          toolName: 'manage_skill',
          arguments: {
            'action': 'create',
            'name': 'release-helper',
            'skillDescription': '发布辅助 Skill',
            'body': longLines,
            'files': List.generate(
              8,
              (i) => {'path': 'scripts/step_$i.sh', 'content': 'echo $i'},
            ),
          },
          result: jsonEncode({
            'action': 'create',
            'skill': {
              'name': 'release-helper',
              'slug': 'release-helper',
              'description': '发布辅助 Skill',
              'enabled': true,
              'boundToAssistant': true,
            },
          }),
        ),
      ),

      // 17. MCP 管理、搜索、调用、资源、提示词与直连 MCP
      _CardCase(
        label: 'manage_mcp（list）',
        record: makeRecord(
          id: 'case-manage-mcp-list',
          toolName: 'manage_mcp',
          arguments: const {'action': 'list'},
          result: jsonEncode({
            'action': 'list',
            'count': 12,
            'servers': List.generate(
              12,
              (i) => {
                'id': 'srv-$i',
                'name': 'mcp-server-$i',
                'transport': 'streamableHttp',
                'endpoint': 'https://mcp$i.example.com/sse',
                'enabled': true,
                'boundToAssistant': true,
                'toolCount': i + 2,
              },
            ),
          }),
        ),
      ),
      _CardCase(
        label: 'manage_mcp（test 失败诊断含 stderr）',
        maxPreviewScrollViewportHeight: 108.5,
        record: makeRecord(
          id: 'case-manage-mcp-test-fail',
          toolName: 'manage_mcp',
          status: ToolCallStatus.failed,
          arguments: const {'action': 'test', 'name': 'broken-mcp'},
          result: jsonEncode({
            'action': 'test',
            'serverName': 'broken-mcp',
            'ok': false,
            'error': '握手超时',
            'needsAuth': true,
            'stderr': longLines,
          }),
        ),
      ),
      _CardCase(
        label: 'manage_mcp（import_json 多服务）',
        record: makeRecord(
          id: 'case-manage-mcp-import',
          toolName: 'manage_mcp',
          arguments: const {'action': 'import_json'},
          result: jsonEncode({
            'action': 'import_json',
            'count': 10,
            'servers': List.generate(
              10,
              (i) => {
                'server': {
                  'name': 'imported-$i',
                  'transport': 'stdio',
                  'command': 'npx',
                  'args': ['-y', 'mcp-pkg-$i'],
                  'enabled': true,
                },
              },
            ),
          }),
        ),
      ),
      _CardCase(
        label: 'mcp_search',
        record: makeRecord(
          id: 'case-mcp-search',
          toolName: 'mcp_search',
          arguments: const {'query': 'issue'},
          result: jsonEncode({
            'query': 'issue',
            'totalMatches': 12,
            'tools': List.generate(
              12,
              (i) => {
                'serverName': 'github',
                'toolName': 'issue_tool_$i',
                'description': '检索并更新第 $i 类问题单状态',
                'inputSchema': {
                  'properties': {'repo': {}, 'number': {}},
                  'required': ['repo'],
                },
              },
            ),
          }),
        ),
      ),
      _CardCase(
        label: 'mcp_call',
        record: makeRecord(
          id: 'case-mcp-call',
          toolName: 'mcp_call',
          arguments: {
            'server': 'github',
            'tool': 'list_issues',
            'arguments': {for (var i = 0; i < 8; i++) 'param_$i': 'value_$i'},
          },
          result: jsonEncode({
            'server': 'github',
            'tool': 'list_issues',
            'output': longLines,
          }),
        ),
      ),
      _CardCase(
        label: 'mcp_resource（list）',
        record: makeRecord(
          id: 'case-mcp-resource-list',
          toolName: 'mcp_resource',
          arguments: const {'action': 'list', 'server': 'docs'},
          result: jsonEncode({
            'action': 'list',
            'server': 'docs',
            'resources': List.generate(
              12,
              (i) => {
                'server': 'docs',
                'name': '规范文档 $i',
                'uri': 'docs://spec/$i',
                'description': '第 $i 篇技术规范文档',
              },
            ),
          }),
        ),
      ),
      _CardCase(
        label: 'mcp_resource（read）',
        record: makeRecord(
          id: 'case-mcp-resource-read',
          toolName: 'mcp_resource',
          arguments: const {
            'action': 'read',
            'server': 'docs',
            'uri': 'docs://spec/1',
          },
          result: jsonEncode({
            'action': 'read',
            'server': 'docs',
            'uri': 'docs://spec/1',
            'contents': [
              {'text': longLines},
            ],
          }),
        ),
      ),
      _CardCase(
        label: 'mcp_prompt（list）',
        record: makeRecord(
          id: 'case-mcp-prompt-list',
          toolName: 'mcp_prompt',
          arguments: const {'action': 'list', 'server': 'prompts'},
          result: jsonEncode({
            'action': 'list',
            'server': 'prompts',
            'prompts': List.generate(
              12,
              (i) => {
                'server': 'prompts',
                'name': 'review_template_$i',
                'description': '第 $i 套评审提示词模板',
              },
            ),
          }),
        ),
      ),
      _CardCase(
        label: 'mcp_prompt（get）',
        record: makeRecord(
          id: 'case-mcp-prompt-get',
          toolName: 'mcp_prompt',
          arguments: const {
            'action': 'get',
            'server': 'prompts',
            'name': 'review_template_1',
          },
          result: jsonEncode({
            'action': 'get',
            'server': 'prompts',
            'name': 'review_template_1',
            'messages': [
              {'role': 'user', 'text': longLines},
            ],
          }),
        ),
      ),
      _CardCase(
        label: '直连远程 MCP 工具',
        record: makeRecord(
          id: 'case-direct-mcp',
          toolName: 'mcp_remote_query',
          target: 'analytics · query_metrics',
          source: const ToolSource(
            kind: ToolSourceKind.mcp,
            id: 'analytics',
            originalName: 'query_metrics',
            definitionRevision: '1',
          ),
          arguments: {for (var i = 0; i < 8; i++) 'field_$i': 'val_$i'},
          result: longLines,
        ),
      ),

      // 18. 子代理
      _CardCase(
        label: 'delegate_task',
        expectScrollablePreview: false,
        expectPinnedExpansion: false,
        record: makeRecord(
          id: 'case-delegate-task',
          toolName: 'delegate_task',
          arguments: const {'task': '检查模块依赖与接口一致性', 'profile': 'research'},
          result: jsonEncode({
            'status': 'completed',
            'profile': 'research',
            'modelLabel': '测试模型',
            'turns': 3,
            'toolCount': 5,
            'durationMs': 4200,
            'summary': longLines,
            'steps': List.generate(
              6,
              (i) => {
                'toolName': 'read_file',
                'label': '读取文件',
                'detail': 'lib/file_$i.dart',
                'status': 'succeeded',
              },
            ),
            'usage': {'requestCount': 3, 'totalTokens': 2400},
          }),
        ),
      ),

      // 19. 未知工具通用回落面板
      _CardCase(
        label: '通用兜底工具面板',
        record: makeRecord(
          id: 'case-unknown-fallback',
          toolName: 'custom_unknown_tool',
          arguments: {for (var i = 0; i < 10; i++) 'arg_$i': 'value_$i'},
          result: longLines,
        ),
      ),
    ];
  }

  group('滚动窗口展示队列工具卡片反截断全量覆盖', () {
    test('覆盖清单包含全部 43 个内置工具与直连 MCP 工具', () {
      const allBuiltinTools = <String>{
        'read_memory',
        'read_history',
        'write_memory',
        'wait_for_user',
        'ask_question',
        'system_info',
        'read_file',
        'read_skill',
        'manage_skill',
        'manage_mcp',
        'mcp_search',
        'mcp_call',
        'mcp_resource',
        'mcp_prompt',
        'delegate_task',
        'shell',
        'android_shell',
        'task_list',
        'task_output',
        'task_stop',
        'install_packages',
        'write_file',
        'edit_file',
        'list_files',
        'grep',
        'find',
        'http_request',
        'web_search',
        'web_fetch',
        'browser',
        'generate_image',
        'generate_video',
        'inspect_ui',
        'list_apps',
        'open_app',
        'click_node',
        'scroll',
        'input_text',
        'capture_screen',
        'shizuku_display',
        'root_display',
        'root_device',
        'perform_gestures',
      };
      final covered = buildExhaustiveCases()
          .map((c) => c.record.toolName)
          .toSet();
      expect(covered.containsAll(allBuiltinTools), isTrue);
    });

    for (final brightness in Brightness.values) {
      final themeName = brightness == Brightness.light ? '素绢浅色' : '墨纸深色';
      testWidgets('$themeName 320dp 窄屏：全量工具卡片在 windowPreview 下底边零截断、内层限高可滚且钉住平滑展开', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(320, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final cases = buildExhaustiveCases();
        Widget wrap(Widget child) => MaterialApp(
          theme: brightness == Brightness.light
              ? AppTheme.light()
              : AppTheme.dark(),
          builder: (context, inner) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: inner!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: child,
            ),
          ),
        );

        for (final item in cases) {
          // 1) windowPreview：面板外框与底边完整可见，绝不被外层 108dp 截断。
          await tester.pumpWidget(
            wrap(
              ToolCard(
                record: item.record,
                appName: '日历',
                displayMode: ToolCardDisplayMode.windowPreview,
              ),
            ),
          );
          await tester.pumpAndSettle();

          expectToolCardFrameUnclipped(
            tester,
            item.record.id,
            reason: '$themeName / ${item.label} / windowPreview',
            requireFrame: item.requireFrame,
          );

          double maxPreviewViewport = 0;
          if (item.expectScrollablePreview) {
            final scrollables = _verticalScrollablesInCard(
              tester,
              item.record.id,
            );
            final overflowing = scrollables
                .where((s) => s.position.maxScrollExtent > 0.5)
                .toList();
            expect(
              overflowing,
              isNotEmpty,
              reason:
                  '$themeName / ${item.label}: 长内容在 windowPreview 下应存在可滚动内层视口',
            );
            for (final s in overflowing) {
              final h = s.position.viewportDimension;
              if (h > maxPreviewViewport) maxPreviewViewport = h;
              expect(
                h,
                lessThanOrEqualTo(item.maxPreviewScrollViewportHeight),
                reason:
                    '$themeName / ${item.label}: 内层滚动视口应保持紧凑限高(<= ${item.maxPreviewScrollViewportHeight})，实际 $h',
              );
              expect(
                s.position.physics,
                isA<ClampingScrollPhysics>(),
                reason: '$themeName / ${item.label}: windowPreview 应允许内层滚动',
              );
            }
          }

          // 2) windowPinned：外框仍零截断，且长内容内层视口高度较预览态显著展开。
          if (item.expectPinnedExpansion &&
              !ToolCard.isElevatedStatus(item.record.status)) {
            await tester.pumpWidget(
              wrap(
                ToolCard(
                  record: item.record,
                  appName: '日历',
                  displayMode: ToolCardDisplayMode.windowPinned,
                ),
              ),
            );
            await tester.pumpAndSettle();

            expectToolCardFrameUnclipped(
              tester,
              item.record.id,
              reason: '$themeName / ${item.label} / windowPinned',
              requireFrame: item.requireFrame,
            );

            if (item.expectScrollablePreview && maxPreviewViewport > 0) {
              final pinnedMaxViewport =
                  _verticalScrollablesInCard(
                    tester,
                    item.record.id,
                  ).fold<double>(
                    0,
                    (best, s) => s.position.viewportDimension > best
                        ? s.position.viewportDimension
                        : best,
                  );
              expect(
                pinnedMaxViewport,
                greaterThan(maxPreviewViewport),
                reason:
                    '$themeName / ${item.label}: 钉住展开后内层视口($pinnedMaxViewport)应大于预览态($maxPreviewViewport)',
              );
            }
          }

          // 3) 异常/边界：windowClosing 退场期关闭内层滚动，不抢占外层滑动。
          await tester.pumpWidget(
            wrap(
              ToolCard(
                record: item.record,
                appName: '日历',
                displayMode: ToolCardDisplayMode.windowClosing,
              ),
            ),
          );
          await tester.pump();
          for (final s in _verticalScrollablesInCard(tester, item.record.id)) {
            expect(
              s.position.physics,
              isA<NeverScrollableScrollPhysics>(),
              reason: '$themeName / ${item.label}: windowClosing 期间应禁用内层滚动',
            );
          }

          expect(
            tester.takeException(),
            isNull,
            reason: '$themeName / ${item.label} 渲染零异常',
          );
        }
      });
    }

    testWidgets(
      '真实 ChatTranscript 前 5 条展示队列（含应用列表卡片）：全员底边不截断、内层可滚、第 5 条收起与钉住展开均正常',
      (tester) async {
        tester.view.physicalSize = const Size(390, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final apps = List.generate(
          25,
          (i) => {
            'name': '已装应用 ${i + 1}',
            'packageName': 'com.demo.installed${i + 1}',
          },
        );
        final longOutput = List.generate(
          25,
          (i) => 'output-line-${i + 1}: payload ok',
        ).join('\n');

        final records = <String, ToolCallRecord>{
          'q-1-http': makeRecord(
            id: 'q-1-http',
            toolName: 'http_request',
            arguments: const {
              'method': 'GET',
              'url': 'https://api.example.com/status',
            },
            result: 'HTTP 200 OK\n$longOutput',
          ),
          'q-2-list-apps': makeRecord(
            id: 'q-2-list-apps',
            toolName: 'list_apps',
            result: jsonEncode({'applications': apps, 'total': 25}),
          ),
          'q-3-mcp': makeRecord(
            id: 'q-3-mcp',
            toolName: 'mcp_call',
            arguments: const {
              'server': 'workspace',
              'tool': 'inspect',
              'arguments': {'target': 'all'},
            },
            result: jsonEncode({
              'server': 'workspace',
              'tool': 'inspect',
              'output': longOutput,
            }),
          ),
          'q-4-memory': makeRecord(
            id: 'q-4-memory',
            toolName: 'write_memory',
            arguments: {'scope': 'project', 'content': longOutput},
            result: '已保存',
          ),
          'q-5-inspect-ui': makeRecord(
            id: 'q-5-inspect-ui',
            toolName: 'inspect_ui',
            arguments: const {'packageName': 'com.demo.installed1'},
            result: jsonEncode({
              'snapshot': {
                'nodes': List.generate(
                  20,
                  (i) => {'id': 'n$i', 'text': '控件节点 $i'},
                ),
              },
            }),
          ),
        };

        ChatMessage buildAssistant(List<String> ids) => ChatMessage(
          id: 'a-queue-5',
          conversationId: 'c-queue-5',
          role: ChatRole.assistant,
          status: MessageStatus.streaming,
          parts: [for (final id in ids) ToolCallPart(toolCallId: id)],
          createdAt: baseTime,
        );

        final messagesNotifier = ValueNotifier<List<ChatMessage>>([
          ChatMessage(
            id: 'u-queue-5',
            conversationId: 'c-queue-5',
            role: ChatRole.user,
            status: MessageStatus.completed,
            parts: const [TextPart(text: '检查接口、应用列表与控件状态')],
            createdAt: baseTime.subtract(const Duration(seconds: 10)),
          ),
          buildAssistant(const [
            'q-1-http',
            'q-2-list-apps',
            'q-3-mcp',
            'q-4-memory',
          ]),
        ]);
        addTearDown(messagesNotifier.dispose);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              toolCallRepositoryProvider.overrideWith(
                (_) => _MemoryToolCalls(records),
              ),
              applicationNamesProvider.overrideWith(
                (_) async => const {'com.demo.installed1': '已装应用 1'},
              ),
            ],
            child: MaterialApp(
              theme: AppTheme.light(),
              home: Scaffold(
                body: ValueListenableBuilder<List<ChatMessage>>(
                  valueListenable: messagesNotifier,
                  builder: (_, msgs, _) => ChatTranscript(
                    conversationId: 'c-queue-5',
                    messages: msgs,
                    isGenerating: true,
                    topPadding: 56,
                    bottomPadding: 88,
                  ),
                ),
              ),
            ),
          ),
        );
        // 真实动画逐帧推进至入场动画落地，验证动效结束后无任何残留裁切。
        for (var i = 0; i < 40; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }

        // 阶段 1：前 4 条全部处于 windowPreview 展示队列，逐张校验外框零截断。
        for (final id in const [
          'q-1-http',
          'q-2-list-apps',
          'q-3-mcp',
          'q-4-memory',
        ]) {
          await tester.ensureVisible(find.byKey(ValueKey('tool-card-$id')));
          await tester.pumpAndSettle();
          expectToolCardFrameUnclipped(tester, id, reason: '展示队列 4 条阶段 $id');
        }

        // 在应用列表卡片内拖动正文，验证内层可滚且卡片顶栏「应用列表」固定不随内容滚出。
        final appsCardFinder = find.byKey(
          const ValueKey('tool-card-q-2-list-apps'),
        );
        await tester.ensureVisible(appsCardFinder);
        await tester.pumpAndSettle();
        final appsHeaderTopBefore = tester.getTopLeft(find.text('应用列表')).dy;
        final appsScrollable = _verticalScrollablesInCard(
          tester,
          'q-2-list-apps',
        ).single;
        expect(appsScrollable.position.maxScrollExtent, greaterThan(0));
        expect(
          appsScrollable.position.viewportDimension,
          lessThanOrEqualTo(108.5),
        );
        final appsScrollableFinder = find.descendant(
          of: appsCardFinder,
          matching: find.byType(Scrollable),
        );
        await tester.drag(appsScrollableFinder, const Offset(0, -80));
        await tester.pumpAndSettle();
        expect(appsScrollable.position.pixels, greaterThan(0));
        expect(
          (tester.getTopLeft(find.text('应用列表')).dy - appsHeaderTopBefore).abs(),
          lessThan(1.0),
          reason: '滚动应用列表正文时，卡片顶栏「应用列表」应保持固定不滚走',
        );
        expectToolCardFrameUnclipped(
          tester,
          'q-2-list-apps',
          reason: '滚动应用列表后外框仍完整不截断',
        );

        // 阶段 2：第 5 条进入默认 5 条展示队列——最旧第 1 条自动收起为单行，
        // 最新 4 条（含第 2 条应用列表与第 5 条控件树）保持 windowPreview 且全部不截断。
        messagesNotifier.value = [
          messagesNotifier.value.first,
          buildAssistant(const [
            'q-1-http',
            'q-2-list-apps',
            'q-3-mcp',
            'q-4-memory',
            'q-5-inspect-ui',
          ]),
        ];
        for (var i = 0; i < 40; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }

        expect(
          tester
              .getSize(find.byKey(const ValueKey('tool-card-q-1-http')))
              .height,
          lessThan(48.0),
          reason: '5 条队列下最旧第 1 条应平滑收起为单行',
        );

        for (final id in const [
          'q-2-list-apps',
          'q-3-mcp',
          'q-4-memory',
          'q-5-inspect-ui',
        ]) {
          await tester.ensureVisible(find.byKey(ValueKey('tool-card-$id')));
          await tester.pumpAndSettle();
          expectToolCardFrameUnclipped(tester, id, reason: '展示队列 5 条阶段 $id');
        }

        // 阶段 3：点按第 2 条应用列表标题钉住展开至 420dp，外框仍完整零截断。
        await tester.ensureVisible(
          find.byKey(const ValueKey('tool-toggle-q-2-list-apps')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('tool-toggle-q-2-list-apps')),
        );
        for (var i = 0; i < 30; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        expectToolCardFrameUnclipped(
          tester,
          'q-2-list-apps',
          reason: '应用列表钉住展开态',
        );
        expect(
          _verticalScrollablesInCard(
            tester,
            'q-2-list-apps',
          ).single.position.viewportDimension,
          greaterThan(108.5),
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('滚动窗口内待确认（awaitingConfirmation）抬升卡片不截断内容外框与行内确认按钮', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final confirmRecords = [
        makeRecord(
          id: 'confirm-http',
          toolName: 'http_request',
          status: ToolCallStatus.awaitingConfirmation,
          defaultPolicy: ToolPolicy.ask,
          arguments: {
            'method': 'POST',
            'url': 'https://api.example.com/deploy',
            'headers': {for (var i = 0; i < 8; i++) 'X-H-$i': 'v-$i'},
            'body': List.generate(15, (i) => 'line $i').join('\n'),
          },
        ),
        makeRecord(
          id: 'confirm-pkg',
          toolName: 'install_packages',
          status: ToolCallStatus.awaitingConfirmation,
          defaultPolicy: ToolPolicy.ask,
          arguments: const {},
        ),
        makeRecord(
          id: 'confirm-skill',
          toolName: 'manage_skill',
          status: ToolCallStatus.awaitingConfirmation,
          defaultPolicy: ToolPolicy.ask,
          arguments: {
            'action': 'create',
            'name': 'deploy-skill',
            'skillDescription': '自动部署脚本',
            'body': List.generate(20, (i) => 'step $i').join('\n'),
          },
        ),
      ];

      final navKey = GlobalKey<NavigatorState>();
      for (final record in confirmRecords) {
        final container = ProviderContainer();
        final exec = container.read(executionControllerProvider.notifier);
        exec.beginRun(record.runId, stop: () {});
        final decisionFuture = exec.confirm(
          ToolConfirmationRequest(
            record: record,
            summary: '确认执行',
            policy: ToolPolicy.ask,
          ),
          RunCancellation(),
        );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              navigatorKey: navKey,
              theme: AppTheme.light(),
              home: ToolConfirmationHost(
                navigatorKey: navKey,
                child: ToolConfirmationInlineScope(
                  child: Scaffold(
                    body: SingleChildScrollView(
                      padding: const EdgeInsets.all(12),
                      child: ToolCard(
                        record: record,
                        displayMode: ToolCardDisplayMode.windowPreview,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expectToolCardFrameUnclipped(
          tester,
          record.id,
          reason: 'awaitingConfirmation / ${record.toolName}',
        );
        final cardRect = tester.getRect(
          find.byKey(ValueKey('tool-card-${record.id}')),
        );
        final allowFinder = find.byKey(
          ValueKey('tool-inline-allow-${record.id}'),
        );
        expect(allowFinder, findsOneWidget);
        expect(
          tester.getRect(allowFinder).bottom,
          lessThanOrEqualTo(cardRect.bottom + 0.5),
          reason: '${record.toolName} 行内「允许一次」按钮不应被截断',
        );
        expect(tester.takeException(), isNull);

        await exec.endRun(record.runId);
        await decisionFuture;
        container.dispose();
      }
    });
  });
}
