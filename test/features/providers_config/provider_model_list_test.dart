import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/features/providers_config/provider_form_sections.dart';
import 'package:phase/features/providers_config/provider_model_row.dart';

import 'provider_test_harness.dart';

void main() {
  for (final dark in [false, true]) {
    testWidgets('新增服务商拉取 500 项后按需构建，搜索和修改只更新目标行（${dark ? '深色' : '浅色'}）', (
      tester,
    ) async {
      final harness = ProviderTestHarness();
      addTearDown(harness.dispose);
      harness.provider.listModelsHandler = () async => [
        for (var i = 0; i < 500; i++)
          ProfileModel(id: 'Remote-${i.toString().padLeft(3, '0')}'),
        const ProfileModel(id: 'Remote-499'),
        const ProfileModel(id: '  '),
      ];
      await harness.pump(
        tester,
        theme: dark ? AppTheme.dark() : AppTheme.light(),
      );
      await tapProviderControl(tester, keyed('add-provider'));
      await choosePreset(tester, 'deepseek');
      await tapProviderControl(tester, keyed('test-provider'));
      expect(find.text('已连接 · 获取到 500 个模型'), findsOneWidget);
      await revealProviderControl(tester, keyed('enabled-Remote-000'));
      final mountedRows = find.byType(ProviderModelRow, skipOffstage: false);
      expect(mountedRows.evaluate().length, inInclusiveRange(1, 30));
      expect(keyed('enabled-Remote-499'), findsNothing);

      await searchModels(tester, '  remote-49  ');
      expect(keyed('enabled-Remote-000'), findsNothing);
      await revealProviderControl(tester, keyed('enabled-Remote-490'));
      final form = find.byType(ProviderFormSections, skipOffstage: false);
      final formBefore = tester.widget(form);
      final neighbor = keyed('enabled-Remote-491');
      final switchBefore = tester.widget(neighbor);
      await tapProviderControl(tester, keyed('enabled-Remote-490'));
      expect(modelEnabledValue(tester, 'Remote-490'), isTrue);
      expect(find.text('模型 · 启用 1 / 500', skipOffstage: false), findsOneWidget);
      expect(tester.widget(form), same(formBefore));
      expect(tester.widget(neighbor), same(switchBefore));

      await searchModels(tester, 'absent');
      expect(find.text('没有匹配的模型'), findsOneWidget);
      await tapProviderControl(tester, find.text('显示全部模型'));
      expect(keyed('enabled-Remote-000'), findsOneWidget);
      await tester.fling(
        keyed('provider-edit-scroll'),
        const Offset(0, -800),
        4000,
      );
      await tester.pumpAndSettle();
      expect(keyed('enabled-Remote-000'), findsNothing);
      expect(mountedRows.evaluate().length, inInclusiveRange(1, 30));
      await searchModels(tester, 'Remote-490');
      expect(modelEnabledValue(tester, 'Remote-490'), isTrue);
      await tapProviderControl(tester, keyed('save-provider'));
      final saved = (await tester.runAsync(harness.repository.listProfiles))!
          .single;
      expect(saved.models, hasLength(500));
      expect(
        saved.models.where((model) => model.enabled).single.id,
        'Remote-490',
      );
      expect(tester.takeException(), isNull);
    });
  }
}
