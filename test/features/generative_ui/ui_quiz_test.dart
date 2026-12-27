import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/theme/qiaoyue_colors.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/features/chat/chat_markdown.dart';
import 'package:phase/features/generative_ui/engine/ui_parser.dart';
import 'package:phase/features/generative_ui/models/ui_state_record.dart';
import 'package:phase/features/generative_ui/widgets/ui_block_host.dart';
import 'package:phase/features/generative_ui/widgets/ui_color_resolver.dart';
import 'package:phase/features/generative_ui/widgets/ui_node_renderer.dart';

Widget _quiz(
  String body, {
  bool dark = false,
  double scale = 1,
  void Function(GeneratedUiStateRecord)? onChange,
}) {
  final part =
      UiParser.splitContentParts(
            '<phase-ui id="quiz" form="card">$body</phase-ui>',
            basePartId: 'answer',
          ).single
          as GeneratedUiPart;
  return MaterialApp(
    theme: dark ? AppTheme.dark() : AppTheme.light(),
    home: MediaQuery(
      data: MediaQueryData(
        textScaler: TextScaler.linear(scale),
        disableAnimations: true,
      ),
      child: Scaffold(
        body: SingleChildScrollView(
          child: SizedBox(
            width: 280,
            child: UiBlockHost(
              part: part,
              conversationId: 'c',
              messageId: 'm',
              onLiveStateChanged: onChange,
            ),
          ),
        ),
      ),
    ),
  );
}

const _states = '''
  <state name="index" type="number" initial="0" min="0" max="1" step="1"/>
  <state name="pick" type="number" initial="-1"/>
  <computed name="answer" expr="at([0,1], index)"/>
''';

const _questions = '''
  <Text variant="heading" value={at(["题干甲","题干乙"],index)}/>
  <Progress value={index+1} max={2} showValue={false}/>
  <Grid columns={2}>
    <Button label="对" action="set" target="pick" value={1} variant={pick==1?"primary":"secondary"}/>
    <Button label="错" action="set" target="pick" value={0} variant={pick==0?"primary":"secondary"}/>
  </Grid>
  <If test={pick!=-1}>
    <Text value={pick==answer?"答对":"答错"}/>
    <Button label="下一题" action="set" target="index" value={(index+1)%2}/>
    <Button label="清除" action="set" target="pick" value={-1}/>
  </If>
''';

void main() {
  test('颜色未设置时使用主题默认值，显式透明仍可用', () {
    const qy = QiaoyueColors.light;
    expect(UiColorResolver.resolve('  ', qy), isNull);
    expect(UiColorResolver.resolve('none', qy), Colors.transparent);
    expect(UiColorResolver.resolve('transparent', qy), Colors.transparent);
  });

  for (final dark in [false, true]) {
    testWidgets('题干、进度、选中样式可见，旧版循环题换题时一次清除作答 dark=$dark', (tester) async {
      final qy = dark ? QiaoyueColors.dark : QiaoyueColors.light;
      final changes = <GeneratedUiStateRecord>[];
      await tester.pumpWidget(
        _quiz('$_states$_questions', dark: dark, onChange: changes.add),
      );
      await tester.pumpAndSettle();
      Color? color(String label) =>
          tester.widget<Text>(find.text(label)).style?.color;
      expect(color('题干甲'), qy.ink);
      final fill = find.descendant(
        of: find.byType(FractionallySizedBox),
        matching: find.byType(DecoratedBox),
      );
      expect(
        (tester.widget<DecoratedBox>(fill).decoration as BoxDecoration).color,
        qy.ink,
      );
      expect(color('错'), qy.ink);
      await tester.tap(find.text('错'));
      await tester.pumpAndSettle();
      expect(color('错'), qy.onInkBtn);
      expect(color('对'), qy.ink);
      expect(color('答对'), qy.ink);
      await tester.tap(find.text('下一题'));
      await tester.pumpAndSettle();
      expect(changes.map((r) => r.values), [
        {'index': 0, 'pick': 0},
        {'index': 1, 'pick': -1},
      ]);
      expect(color('题干乙'), qy.ink);
      expect(find.text('答错'), findsNothing);
      expect(find.text('下一题'), findsNothing);
      await tester.tap(find.text('对'));
      await tester.pumpAndSettle();
      expect(find.text('答对'), findsOneWidget);
      await tester.tap(find.text('下一题'));
      await tester.pumpAndSettle();
      expect(find.text('题干甲'), findsOneWidget);
      expect(find.text('下一题'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('普通翻页保留已有选择，批量赋值含未声明字段时不写入部分结果', (tester) async {
    final changes = <GeneratedUiStateRecord>[];
    await tester.pumpWidget(
      _quiz('''$_states
      <Button label="选择" action="set" target="pick" value={1}/>
      <If test={pick!=-1}>
        <Button label="翻页" action="set" target="index" value={(index+1)%2}/>
        <Button label="非法更新" action="set" value={{index:0,unknown:1}}/>
      </If>
      <Text value="{index}/{pick}"/>
    ''', onChange: changes.add),
    );
    for (final label in ['选择', '翻页', '非法更新']) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    expect(find.text('1/1'), findsOneWidget);
    expect(changes, hasLength(2));
    final controller = tester
        .widget<UiNodeRenderer>(find.byType(UiNodeRenderer).first)
        .controller;
    expect(controller.allDiagnostics.single.code, 'runtime_set_error');
  });

  testWidgets('一次 set 可用旧值交换多个字段，有 target 时保留对象值', (tester) async {
    final changes = <GeneratedUiStateRecord>[];
    await tester.pumpWidget(
      _quiz('''
      <state name="l" type="number" initial="1"/>
      <state name="r" type="number" initial="3"/>
      <state name="obj" type="object" initial="{}"/>
      <Button label="交换" action="set" value={{l:r,r:l}}/>
      <Action label="记录" kind="set" target="obj" value={{l:r,r:l}}/>
      <Text value="{l}/{r}"/>
    ''', onChange: changes.add),
    );
    await tester.tap(find.text('交换'));
    await tester.pumpAndSettle();
    expect(changes, hasLength(1));
    expect(find.text('3/1'), findsOneWidget);
    await tester.tap(find.text('记录'));
    await tester.pumpAndSettle();
    expect(changes.last.values['obj'], {'l': 1, 'r': 3});
    expect(find.text('3/1'), findsOneWidget);
  });

  testWidgets('静态公式和示例按钮保留 TeX 分组，动态预览继续响应', (tester) async {
    await tester.pumpWidget(
      _quiz(r'''
      <state name="formula" type="string" initial="x^{12}"/>
      <Button label="示例" action="set" target="formula" value="\frac{a_1^2}{\sqrt{b+1}}"/>
      <Math value={formula}/>
      <Math value="x^{12}"/>
      <Math tex="\sqrt[3]{x}"/>
      <Math expr="\frac{a_1^2}{\sqrt{b+1}}"/>
      <Math>\infty</Math>
    '''),
    );
    await tester.pumpAndSettle();
    Iterable<String> formulas() => tester
        .widgetList<ChatMarkdown>(find.byType(ChatMarkdown))
        .map((m) => m.text.replaceAll(r'$', '').trim());
    expect(find.byType(UiSubtreeErrorBox), findsNothing);
    expect(formulas(), [
      r'x^{12}',
      r'x^{12}',
      r'\sqrt[3]{x}',
      r'\frac{a_1^2}{\sqrt{b+1}}',
      r'\infty',
    ]);
    await tester.tap(find.text('示例'));
    await tester.pumpAndSettle();
    expect(formulas().first, r'\frac{a_1^2}{\sqrt{b+1}}');
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏大字可完整展示长公式选项和四位数进度', (tester) async {
    await tester.pumpWidget(
      _quiz(r'''
      <state name="choice" type="string" initial=""/>
      <Row justify="between">
        <Badge label="第 1234 / 9999 题"/>
        <Text value="判断题"/>
      </Row>
      <Progress value={1234} max={9999} label="答题进度" valueLabel="1234 / 9999"/>
      <Choice bind="choice" options={[{label:"多层分组 \\frac{a_1^2}{\\sqrt{b+1}}",value:"A"}]}/>
      <Text value={choice}/>
    ''', scale: 2),
    );
    await tester.pumpAndSettle();
    final badge = tester.widget<Text>(find.text('第 1234 / 9999 题'));
    expect(badge.maxLines, isNull);
    final option = find.textContaining('多层分组');
    expect(tester.getSize(option).width, lessThanOrEqualTo(226));
    await tester.tap(option);
    await tester.pumpAndSettle();
    expect(find.text('A'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
