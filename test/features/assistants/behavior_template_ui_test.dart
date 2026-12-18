import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/assistant.dart';
import 'package:phase/data/models/behavior_template_config.dart';
import 'package:phase/data/models/personalization.dart';
import 'package:phase/features/assistants/behavior_template_editor_sheet.dart';
import 'package:phase/features/assistants/behavior_template_preview_sheet.dart';
import 'package:phase/features/chat/context/builtin_behavior_templates.dart';

void main() {
  for (final (label, theme) in [
    ('素绢浅色', AppTheme.light()),
    ('墨纸深色', AppTheme.dark()),
  ]) {
    testWidgets('行为模板编辑器支持复制内置、替换、恢复默认与升级版本提示（$label）', (tester) async {
      BehaviorTemplateSlot? result;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () async {
                    result = await showBehaviorTemplateEditorSheet(
                      context,
                      kind: BehaviorTemplateSlotKind.chat,
                      initialSlot: const BehaviorTemplateSlot(
                        mode: BehaviorTemplateMode.append,
                        customText: '旧自定义补充',
                        baseBuiltinVersion: 'v0.4',
                      ),
                    );
                  },
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      // 显示版本升级保留提示与只读内置原文
      expect(find.textContaining('当前自定义基于 v0.4'), findsOneWidget);
      expect(find.textContaining('闲聊可以只回一句'), findsOneWidget);

      // 点击恢复默认应返回 inherited
      await tester.tap(find.byKey(const ValueKey('behavior-template-reset')));
      await tester.pumpAndSettle();
      expect(result, BehaviorTemplateSlot.inherited);
    });

    testWidgets('装配预览底板支持切换 Chat / Agent 并展示来源与生效状态（$label）', (tester) async {
      final assistant = Assistant(
        id: 'a-preview',
        name: '明月',
        persona: '风趣务实',
        systemPrompt: '专注技术写作。',
        behaviorTemplateConfig: const AssistantBehaviorTemplateConfig()
            .withSlot(
              BehaviorTemplateSlotKind.chat,
              const BehaviorTemplateSlot(
                mode: BehaviorTemplateMode.replace,
                customText: '专属 Chat 文案测试',
                baseBuiltinVersion: BuiltinBehaviorTemplates.currentVersion,
              ),
            ),
        createdAt: DateTime(2026, 12, 18),
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () {
                    showBehaviorTemplateAssemblyPreviewSheet(
                      context,
                      draftAssistant: assistant,
                      globalSettings: const GlobalPersonalizationSettings(
                        preferences: UserPreferences(
                          customInstructions: '优先给结论',
                        ),
                      ),
                      policy: resolveEffectiveContextPolicy(
                        global: const GlobalPersonalizationSettings(),
                      ),
                    );
                  },
                  child: const Text('预览'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('预览'));
      await tester.pumpAndSettle();

      expect(find.textContaining('专属 Chat 文案测试'), findsOneWidget);
      expect(find.textContaining('助手自定义替换'), findsOneWidget);

      await tester.tap(find.text('Agent 预览'));
      await tester.pumpAndSettle();
      expect(find.textContaining('接到明确任务后'), findsOneWidget);
    });
  }
}
