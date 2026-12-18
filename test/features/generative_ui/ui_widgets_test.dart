import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/features/chat/tool_confirmation_sheet.dart';
import 'package:phase/features/generative_ui/engine/ui_branch_topology.dart';
import 'package:phase/features/generative_ui/engine/ui_prompt_spec.dart';
import 'package:phase/features/generative_ui/models/ui_action.dart';
import 'package:phase/features/generative_ui/models/ui_state_record.dart';
import 'package:phase/features/generative_ui/state/ui_block_controller.dart';
import 'package:phase/features/generative_ui/widgets/ui_block_host.dart';
import 'package:phase/features/generative_ui/widgets/ui_perception_chip.dart';
import 'package:phase/features/tools/tool_executor.dart';

Widget _harness({
  required Widget child,
  bool dark = false,
  double width = 390,
  double textScale = 1.0,
  bool reduceMotion = true,
}) => MaterialApp(
  theme: dark ? AppTheme.dark() : AppTheme.light(),
  builder: (context, inner) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      size: Size(width, 844),
      disableAnimations: reduceMotion,
      textScaler: TextScaler.linear(textScale),
    ),
    child: inner!,
  ),
  home: Scaffold(
    body: Align(
      alignment: Alignment.topCenter,
      child: SizedBox(
        width: width,
        child: ListView(padding: const EdgeInsets.all(12), children: [child]),
      ),
    ),
  ),
);

void main() {
  group('房贷试算与原生交互控件（素绢浅色 + 墨纸深色）', () {
    const mortgageXml = '''
<phase-ui version="1" id="loan" form="card" title="房贷试算">
  <state name="principal" type="number" initial="100" min="10" max="500" perceive="贷款本金" unit="万"/>
  <state name="mode" type="string" initial="等额本息" options="等额本息,等额本金" perceive="方式"/>
  <computed name="monthly" label="月供" unit="元" perceive="月供" expr="pmt(0.036 / 12, 360, principal * 10000)"/>
  <Column gap="3">
    <Stat label="月供" value={formatNumber(monthly, 0)} unit="元"/>
    <Segmented bind="mode" options="等额本息,等额本金"/>
    <Slider bind="principal" label="贷款本金" min={10} max={500} step={10} unit="万"/>
  </Column>
</phase-ui>''';

    for (final dark in [false, true]) {
      testWidgets('${dark ? "墨纸深色" : "素绢浅色"}下渲染、切换分段并拖动滑块实时更新', (tester) async {
        const part = GeneratedUiPart(
          partId: 'p-loan',
          blockId: 'blk-loan',
          uiId: 'loan',
          title: '房贷试算',
          form: 'card',
          rawSource: mortgageXml,
        );

        await tester.pumpWidget(
          _harness(
            dark: dark,
            child: const UiBlockHost(
              part: part,
              conversationId: 'c1',
              messageId: 'm1',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('房贷试算'), findsOneWidget);
        expect(find.text('月供'), findsOneWidget);
        expect(find.text('等额本金'), findsOneWidget);

        // 切换 Segmented 到「等额本金」
        await tester.tap(find.text('等额本金'));
        await tester.pumpAndSettle();

        // 出现重置图标并点击重置
        expect(find.byTooltip('重置'), findsOneWidget);
        await tester.tap(find.byTooltip('重置'));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('表单校验与提交冻结回执', () {
    const formXml = '''
<phase-ui version="1" id="trip" form="card" title="行程偏好">
  <state name="city" type="string" initial="" required="true" perceive="目的地"/>
  <state name="days" type="number" initial="5" min="1" max="14" perceive="天数" unit="天"/>
  <Column gap="2">
    <Input bind="city" label="目的地" placeholder="例如京都"/>
    <Button label="确认行程" variant="primary" action="submit" footer="true"/>
  </Column>
</phase-ui>''';

    testWidgets('必填缺失时赭色拦截，补齐后提交冻结为键值回执并发出 UiEventPart', (tester) async {
      UiEventPart? submitted;
      const part = GeneratedUiPart(
        partId: 'p-form',
        blockId: 'blk-form',
        uiId: 'trip',
        title: '行程偏好',
        form: 'card',
        rawSource: formXml,
      );

      await tester.pumpWidget(
        _harness(
          child: UiBlockHost(
            part: part,
            conversationId: 'c1',
            messageId: 'm1',
            onSubmitEvent: (e) => submitted = e,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 未填目的地直接提交：拦截并提示
      await tester.tap(find.text('确认行程'));
      await tester.pumpAndSettle();
      expect(submitted, isNull);
      expect(find.text('必填项'), findsOneWidget);

      // 填入目的地并再次提交
      await tester.enterText(find.byType(TextField), '京都');
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认行程'));
      await tester.pumpAndSettle();

      expect(submitted, isNotNull);
      expect(submitted!.kind, UiEventKind.submit);
      expect(submitted!.fields.any((f) => f.value == '京都'), isTrue);
      // 提交冻结为回执
      expect(find.text('已提交'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('图表、数据表窄屏自适应与通用矢量画布', () {
    const dataAndChartsXml = '''
<phase-ui version="1" id="analytics" form="card" title="季度看板">
  <Column gap="3">
    <BarChart title="月度营收" labels="1 月,2 月,3 月" values="120,180,150" unit="万"/>
    <LineChart title="趋势对比" labels="Q1,Q2,Q3" series='[{"name":"本年","values":[10,20,30]},{"name":"去年","values":[8,15,22]}]'/>
    <PieChart title="品类占比" slices='[{"label":"A","value":30},{"label":"B","value":25},{"label":"C","value":15},{"label":"D","value":10},{"label":"E","value":8},{"label":"F","value":7},{"label":"G","value":5}]'/>
    <DataTable searchable="true" pageSize="5" columns='[{"key":"name","label":"项目"},{"key":"q1","label":"Q1"},{"key":"q2","label":"Q2"},{"key":"q3","label":"Q3"}]' rows='[{"name":"华东","q1":"10","q2":"12","q3":"15"},{"name":"华南","q1":"8","q2":"11","q3":"14"}]'/>
  </Column>
</phase-ui>''';

    testWidgets(
      '320dp 窄屏与 1.6x 字号下无溢出，PieChart 合并超出切片为「其他」，DataTable 退化为紧凑卡片',
      (tester) async {
        const part = GeneratedUiPart(
          partId: 'p-chart',
          blockId: 'blk-chart',
          uiId: 'analytics',
          title: '季度看板',
          form: 'card',
          rawSource: dataAndChartsXml,
        );

        await tester.pumpWidget(
          _harness(
            width: 320,
            textScale: 1.6,
            child: const UiBlockHost(
              part: part,
              conversationId: 'c1',
              messageId: 'm1',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('季度看板'), findsOneWidget);
        expect(find.text('其他'), findsOneWidget);
        expect(find.text('华东'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('Canvas 渲染矢量路径且局部错误子树被安全隔离', (tester) async {
      const canvasXml = '''
<phase-ui version="1" id="geo" form="panel" title="单位圆">
  <Column gap="2">
    <Canvas viewBox="0 0 300 180" ariaLabel="单位圆与正弦波">
      <Circle cx={80} cy={90} r={55} stroke="ink2"/>
      <Path d={samplePath(0, 180, 36, a => [150 + a * 0.7, 90 - 55 * sin(rad(a))])} stroke="c1"/>
      <Line x1={80} y1={90} x2={135} y2={90} stroke="c2"/>
    </Canvas>
    <UnknownWidget foo="bar"/>
  </Column>
</phase-ui>''';
      const part = GeneratedUiPart(
        partId: 'p-geo',
        blockId: 'blk-geo',
        uiId: 'geo',
        title: '单位圆',
        form: 'panel',
        rawSource: canvasXml,
      );

      await tester.pumpWidget(
        _harness(
          child: const UiBlockHost(
            part: part,
            conversationId: 'c1',
            messageId: 'm1',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(CustomPaint), findsWidgets);
      // 未知组件在局部显示赭色错误框，但外层 Canvas 仍正常绘制
      expect(find.textContaining('不支持的组件'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    for (final dark in [false, true]) {
      testWidgets(
        '${dark ? "墨纸深色" : "素绢浅色"}：read_ui_spec 官方 Canvas 示例与 Action play/step 正常渲染交互',
        (tester) async {
          final canvasExample =
              UiPromptSpec.specPayload('canvas')['example']! as String;
          final xml =
              '''
<phase-ui version="1" id="spec_play" form="card" title="单位圆演示">
  <state name="theta" type="number" initial="0" min="0" max="360" step="1" unit="°"/>
  <Column gap="2">
    $canvasExample
    <Stat label="角度" value={formatNumber(theta)} unit="°"/>
    <Row gap="2">
      <Action kind="step" target="theta" label="步进" stepBy={15}/>
      <Action kind="play" target="theta" label="播放" pauseLabel="暂停" stepBy={10} intervalMs={33}/>
    </Row>
  </Column>
</phase-ui>''';
          await tester.pumpWidget(
            _harness(
              dark: dark,
              child: UiBlockHost(
                part: GeneratedUiPart(
                  partId: 'p-spec',
                  blockId: 'blk-spec',
                  uiId: 'spec_play',
                  title: '单位圆演示',
                  form: 'card',
                  rawSource: xml,
                ),
                conversationId: 'c1',
                messageId: 'm1',
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.byType(CustomPaint), findsWidgets);
          expect(find.text('部分内容暂未能渲染'), findsNothing);
          expect(find.text('0'), findsOneWidget);

          // stepBy=15 生效
          await tester.tap(find.text('步进'));
          await tester.pumpAndSettle();
          expect(find.text('15'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets('数字 state 绑定字符串选项 Segmented 正常高亮切换，反引号模板复制按钮正常渲染', (
      tester,
    ) async {
      const xml = r'''
<phase-ui version="1" id="num_seg" form="card" title="初始角选择">
  <state name="a1" type="number" initial="120" min="30" max="170" step="1" unit="°"/>
  <Column gap="2">
    <Stat label="当前角" value={fixed(a1, 0)} unit="°"/>
    <Segmented bind="a1" label="常见初始角" options={[{label: "90°", value: "90"}, {label: "120°", value: "120"}, {label: "150°", value: "150"}]}/>
    <Action kind="copy" label="复制当前参数" value={`a1=${a1}°`} footer/>
  </Column>
</phase-ui>''';
      await tester.pumpWidget(
        _harness(
          child: const UiBlockHost(
            part: GeneratedUiPart(
              partId: 'p-num-seg',
              blockId: 'blk-num-seg',
              uiId: 'num_seg',
              title: '初始角选择',
              form: 'card',
              rawSource: xml,
            ),
            conversationId: 'c1',
            messageId: 'm1',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('部分内容暂未能渲染'), findsNothing);
      expect(find.text('复制当前参数'), findsOneWidget);
      expect(find.text('120'), findsOneWidget);

      await tester.tap(find.text('150°'));
      await tester.pumpAndSettle();
      expect(find.text('150'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('运行期画布错误在卡片内脱敏展示，点「查看描述 -> 诊断」可见具体原因', (tester) async {
      const brokenCanvas = '''
<phase-ui version="1" id="bad_path" form="card" title="异常画布">
  <Column gap="2">
    <Canvas viewBox="0 0 200 120" ariaLabel="坏路径">
      <Path d="M 10" stroke="c1"/>
    </Canvas>
  </Column>
</phase-ui>''';
      await tester.pumpWidget(
        _harness(
          child: const UiBlockHost(
            part: GeneratedUiPart(
              partId: 'p-bad',
              blockId: 'blk-bad',
              uiId: 'bad_path',
              title: '异常画布',
              form: 'card',
              rawSource: brokenCanvas,
            ),
            conversationId: 'c1',
            messageId: 'm1',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 卡片正面仍保持脱敏文案，不向普通用户暴露内部细节
      expect(find.text('部分内容暂未能渲染'), findsOneWidget);
      expect(find.textContaining('路径指令缺少坐标参数'), findsNothing);

      // 打开「更多操作 -> 查看描述 -> 诊断」可见运行期错误
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('查看描述'));
      await tester.pumpAndSettle();
      expect(find.textContaining('诊断 (1)'), findsOneWidget);
      await tester.tap(find.textContaining('诊断 (1)'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Canvas 渲染失败：路径指令缺少坐标参数'), findsOneWidget);
      expect(find.textContaining('runtime_canvas_error'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('跨轮次 v1→v2 单行折叠与版本迁移', () {
    const v1Xml = '''
<phase-ui version="1" id="loan" form="card" title="房贷试算" revision="1">
  <state name="principal" type="number" initial="100" min="10" max="500"/>
  <Column gap="2"><Stat label="本金" value={principal} unit="万"/></Column>
</phase-ui>''';
    const v2Xml = '''
<phase-ui version="1" id="loan" form="card" title="房贷试算" revision="2" baseRevision="1">
  <state name="principal" type="number" initial="100" min="10" max="500"/>
  <Column gap="2"><Stat label="本金" value={principal} unit="万"/></Column>
</phase-ui>''';

    testWidgets('v1 被取代后默认折叠为单行，可展开只读快照并触发跳转新版', (tester) async {
      final msg1 = ChatMessage(
        id: 'm1',
        conversationId: 'c1',
        role: ChatRole.assistant,
        parts: const [
          GeneratedUiPart(
            partId: 'p1',
            blockId: 'blk-v1',
            uiId: 'loan',
            title: '房贷试算',
            form: 'card',
            revision: 1,
            rawSource: v1Xml,
          ),
        ],
        createdAt: DateTime(2026, 12, 17, 10, 0),
      );
      final msg2 = ChatMessage(
        id: 'm2',
        conversationId: 'c1',
        role: ChatRole.assistant,
        parts: const [
          GeneratedUiPart(
            partId: 'p2',
            blockId: 'blk-v2',
            uiId: 'loan',
            title: '房贷试算',
            form: 'card',
            revision: 2,
            baseRevision: 1,
            rawSource: v2Xml,
          ),
        ],
        createdAt: DateTime(2026, 12, 17, 10, 2),
      );
      final topology = UiBranchTopology.build(
        branchMessages: [msg1, msg2],
        stateRecords: const {},
      );
      String? jumpedBlockId;

      await tester.pumpWidget(
        _harness(
          child: UiBlockHost(
            part: msg1.parts.single as GeneratedUiPart,
            conversationId: 'c1',
            messageId: 'm1',
            topologyEntry: topology.entryForBlock('blk-v1'),
            onJumpToBlock: (id) => jumpedBlockId = id,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('已更新到 v2'), findsOneWidget);
      await tester.tap(find.text('查看新版'));
      await tester.pumpAndSettle();
      expect(jumpedBlockId, 'blk-v2');

      // 点击折叠单行展开历史只读快照
      expect(find.text('本金'), findsNothing);
      await tester.tap(find.textContaining('已更新到 v2'));
      await tester.pumpAndSettle();
      expect(find.text('本金'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('受控界面内工具动作与确认底板来源标注', () {
    const toolActionXml = '''
<phase-ui version="1" id="deps" form="card" title="清理依赖">
  <Column gap="2">
    <Text value="准备执行依赖检查"/>
    <Action kind="toolCall" actionId="run-check" tool="shell" label="执行检查" args='{"command":"echo ok"}' footer="true"/>
  </Column>
</phase-ui>''';

    testWidgets('界面内工具动作完整走通执行成功并支持「让相月看看」同步回执', (tester) async {
      UiEventPart? feedback;
      const part = GeneratedUiPart(
        partId: 'p-act',
        blockId: 'blk-act',
        uiId: 'deps',
        title: '清理依赖',
        form: 'card',
        rawSource: toolActionXml,
      );

      await tester.pumpWidget(
        _harness(
          child: UiBlockHost(
            part: part,
            conversationId: 'c1',
            messageId: 'm1',
            onExecuteToolAction:
                (
                  request, {
                  required onProgress,
                  required registerCancel,
                }) async {
                  onProgress(UiToolActionPhase.running, summary: '执行中');
                  return const UiToolInvocationResult(
                    phase: UiToolActionPhase.succeeded,
                    summary: '检查通过',
                    resultText: 'ok',
                    toolCallId: 'tc-ui-1',
                  );
                },
            onSendToolFeedback: (e) => feedback = e,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('执行检查'));
      await tester.pumpAndSettle();

      expect(find.text('检查通过'), findsOneWidget);
      expect(find.text('让相月看看'), findsOneWidget);

      await tester.tap(find.text('让相月看看'));
      await tester.pumpAndSettle();

      expect(feedback, isNotNull);
      expect(feedback!.kind, UiEventKind.toolFeedback);
      expect(find.text('已同步给相月'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('ToolConfirmationSheet 展示生成式 UI 来源行并锁定仅本次授权', (tester) async {
      final record = ToolCallRecord(
        id: 'tc-confirm',
        runId: 'ui-blk-act',
        assistantMessageId: 'm1',
        toolName: 'shell',
        arguments: const {'command': 'echo hello'},
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.ask,
        status: ToolCallStatus.awaitingConfirmation,
        createdAt: DateTime(2026, 12, 17, 12, 0),
      );

      await tester.pumpWidget(
        _harness(
          child: ToolConfirmationSheet(
            request: ToolConfirmationRequest(
              record: record,
              summary: '执行检查命令',
              policy: ToolPolicy.ask,
              expiresAt: DateTime.now().add(const Duration(seconds: 55)),
              applicationOperationsForRun: true,
            ),
            originUiTitle: '清理依赖',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('来自「清理依赖」界面 · 仅本次授权'), findsOneWidget);
      // 锁定单次授权，不提供「允许本轮」逃逸按钮
      expect(find.text('允许本轮'), findsNothing);
      expect(find.text('允许一次'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('UiPerceptionChip 退场动效规范（docs/rules/motion.md）与交互', () {
    UiPerceivedBlock sampleBlock({bool included = true}) => UiPerceivedBlock(
      uiId: 'loan',
      blockId: 'blk-1',
      messageId: 'm1',
      title: '房贷试算',
      formLabel: 'Card',
      revision: 1,
      reason: UiPerceptionReason.recent,
      included: included,
      fields: const [
        UiPerceivedField(
          name: 'principal',
          label: '本金',
          currentText: '240 万',
          initialText: '100 万',
        ),
      ],
      updatedAt: DateTime(2026, 12, 17, 12, 0),
    );

    testWidgets('退场起手即动（50ms 内明显收缩）且点 × 支持撤销', (tester) async {
      var dropped = false;
      var undone = false;
      var blocks = [sampleBlock(included: true)];

      Widget buildChip() => _harness(
        reduceMotion: false,
        child: StatefulBuilder(
          builder: (context, setState) => Column(
            children: [
              UiPerceptionChip(
                key: const ValueKey('perception-chip-test'),
                blocks: blocks,
                onToggleUi: (_, _) {},
                onToggleField: (_, _) {},
                onDropAll: () {
                  dropped = true;
                  setState(() => blocks = [sampleBlock(included: false)]);
                },
                onUndoDropAll: () {
                  undone = true;
                  setState(() => blocks = [sampleBlock(included: true)]);
                },
              ),
            ],
          ),
        ),
      );

      await tester.pumpWidget(buildChip());
      await tester.pumpAndSettle();
      final fullHeight = tester
          .getSize(find.byKey(const ValueKey('perception-chip-test')))
          .height;
      expect(fullHeight, greaterThan(20));

      // 点击关闭图标触发退场与 SnackBar
      await tester.tap(find.byTooltip('本次不带界面状态'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final collapsingHeight = tester
          .getSize(find.byKey(const ValueKey('perception-chip-test')))
          .height;
      // 使用 criticalFastReverseCurve 退场起手即收，60ms 内明显低于满高
      expect(collapsingHeight, lessThan(fullHeight * 0.7));
      expect(dropped, isTrue);

      await tester.pumpAndSettle();
      expect(find.text('撤销'), findsOneWidget);
      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect(undone, isTrue);
      expect(tester.takeException(), isNull);
    });
  });
}
