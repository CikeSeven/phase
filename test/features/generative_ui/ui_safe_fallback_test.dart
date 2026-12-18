import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/conversation.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/features/chat/conversation_export.dart';
import 'package:phase/features/generative_ui/engine/ui_expression_engine.dart';
import 'package:phase/features/generative_ui/engine/ui_fallback_synthesizer.dart';
import 'package:phase/features/generative_ui/engine/ui_parser.dart';
import 'package:phase/features/generative_ui/engine/ui_validator.dart';
import 'package:phase/features/generative_ui/widgets/ui_block_host.dart';

Widget _wrap(Widget child, {Brightness brightness = Brightness.light}) {
  return MaterialApp(
    theme: brightness == Brightness.light ? AppTheme.light() : AppTheme.dark(),
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );
}

void main() {
  group('生成式 UI 解析、校验与导出安全降级', () {
    test('未闭合起始标签 <phase-ui 流结束时封装为降级块，不向正文裸露原始标记', () {
      const broken = '正文前段\n<phase-ui version="1" id="broken" title="测试"';
      final parts = UiParser.splitContentParts(
        broken,
        basePartId: 'm1',
        isStreaming: false,
      );
      final texts = parts.whereType<TextPart>().map((p) => p.text).join();
      expect(texts, isNot(contains('<phase-ui')));
      expect(parts.whereType<GeneratedUiPart>(), hasLength(1));
      expect(
        parts.whereType<GeneratedUiPart>().single.status,
        GeneratedUiStatus.incomplete,
      );
    });

    test('UiExpressionEngine.validateSyntax 静态拦截白名单外未知函数调用', () {
      final engine = UiExpressionEngine();
      expect(engine.validateSyntax('round(12.34, 1)'), isNull);
      expect(engine.validateSyntax('evilEval(1 + 2)'), isNotNull);
      expect(engine.validateSyntax('1 + unknownHelper(x)'), isNotNull);
    });

    test('EOF 未闭合父标签不误判为已闭合，且导出绝不倾倒原始 XML', () {
      const incompleteXml = '''
<phase-ui version="1" id="u1" form="card" title="季度总结">
  <Column gap="2">
    <Text value="营收同比增长 18%"/>''';
      final doc = UiValidator().validate(
        UiParser.parseDocument(incompleteXml, allowIncomplete: false),
      );
      expect(doc.children.first.isClosed, isFalse);

      final readable = UiFallbackSynthesizer.extractReadableMarkdown(doc);
      expect(readable, isNotNull);
      expect(readable, contains('季度总结'));
      expect(readable, contains('营收同比增长 18%'));
      expect(readable, isNot(contains('<phase-ui')));

      final msg = ChatMessage(
        id: 'a1',
        conversationId: 'c1',
        role: ChatRole.assistant,
        parts: const [
          GeneratedUiPart(
            partId: 'p1',
            blockId: 'blk1',
            uiId: 'u1',
            title: '季度总结',
            rawSource: incompleteXml,
          ),
          WritingBlockPart(
            draftId: 'd1',
            blockId: 'wb1',
            title: '客户邮件',
            content: '您好，本周进展顺利。',
          ),
        ],
        createdAt: DateTime(2026, 5, 1),
      );
      final exported = conversationMarkdown(
        ConversationThread(
          conversation: Conversation(
            id: 'c1',
            title: '导出测试',
            createdAt: DateTime(2026, 5, 1),
            updatedAt: DateTime(2026, 5, 1),
            currentMessageId: 'a1',
          ),
          messages: [msg],
          branch: [msg],
        ),
        toolCalls: const {},
        attachments: const [],
        exportedAt: DateTime(2026, 5, 1),
      );
      expect(exported, contains('营收同比增长 18%'));
      expect(exported, contains('您好，本周进展顺利。'));
      expect(exported, isNot(contains('<phase-ui')));
      expect(exported, isNot(contains('```xml')));
    });
  });

  group('UiBlockHost 渲染隔离、#text 插值与三级柔和降级（浅/深色）', () {
    testWidgets('#text 内容中 {expr} 正确求值，不裸露花括号表达式', (tester) async {
      const xml = '''
<phase-ui version="1" id="calc" form="panel" title="总价">
  <state name="a" type="number" initial="12"/>
  <state name="b" type="number" initial="18"/>
  <Column gap="2">
    <Text>合计 {a + b} 元</Text>
  </Column>
</phase-ui>''';
      await tester.pumpWidget(
        _wrap(
          const UiBlockHost(
            part: GeneratedUiPart(
              partId: 'p1',
              blockId: 'b1',
              uiId: 'calc',
              rawSource: xml,
            ),
            conversationId: 'c1',
            messageId: 'm1',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('合计 30 元'), findsOneWidget);
      expect(find.textContaining('{a + b}'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('单节点运行期表达式异常被隔离且脱敏，不影响兄弟正常正文、零红屏崩溃', (tester) async {
      const xml = '''
<phase-ui version="1" id="iso" form="panel" title="局部隔离">
  <Column gap="2">
    <Text value="正常段落一"/>
    <Text value={nonExistentFn(1)}/>
    <UnknownSecretTag foo="bar"/>
    <Text value="正常段落二"/>
  </Column>
</phase-ui>''';
      await tester.pumpWidget(
        _wrap(
          const UiBlockHost(
            part: GeneratedUiPart(
              partId: 'p-iso',
              blockId: 'b-iso',
              uiId: 'iso',
              rawSource: xml,
            ),
            conversationId: 'c1',
            messageId: 'm1',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('正常段落一'), findsOneWidget);
      expect(find.text('正常段落二'), findsOneWidget);
      // 不暴露内部未知标签名与底层词法报错
      expect(find.textContaining('UnknownSecretTag'), findsNothing);
      expect(find.textContaining('nonExistentFn'), findsNothing);
      expect(find.text('不支持的组件'), findsOneWidget);
      expect(find.text('部分内容暂未能渲染'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    for (final brightness in [Brightness.light, Brightness.dark]) {
      testWidgets('${brightness.name} 主题三级降级链（Tier1 / Tier2 / Tier3）正常呈现', (
        tester,
      ) async {
        var regenTapped = false;

        // Tier 1: 版本高于支持但含 <fallback>
        const tier1Xml = '''
<phase-ui version="99" id="future" form="card" title="未来组件">
  <fallback>这是可读的**纯文本降级摘要**。</fallback>
</phase-ui>''';
        await tester.pumpWidget(
          _wrap(
            const UiBlockHost(
              part: GeneratedUiPart(
                partId: 't1',
                blockId: 'b-t1',
                uiId: 'future',
                status: GeneratedUiStatus.unsupportedVersion,
                rawSource: tier1Xml,
              ),
              conversationId: 'c1',
              messageId: 'm1',
            ),
            brightness: brightness,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('纯文本降级摘要'), findsOneWidget);
        expect(find.text('查看描述'), findsOneWidget);

        // Tier 2: 100% 节点失败但含标题/文本，自动升级为柔和正文卡
        const tier2Xml = '''
<phase-ui version="1" id="allfail" form="card" title="降级标题">
  <UnknownOnlyA/>
  <UnknownOnlyB/>
</phase-ui>''';
        await tester.pumpWidget(
          _wrap(
            const UiBlockHost(
              part: GeneratedUiPart(
                partId: 't2',
                blockId: 'b-t2',
                uiId: 'allfail',
                rawSource: tier2Xml,
              ),
              conversationId: 'c1',
              messageId: 'm1',
            ),
            brightness: brightness,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('降级标题'), findsOneWidget);
        expect(find.text('内容未完整渲染'), findsOneWidget);
        expect(find.textContaining('UnknownOnlyA'), findsNothing);

        // Tier 3: 完全无可读内容 -> 克制单行兜底 + 重新生成 + 查看原始描述
        await tester.pumpWidget(
          _wrap(
            UiBlockHost(
              part: const GeneratedUiPart(
                partId: 't3',
                blockId: 'b-t3',
                uiId: 'empty',
                status: GeneratedUiStatus.invalid,
                rawSource: '<phase-ui version="1" id="empty"></phase-ui>',
              ),
              conversationId: 'c1',
              messageId: 'm1',
              onRegenerate: () => regenTapped = true,
            ),
            brightness: brightness,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('该交互内容未能完整生成'), findsOneWidget);
        expect(find.text('重新生成'), findsOneWidget);
        expect(find.text('查看原始描述'), findsOneWidget);

        await tester.tap(find.text('重新生成'));
        await tester.pump();
        expect(regenTapped, isTrue);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
