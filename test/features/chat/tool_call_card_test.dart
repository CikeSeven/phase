import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/models/tool_source.dart';
import 'package:phase/data/repositories/tool_call_repository.dart';
import 'package:phase/features/chat/chat_transcript.dart';
import 'package:phase/features/chat/tool_call_card.dart';
import 'package:phase/features/tools/tool_card.dart';
import 'package:phase/features/tools/tool_diff_view.dart';

import '../../support/async_test_helpers.dart';

/// 聊天流里的工具卡片：记录从仓储读，产物按文件真实内容查看。
void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('phase_tool_card');
  });

  tearDown(() {
    tempDir.deleteSync(recursive: true);
  });

  ToolCallRecord record({
    List<String> artifacts = const [],
    ToolCallStatus status = ToolCallStatus.succeeded,
    String? result = '已写入「summary.md」（8 bytes）',
    String toolName = 'write_file',
    String? errorCode,
    Map<String, dynamic> arguments = const {
      'path': 'summary.md',
      'content': '# 摘要',
    },
    ToolSource? source,
  }) {
    return ToolCallRecord(
      id: 'tool-1',
      runId: 'run-1',
      assistantMessageId: 'msg-1',
      toolName: toolName,
      arguments: arguments,
      source: source,
      target: toolName == 'read_file'
          ? '读取文件：notes.txt'
          : '写入文件「summary.md」（8 字，新文件）',
      channel: ExecutionChannel.app,
      defaultPolicy: ToolPolicy.ask,
      status: status,
      decision: ToolDecision.approved,
      result: result,
      errorCode: errorCode,
      artifacts: artifacts,
      createdAt: DateTime(2026, 9, 12, 10),
    );
  }

  Attachment artifact({
    required String name,
    required String path,
    String mimeType = 'text/markdown',
    AttachmentKind kind = AttachmentKind.artifact,
    int size = 12,
  }) {
    return Attachment(
      id: 'attach-1',
      conversationId: 'c1',
      kind: kind,
      name: name,
      mimeType: mimeType,
      size: size,
      localPath: path,
      createdAt: DateTime(2026, 9, 12, 10),
    );
  }

  /// 卡片只通过仓储读记录：界面不持有业务副本。
  Future<void> pumpCard(
    WidgetTester tester, {
    required ToolCallRecord? stored,
    Map<String, Attachment> attachments = const {},
    bool expanded = false,
    double trailingSpace = 0,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          toolCallRepositoryProvider.overrideWith(
            (ref) => _FakeToolCalls(stored),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: Scaffold(
            body: ListView(
              children: [
                ToolCallCard(toolCallId: 'tool-1', attachments: attachments),
                if (trailingSpace > 0) SizedBox(height: trailingSpace),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (expanded) {
      await tester.tap(find.byKey(const ValueKey('tool-toggle-tool-1')));
      await tester.pumpAndSettle();
    }
  }

  testWidgets('卡片默认紧凑收起，点击展开详情，再次点击收起', (tester) async {
    await pumpCard(tester, stored: record(), attachments: const {});

    expect(find.text('写入文件'), findsOneWidget);
    expect(find.text('写入文件「summary.md」（8 字，新文件）'), findsNothing);
    expect(find.text('已创建「summary.md」（8 字）'), findsNothing);
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('tool-diff-added-tool-1')))
          .data,
      '+1',
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('tool-diff-removed-tool-1')))
          .data,
      '−0',
    );
    final toggle = find.byKey(const ValueKey('tool-toggle-tool-1'));
    final collapsedHeight = tester.getSize(find.byType(ToolCard)).height;
    expect(tester.getSize(toggle).height, greaterThanOrEqualTo(36));
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.text('写入文件「summary.md」（8 字，新文件）'), findsNothing);
    expect(find.byType(ToolDiffView), findsOneWidget);
    expect(
      tester.getSize(find.byType(ToolCard)).height,
      greaterThan(collapsedHeight),
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('tool-expansion-tool-1')),
        matching: find.text('summary.md', findRichText: true),
      ),
      findsOneWidget,
    );
    expect(find.text('输入参数'), findsNothing);
    expect(find.text('输出内容'), findsNothing);
    // 增删符号位于独立符号列，代码列只含原文。
    expect(find.textContaining('# 摘要'), findsOneWidget);
    // 整文件写入按新文件顺序编号；缺少末尾换行的附注行不编号、不带符号。
    expect(find.text('1\n'), findsOneWidget);
    expect(find.text('+\n'), findsOneWidget);
    expect(find.textContaining('无末尾换行'), findsOneWidget);
    expect(find.byKey(const ValueKey('tool-result-tool-1')), findsNothing);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.text('已创建「summary.md」（8 字）'), findsNothing);
    expect(tester.getSize(find.byType(ToolCard)).height, collapsedHeight);
    expect(tester.takeException(), isNull);
  });

  testWidgets('记录不存在时不渲染卡片', (tester) async {
    await pumpCard(tester, stored: null);
    expect(find.text('写入文件'), findsNothing);
    expect(find.byType(Card), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final status in [ToolCallStatus.succeeded, ToolCallStatus.failed]) {
    testWidgets('编辑以 diff 展示变更，$status 保留真实状态和错误', (tester) async {
      await pumpCard(
        tester,
        stored: record(
          toolName: 'edit_file',
          status: status,
          arguments: const {
            'path': 'config.py',
            'edits': [
              {
                'oldText': 'start\nvalue = 1\nend\n',
                'newText': 'start\nvalue = 2\nend\n',
              },
            ],
          },
          result: status == ToolCallStatus.succeeded
              ? '已替换 1 处文本。已写入「config.py」'
              : '原文未匹配，文件未写入',
        ),
        expanded: true,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('tool-expansion-tool-1')),
          matching: find.text('config.py', findRichText: true),
        ),
        findsOneWidget,
      );
      expect(find.text('value = 1'), findsOneWidget);
      expect(find.text('value = 2'), findsOneWidget);
      expect(find.text('start'), findsOneWidget);
      expect(find.text('end'), findsOneWidget);
      expect(find.text('−'), findsOneWidget);
      expect(find.text('+'), findsOneWidget);
      expect(find.text('+1 −1'), findsOneWidget);
      expect(
        find.text('原文未匹配，文件未写入'),
        status == ToolCallStatus.failed ? findsOneWidget : findsNothing,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('写入空文件、参数无效和成功后的预览警告均不伪装成成功内容', (tester) async {
    for (final (arguments, status, result, expected) in [
      (
        {'path': 'empty', 'content': ''},
        ToolCallStatus.succeeded,
        '已写入「empty」（0 bytes）',
        '（空文件）',
      ),
      (
        {'path': 123, 'content': null},
        ToolCallStatus.failed,
        'path 必须是字符串',
        'path 必须是字符串',
      ),
      (
        {'path': 'notes.txt', 'content': 'text'},
        ToolCallStatus.succeeded,
        '{"warning":"文件已写入，但暂时无法预览。"}',
        '文件已写入，但暂时无法预览。',
      ),
    ]) {
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpCard(
        tester,
        stored: record(arguments: arguments, status: status, result: result),
        expanded: true,
      );
      expect(find.text(expected), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  for (final (truncated, preview) in [
    (false, '完整输出'),
    (true, '完整'),
    (true, '完整输\uFFFD'),
  ]) {
    testWidgets('命令日志仅超出预览时提供完整输出入口：$truncated/$preview', (tester) async {
      final file = File(p.join(tempDir.path, 'tool-1-stdout.txt'))
        ..writeAsStringSync('完整输出');
      final log = artifact(
        name: 'tool-1-stdout.txt',
        path: file.path,
        size: file.lengthSync(),
      );
      await pumpCard(
        tester,
        stored: record(
          toolName: 'shell',
          arguments: const {'command': 'printf 完整输出'},
          artifacts: [log.id],
          result: jsonEncode({
            'stdout': preview,
            'stderr': '',
            'exitCode': 0,
            'previewTruncated': truncated,
          }),
        ),
        attachments: {log.id: log},
        expanded: true,
      );
      expect(find.text('tool-1-stdout.txt'), findsNothing);
      expect(find.text('完整命令输出'), truncated ? findsOneWidget : findsNothing);
      if (truncated) {
        await tester.tap(find.byKey(ValueKey('tool-artifact-${log.id}')));
        await pumpUntil(
          tester,
          () => find
              .byKey(const ValueKey('tool-artifact-content'))
              .evaluate()
              .isNotEmpty,
          reason: '完整命令输出面板未打开',
        );
        await _settle(tester);
        expect(find.text('完整输出'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('命令卡片展示实际参数、两路输出和退出码，去除执行封装', (tester) async {
    final stored = record(
      toolName: 'shell',
      status: ToolCallStatus.failed,
      arguments: const {
        'command': 'printf "first\\nsecond\\n"; missing-command',
        'cwd': '/workspace/project',
      },
      result: jsonEncode({
        'environment': '24.04-arm64',
        'workspace': '测试空间',
        'cwd': '/workspace/project',
        'stdout': 'first\nsecond\n',
        'stderr': '/bin/sh: missing-command: not found\n',
        'exitCode': 127,
        'signal': null,
        'cancelled': false,
        'timedOut': false,
        'outputLimitExceeded': false,
        'stdoutBytes': 13,
        'stderrBytes': 41,
        'previewTruncated': false,
        'artifactIds': ['internal-artifact-id'],
        'importedFiles': [],
        'knownEffects': '已收集输出，文件变化已保留',
      }),
    );
    await pumpCard(tester, stored: stored, expanded: true);
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('tool-arguments-tool-1')))
          .textSpan!
          .toPlainText(),
      r'$ printf "first\nsecond\n"; missing-command',
    );
    expect(
      find.text(
        'first\nsecond\n/bin/sh: missing-command: not found\n\n\n退出码：127',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('knownEffects'), findsNothing);
    expect(find.textContaining('internal-artifact-id'), findsNothing);
    // 展示转换不能修改仓储里的完整回执。
    expect(jsonDecode(stored.result!)['environment'], '24.04-arm64');
    expect(tester.takeException(), isNull);
  });

  for (final scenario in [
    (
      status: ToolCallStatus.cancelled,
      flags: {'cancelled': true},
      hint: '命令已停止',
    ),
    (status: ToolCallStatus.failed, flags: {'timedOut': true}, hint: '命令执行超时'),
    (
      status: ToolCallStatus.failed,
      flags: {'outputLimitExceeded': true},
      hint: '输出达到上限，进程已停止',
    ),
  ]) {
    testWidgets('命令${scenario.hint}时保留部分输出、截断提示与实际错误', (tester) async {
      await pumpCard(
        tester,
        stored: record(
          toolName: 'shell',
          arguments: const {'command': 'long-command'},
          status: scenario.status,
          result: jsonEncode({
            'stdout': '已完成第一步\n',
            'stderr': '',
            'signal': 15,
            'previewTruncated': true,
            'error': '命令输出文件保存失败',
            ...scenario.flags,
          }),
        ),
        expanded: true,
      );
      final text = tester
          .widget<Text>(find.byKey(const ValueKey('tool-result-tool-1')))
          .data!;
      expect(text, contains('已完成第一步\n'));
      expect(text, contains(scenario.hint));
      expect(text, contains('终止信号：15'));
      expect(text, contains('输出预览已截断'));
      expect(text, contains('命令输出文件保存失败'));
      expect(text, isNot(contains('完整输出见附件')));
    });
  }

  testWidgets('无输出命令与派发前错误如实显示，原始异常文本不丢失', (tester) async {
    await pumpCard(
      tester,
      stored: record(
        toolName: 'shell',
        arguments: const {'command': 'true'},
        result: '{"stdout":"","stderr":"","exitCode":0}',
      ),
      expanded: true,
    );
    expect(find.text('（无输出）'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpCard(
      tester,
      stored: record(
        toolName: 'shell',
        status: ToolCallStatus.failed,
        result: '请先准备 Ubuntu 环境并绑定工作区',
      ),
      expanded: true,
    );
    expect(find.text('请先准备 Ubuntu 环境并绑定工作区'), findsOneWidget);
  });

  testWidgets('MCP 参数保留空值与结构，结果不套用内置命令的过滤规则', (tester) async {
    final result = {
      'stdout': '工具返回的正文',
      'stderr': '',
      'environment': {'name': '服务端业务数据'},
      'knownEffects': '工具定义的返回字段',
    };
    await pumpCard(
      tester,
      stored: record(
        toolName: 'shell',
        source: const ToolSource(
          kind: ToolSourceKind.mcp,
          id: 'server',
          originalName: 'shell',
          definitionRevision: 'revision',
        ),
        arguments: const {
          'empty': '',
          'unset': null,
          'options': {'enabled': false, 'limit': 0},
        },
        result: jsonEncode(result),
      ),
      expanded: true,
    );
    expect(find.text('MCP'), findsOneWidget);
    expect(find.text('empty'), findsOneWidget);
    expect(find.text('unset'), findsOneWidget);
    expect(find.text('null'), findsOneWidget);
    expect(find.text('options'), findsOneWidget);
    expect(find.text('{"enabled":false,"limit":0}'), findsOneWidget);
    final output = tester
        .widget<Text>(find.byKey(const ValueKey('tool-result-tool-1')))
        .data!;
    expect(jsonDecode(output), result);
  });

  testWidgets('Skill 以结构化巧月面板展示名称、正文与续读位置，不暴露内部封装键', (tester) async {
    await pumpCard(
      tester,
      stored: record(
        toolName: 'read_skill',
        arguments: const {'skillId': 'skill', 'relativePath': 'SKILL.md'},
        result: jsonEncode({
          'skillId': 'skill',
          'name': 'fixture',
          'revision': 'digest',
          'source': 'import',
          'relativePath': 'SKILL.md',
          'files': ['SKILL.md', 'references/guide.md'],
          'offset': 0,
          'nextOffset': 4000,
          'content': '# 指导\n\n资源内容',
        }),
      ),
      expanded: true,
    );
    expect(find.textContaining('fixture', findRichText: true), findsWidgets);
    expect(find.textContaining('SKILL.md', findRichText: true), findsOneWidget);
    expect(find.text('位置 0–4000 · 未完'), findsOneWidget);
    expect(find.textContaining('# 指导\n\n资源内容'), findsOneWidget);
    expect(find.text('references/guide.md'), findsOneWidget);
    expect(find.textContaining('nextOffset'), findsNothing);
    expect(find.textContaining('revision'), findsNothing);
  });

  testWidgets('长输入可滚到末尾并完整复制，收起后恢复输入位置', (tester) async {
    final content = '${'文件内容\n' * 300}末尾内容';
    await pumpCard(
      tester,
      stored: record(arguments: {'path': 'notes.txt', 'content': content}),
      expanded: true,
    );
    final input = find.byKey(const PageStorageKey('tool-input-tool-1'));
    final controller = tester.widget<SingleChildScrollView>(input).controller!;
    expect(tester.getSize(input).height, lessThanOrEqualTo(240));
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    final offset = controller.offset;
    final toggle = find.byKey(const ValueKey('tool-toggle-tool-1'));
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(controller.offset, closeTo(offset, 0.5));
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.tap(find.byTooltip('复制文件内容'));
    await tester.pumpAndSettle();
    expect(copied, [content]);
    expect(tester.takeException(), isNull);
  });

  for (final status in [ToolCallStatus.succeeded, ToolCallStatus.failed]) {
    testWidgets('$status 长输出完整保留并可滚到末尾，收起再展开保留位置', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final result = List.generate(
        100,
        (index) => '第 $index 行：工具返回的完整文本',
      ).join('\n');
      await pumpCard(
        tester,
        stored: record(toolName: 'read_file', status: status, result: result),
        expanded: true,
      );
      final output = find.byKey(const ValueKey('tool-result-tool-1'));
      expect(tester.widget<Text>(output).data, result);
      expect(find.text('读取文件：notes.txt'), findsNothing);
      final scroll = find.byKey(const PageStorageKey('tool-output-tool-1'));
      final controller = tester
          .widget<SingleChildScrollView>(scroll)
          .controller!;
      expect(tester.getSize(scroll).height, lessThanOrEqualTo(240));
      expect(controller.position.extentAfter, greaterThan(0));
      await tester.drag(scroll, const Offset(0, -5000));
      await tester.pumpAndSettle();
      expect(controller.position.extentAfter, lessThan(1));
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: output, matching: find.byType(RichText)),
      );
      final lastLine = paragraph.getBoxesForSelection(
        TextSelection(
          baseOffset: result.lastIndexOf('\n') + 1,
          extentOffset: result.length,
        ),
      );
      final viewport = tester.getRect(scroll);
      for (final box in lastLine) {
        expect(
          viewport.contains(paragraph.localToGlobal(box.toRect().center)),
          isTrue,
        );
      }
      final offset = controller.offset;
      final toggle = find.byKey(const ValueKey('tool-toggle-tool-1'));
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(scroll, findsNothing);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(controller.offset, closeTo(offset, 0.5));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('输出滚到边界后继续拖动可以滚动外层列表', (tester) async {
    await pumpCard(
      tester,
      stored: record(toolName: 'read_file', result: '工具输出\n' * 100),
      expanded: true,
      trailingSpace: 1000,
    );
    final inner = find.byKey(const PageStorageKey('tool-output-tool-1'));
    final innerController = tester
        .widget<SingleChildScrollView>(inner)
        .controller!;
    final outer = tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(ListView),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;
    await tester.drag(inner, const Offset(0, -100));
    await tester.pumpAndSettle();
    expect(innerController.offset, greaterThan(0));
    expect(outer.pixels, 0);
    await tester.drag(inner, const Offset(0, -5000));
    await tester.pumpAndSettle();
    expect(innerController.position.extentAfter, lessThan(1));
    expect(outer.pixels, greaterThan(0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('文件结构化输出直接展示完整正文与分页信息', (tester) async {
    final content = '${'完整正文\n' * 80}文件末尾';
    final result = jsonEncode({
      'name': 'notes.txt',
      'text': content,
      'startLine': 1,
      'endLine': 81,
      'truncated': true,
      'nextOffset': 82,
    });
    await pumpCard(
      tester,
      stored: record(toolName: 'read_file', result: result),
      expanded: true,
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('tool-result-tool-1')))
          .data,
      '$content\n\nstartLine: 1\n\nendLine: 81\n\ntruncated: true\n\nnextOffset: 82',
    );
    expect(find.text('已读取「notes.txt」'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final expanded in [false, true]) {
    testWidgets('手动${expanded ? '展开' : '收起'}跨记录更新与滚动回看保留，切换不抢阅读位置', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final updates = StreamController<ToolCallRecord>();
      addTearDown(updates.close);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            toolCallRecordProvider('tool-1').overrideWith((ref) async* {
              yield record(status: ToolCallStatus.executing, result: null);
              yield* updates.stream;
            }),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
            home: Scaffold(
              body: ChatTranscript(
                conversationId: 'c1',
                messages: [
                  for (var i = 0; i < 30; i++)
                    ChatMessage(
                      id: 'history-$i',
                      conversationId: 'c1',
                      role: ChatRole.user,
                      parts: [TextPart(text: '历史消息 $i\n用于回看与滚动')],
                      createdAt: DateTime(2026),
                    ),
                  ChatMessage(
                    id: 'msg-1',
                    conversationId: 'c1',
                    role: ChatRole.assistant,
                    parts: const [
                      ToolCallPart(toolCallId: 'tool-1'),
                      TextPart(text: '正在处理文件'),
                    ],
                    createdAt: DateTime(2026),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      // 运行中为不可收起抬升卡片并展示实时耗时。
      expect(find.byType(ToolDiffView), findsOneWidget);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('tool-status-tool-1')))
            .data,
        endsWith('秒'),
      );
      // 完成后整段收进针脚汇总行；点开针脚行后，卡片单行支持手动展开/收起并在更新与滚动回看中保留。
      updates.add(record());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('turn-stitch-toggle')));
      await tester.pumpAndSettle();
      final toggle = find.byKey(const ValueKey('tool-toggle-tool-1'));
      final before = tester.getTopLeft(toggle).dy;
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(toggle).dy, closeTo(before, 0.5));
      expect(find.byType(ToolDiffView), findsOneWidget);
      if (!expanded) {
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(toggle).dy, closeTo(before, 0.5));
      }
      final state = tester.state(find.byType(ToolCard));
      await tester.dragFrom(const Offset(180, 120), const Offset(0, 1800));
      await tester.pumpAndSettle();
      // 巧月回到底部按钮在用户朝最新消息方向滚动时浮现。
      await tester.dragFrom(const Offset(180, 300), const Offset(0, -120));
      await tester.pumpAndSettle();
      expect(find.byTooltip('回到底部'), findsOneWidget);
      updates.add(
        record(
          arguments: const {'path': 'summary.md', 'content': '# 摘要\n补充一行'},
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('回到底部'));
      await tester.pumpAndSettle();
      expect(tester.state(find.byType(ToolCard)), same(state));
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('tool-diff-added-tool-1')))
            .data,
        '+2',
      );
      expect(
        find.byType(ToolDiffView),
        expanded ? findsOneWidget : findsNothing,
      );
      // 快速重复切换后仍回到原状态，不留下隐藏的附件触区。
      for (var i = 0; i < 4; i++) {
        await tester.tap(toggle);
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(
        find.byType(ToolDiffView),
        expanded ? findsOneWidget : findsNothing,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('读取失败保留完整工具输出，包括文件名与原因', (tester) async {
    final result = jsonEncode({
      'uri': 'content://fixture/tree/root/document/notes.txt',
      'name': 'notes.txt',
      'reason': '未能读取「notes.txt」的内容。',
    });
    await pumpCard(
      tester,
      stored: record(
        toolName: 'read_file',
        status: ToolCallStatus.failed,
        errorCode: 'fileReadFailed',
        result: result,
      ),
      expanded: true,
    );
    final output = tester
        .widget<Text>(find.byKey(const ValueKey('tool-result-tool-1')))
        .data!;
    expect(jsonDecode(output), jsonDecode(result));
    expect(tester.takeException(), isNull);
  });

  testWidgets('实际记录保存失败另行说明对话未保存，保留已有工具输出', (tester) async {
    final stored = record(
      status: ToolCallStatus.failed,
      errorCode: 'storageError',
      result: jsonEncode({
        'uri': 'content://fixture/file',
        'actionAccepted': true,
      }),
    );
    await pumpCard(tester, stored: stored, expanded: true);
    expect(find.text('相月未能保存这次对话，任务已停止。'), findsOneWidget);
    expect(find.textContaining('自动重发'), findsNothing);
    expect(find.textContaining('当前状态'), findsNothing);
    final output = tester
        .widget<Text>(find.byKey(const ValueKey('tool-result-tool-1')))
        .data!;
    expect(jsonDecode(output), jsonDecode(stored.result!));
    expect(stored.result, contains('actionAccepted'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('产物 chip 打开纯文本内容', (tester) async {
    final file = File(p.join(tempDir.path, 'summary.txt'));
    file.writeAsStringSync('摘要\n第一条');
    final stored = artifact(
      name: 'summary.txt',
      path: file.path,
      mimeType: 'text/plain',
    );
    await pumpCard(
      tester,
      stored: record(artifacts: [stored.id]),
      attachments: {stored.id: stored},
      expanded: true,
    );

    await tester.tap(find.byKey(ValueKey('tool-artifact-${stored.id}')));
    await pumpUntil(
      tester,
      () => find
          .byKey(const ValueKey('tool-artifact-content'))
          .evaluate()
          .isNotEmpty,
      reason: '文本产物面板未打开',
    );
    await _settle(tester);
    final content = find.descendant(
      of: find.byKey(const ValueKey('tool-artifact-content')),
      matching: find.byType(SelectableText),
    );
    expect(content, findsOneWidget);
    expect(tester.widget<SelectableText>(content).data, '摘要\n第一条');
  });

  testWidgets('Markdown 产物 chip 直接进入渲染预览并可切换源码', (tester) async {
    final file = File(p.join(tempDir.path, 'summary.md'));
    file.writeAsStringSync('# 摘要\n第一条');
    final stored = artifact(name: 'summary.md', path: file.path);
    await pumpCard(
      tester,
      stored: record(artifacts: [stored.id]),
      attachments: {stored.id: stored},
      expanded: true,
    );

    await tester.tap(find.byKey(ValueKey('tool-artifact-${stored.id}')));
    await pumpUntil(
      tester,
      () => find
          .byKey(const ValueKey('markdown-rendered-scroll'))
          .evaluate()
          .isNotEmpty,
      reason: 'Markdown 预览面板未打开',
    );
    await _settle(tester);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('markdown-rendered-scroll')),
        matching: find.textContaining('摘要'),
      ),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey('markdown-preview-toggle-mode')),
    );
    await _settle(tester);
    expect(
      find.byKey(const ValueKey('markdown-source-viewer')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('markdown-source-viewer')),
        matching: find.textContaining('# 摘要\n第一条'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('图片产物显示缩略图', (tester) async {
    final file = File(p.join(tempDir.path, 'shot.png'));
    file.writeAsBytesSync(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8'
        'z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
      ),
    );
    final stored = artifact(
      name: 'shot.png',
      path: file.path,
      mimeType: 'image/png',
      kind: AttachmentKind.image,
      size: file.lengthSync(),
    );
    await pumpCard(
      tester,
      stored: record(artifacts: [stored.id]),
      attachments: {stored.id: stored},
      expanded: true,
    );

    await tester.tap(find.byKey(ValueKey('tool-artifact-${stored.id}')));
    await pumpUntil(
      tester,
      () => find.byType(InteractiveViewer).evaluate().isNotEmpty,
      reason: '图片产物预览页未打开',
    );
    await _settle(tester);
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('shot.png'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('产物文件不存在时给出明确文案', (tester) async {
    final stored = artifact(
      name: 'gone.md',
      path: p.join(tempDir.path, 'gone.md'),
    );
    await pumpCard(
      tester,
      stored: record(artifacts: [stored.id]),
      attachments: {stored.id: stored},
      expanded: true,
    );

    await tester.tap(find.byKey(ValueKey('tool-artifact-${stored.id}')));
    await pumpUntil(
      tester,
      () => find.text('产物文件不存在，可能已被删除或移动。').evaluate().isNotEmpty,
      reason: '缺失产物提示对话框未打开',
    );
    await _settle(tester);
    expect(find.text('产物文件不存在，可能已被删除或移动。'), findsOneWidget);
    expect(find.text('gone.md'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('二进制产物不按文本预览', (tester) async {
    final file = File(p.join(tempDir.path, 'data.bin'));
    file.writeAsBytesSync(const [0, 159, 146, 150]);
    final stored = artifact(
      name: 'data.bin',
      path: file.path,
      mimeType: 'application/octet-stream',
      size: 4,
    );
    await pumpCard(
      tester,
      stored: record(artifacts: [stored.id]),
      attachments: {stored.id: stored},
      expanded: true,
    );

    await tester.tap(find.byKey(ValueKey('tool-artifact-${stored.id}')));
    await pumpUntil(
      tester,
      () => find.text('application/octet-stream · 4 B').evaluate().isNotEmpty,
      reason: '二进制产物信息对话框未打开',
    );
    await _settle(tester);
    expect(find.text('application/octet-stream · 4 B'), findsOneWidget);
    expect(find.text('data.bin'), findsWidgets);
    expect(find.byKey(const ValueKey('tool-artifact-content')), findsNothing);
  });
}

/// 有界推进 UI 与真实异步：读文件与面板动画都要走真实事件循环。
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 60));
  }
}

class _FakeToolCalls implements ToolCallRepository {
  _FakeToolCalls(this.record);

  final ToolCallRecord? record;

  @override
  Stream<ToolCallRecord> watchById(String id) {
    final value = record;
    return value == null
        ? const Stream<ToolCallRecord>.empty()
        : Stream<ToolCallRecord>.value(value);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('卡片测试只用 watchById');
}
