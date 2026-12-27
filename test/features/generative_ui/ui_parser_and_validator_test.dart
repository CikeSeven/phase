import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/features/chat/context/context_budget_governance.dart';
import 'package:phase/features/generative_ui/engine/ui_component_registry.dart';
import 'package:phase/features/generative_ui/engine/ui_parser.dart';
import 'package:phase/features/generative_ui/engine/ui_prompt_spec.dart';
import 'package:phase/features/generative_ui/engine/ui_validator.dart';
import 'package:phase/features/generative_ui/models/ui_document.dart';
import 'package:phase/features/generative_ui/models/ui_node.dart';

void main() {
  const sampleCard = '''
前导说明文字。

<phase-ui version="1" id="loan" form="card" title="房贷试算">
  <state name="principal" type="number" initial="100" min="10" max="500" perceive="本金" unit="万"/>
  <computed name="monthly" label="月供" unit="元" perceive="月供" expr="pmt(0.036 / 12, 360, principal * 10000)"/>
  <Column gap="3">
    <Stat label="月供" value={formatNumber(monthly)} unit="元"/>
    <Slider bind="principal" label="贷款本金" min={10} max={500} step={5} unit="万"/>
  </Column>
  <fallback>本金 100 万，30 年等额本息月供约 4,546 元。</fallback>
</phase-ui>

收尾总结。''';

  group('UiParser 流式分片与 Markdown 免疫', () {
    test('完整响应按顺序切分为 TextPart、GeneratedUiPart 与 TextPart', () {
      final parts = UiParser.splitContentParts(
        sampleCard,
        basePartId: 'p1',
        isStreaming: false,
      );
      expect(parts.length, 3);
      expect(parts[0], isA<TextPart>());
      expect(parts[1], isA<GeneratedUiPart>());
      expect(parts[2], isA<TextPart>());

      final ui = parts[1] as GeneratedUiPart;
      expect(ui.uiId, 'loan');
      expect(ui.title, '房贷试算');
      expect(ui.form, 'card');
      expect(ui.status, GeneratedUiStatus.ready);
      expect(ui.summary, contains('4,546'));
    });

    test('公式保留矩阵换行与分组，普通赋值仍可插值，非法动态表达式仍隔离', () {
      const xml = r'''
<phase-ui id="matrix">
  <state name="source" type="string" initial="\begin{matrix}a\\b\end{matrix}"/>
  <state name="name" type="string" initial=""/>
  <Action kind="set" target="source" value="\begin{matrix}c\\d\end{matrix}"/>
  <Button action="set" target="name" value="第 {i+1} 题"/>
  <Math tex={source}/>
  <Math value="\begin{matrix}e\\f\end{matrix}"/>
  <Math value={unknown(1)}/>
</phase-ui>''';
      final doc = UiValidator().validate(UiParser.parseDocument(xml));
      expect(doc.states.first.initial, r'\begin{matrix}a\\b\end{matrix}');
      expect(
        doc.children.first.literalString('value'),
        r'\begin{matrix}c\\d\end{matrix}',
      );
      expect(doc.children[1].attr('value'), isA<UiTemplateValue>());
      expect(
        doc.children[3].literalString('value'),
        r'\begin{matrix}e\\f\end{matrix}',
      );
      expect(doc.children.last.nodeError, isNotNull);
      expect(doc.diagnostics.single.code, 'invalid_expr');
    });

    test('逐字符流式切分时，未闭合前缀不会泄露到正文且最终结构一致', () {
      final openIdx = sampleCard.indexOf('<phase-ui');
      // 模拟正好切在 `<phase` 中间
      final midPrefix = sampleCard.substring(0, openIdx + 6);
      final midParts = UiParser.splitContentParts(
        midPrefix,
        basePartId: 'p1',
        isStreaming: true,
      );
      expect(midParts.length, 1);
      final midText = (midParts.first as TextPart).text;
      expect(midText.contains('<phase'), isFalse);

      // 模拟切在标签内部尚未闭合
      final partialBlock = sampleCard.substring(0, openIdx + 140);
      final streamingParts = UiParser.splitContentParts(
        partialBlock,
        basePartId: 'p1',
        isStreaming: true,
      );
      expect(streamingParts.whereType<GeneratedUiPart>(), hasLength(1));
      final streamingUi = streamingParts.whereType<GeneratedUiPart>().first;
      expect(streamingUi.status, GeneratedUiStatus.streaming);

      // 中途取消/中断转为对应降级态
      final cancelledParts = UiParser.splitContentParts(
        partialBlock,
        basePartId: 'p1',
        isStreaming: false,
        incompleteStatus: GeneratedUiStatus.cancelled,
      );
      final cancelledUi = cancelledParts.whereType<GeneratedUiPart>().first;
      expect(cancelledUi.status, GeneratedUiStatus.cancelled);
    });

    test('围栏代码块与行内反引号内的 <phase-ui> 严禁被解析为 UI 块', () {
      const md = '''
下面展示语法示例：

```xml
<phase-ui version="1" id="demo" form="card" title="示例">
  <Text value="不应解析"/>
</phase-ui>
```

行内代码 `<phase-ui version="1" id="inline"><Text value="x"/></phase-ui>` 同样保持原文。
''';
      final parts = UiParser.splitContentParts(
        md,
        basePartId: 'code',
        isStreaming: false,
      );
      expect(parts.whereType<GeneratedUiPart>(), isEmpty);
      expect(parts.whereType<TextPart>(), hasLength(1));
    });
  });

  group('UiParser + UiValidator 校验与安全边界', () {
    test('不支持的协议版本触发整块降级并保留 fallback 摘要', () {
      const futureDoc = '''
<phase-ui version="99" id="future" form="card" title="未来版本">
  <Text value="新能力"/>
  <fallback>这是纯文本摘要。</fallback>
</phase-ui>''';
      final parts = UiParser.splitContentParts(
        futureDoc,
        basePartId: 'v99',
        isStreaming: false,
      );
      final uiPart = parts.whereType<GeneratedUiPart>().single;
      expect(uiPart.status, GeneratedUiStatus.unsupportedVersion);

      final parsed = UiParser.parseDocument(futureDoc);
      expect(parsed.unsupportedVersion, isTrue);
      expect(parsed.fallback, '这是纯文本摘要。');
    });

    test('未知属性宽容丢弃并记入诊断，整块仍可正常渲染', () {
      const unknownAttr = '''
<phase-ui version="1" id="tolerant" form="card" title="宽容属性">
  <Column gap="2">
    <Text value="正常文本" bogusAttr="123"/>
  </Column>
</phase-ui>''';
      final validated = UiValidator().validate(
        UiParser.parseDocument(unknownAttr),
      );
      expect(validated.hasFatalError, isFalse);
      expect(validated.children, hasLength(1));
      expect(
        validated.diagnostics.any(
          (d) => d.severity == UiDiagnosticSeverity.warning,
        ),
        isTrue,
      );
    });

    test('禁止密码输入框与危险 URL scheme（javascript: / file:）', () {
      const unsafeDoc = '''
<phase-ui version="1" id="unsafe" form="card" title="安全检查">
  <state name="secret" type="string" initial=""/>
  <Column gap="2">
    <Input bind="secret" label="密码" type="password"/>
    <Link label="危险链接" url="javascript:alert(1)"/>
    <Link label="本地文件" url="file:///etc/passwd"/>
  </Column>
</phase-ui>''';
      final validated = UiValidator().validate(
        UiParser.parseDocument(unsafeDoc),
      );
      expect(validated.hasFatalError, isFalse);
      final col = validated.children.single;
      expect(col.children, hasLength(3));
      // 三个违规子节点均被局部标记为错误子树，不影响外层卡片渲染
      for (final child in col.children) {
        expect(child.nodeError, isNotNull);
      }
    });

    test('属性容错配对中文弯引号，不截断含空格属性且保留普通引号内的中文弯引号文本', () {
      const curlyDoc = '''
<phase-ui version=“1” id=“spirograph” form=“card” title=“万花尺 · 动态轨迹”>
  <state name=“rr” type=“number” initial=“22” min=“8” max=“40” step=“1” unit=“px” perceive=“小轮半径”/>
  <computed name=“ratio” label=“内外圈比” expr=“round((48 - rr) / rr * 100) / 100”/>
  <Column gap=“3”>
    <Canvas viewBox=“0 0 320 320” width={320} height={320} ariaLabel=“万花尺曲线画布”>
      <Circle cx={160} cy={160} r={60} stroke=“outline” dashed/>
    </Canvas>
    <Text value="保留“中文引号”原文"/>
    <Button label=“复制参数” variant=“secondary” action=“copy” value={“r=” + str(rr)}/>
  </Column>
  <fallback>万花尺动态曲线</fallback>
</phase-ui>''';
      final validated = UiValidator().validate(
        UiParser.parseDocument(curlyDoc),
      );
      expect(validated.hasFatalError, isFalse);
      expect(validated.id, 'spirograph');
      expect(validated.title, '万花尺 · 动态轨迹');
      expect(validated.diagnostics, isEmpty);
      expect(validated.states.single.name, 'rr');
      expect(validated.states.single.type, UiStateType.number);
      expect(validated.states.single.initial, 22.0);
      expect(validated.states.single.min, 8.0);
      expect(validated.states.single.max, 40.0);
      expect(validated.computeds.single.name, 'ratio');
      expect(
        validated.computeds.single.expr,
        'round((48 - rr) / rr * 100) / 100',
      );
      final col = validated.children.single;
      expect(col.children[0].literalString('viewBox'), '0 0 320 320');
      expect(col.children[1].literalString('value'), '保留“中文引号”原文');
      expect(col.children[2].nodeError, isNull);
    });

    test('标签属性表达式包含反引号模板与 > 符号时不被截断并通过校验', () {
      const tplDoc = r'''
<phase-ui version="1" id="tpl" form="card" title="模板测试">
  <state name="a1" type="number" initial="120"/>
  <Column gap="2">
    <Action kind="copy" label="复制" value={`角度=${a1 > 90 ? "大" : "小"} (${a1}°)`} footer/>
  </Column>
</phase-ui>''';
      final validated = UiValidator().validate(UiParser.parseDocument(tplDoc));
      expect(validated.hasFatalError, isFalse);
      expect(validated.diagnostics, isEmpty);
      expect(validated.children.single.children.single.nodeError, isNull);
    });

    test('常驻基础规范与 read_ui_spec 全主题示例均出自注册表、Token 控预算且零诊断通过', () {
      // 1. 统一规范来源：每个组件的 primaryAttrs 必须严格属于 allowedAttrs
      for (final spec in UiComponentRegistry.allSpecs) {
        for (final attr in spec.primaryAttrs) {
          expect(
            spec.allowedAttrs.contains(attr),
            isTrue,
            reason: '${spec.name}.primaryAttrs 包含未登记属性 $attr',
          );
        }
      }

      // 2. 常驻基础规范 Token 落在 Issue #53 设定的 800–1500 预算区间内
      final promptWithTool = UiPromptSpec.corePromptFor(
        includeSpecToolHint: true,
      );
      final promptNoTool = UiPromptSpec.corePromptFor(
        includeSpecToolHint: false,
      );
      final tokensWithTool = ContextBudgetGovernance.estimateTextTokens(
        promptWithTool,
      );
      final tokensNoTool = ContextBudgetGovernance.estimateTextTokens(
        promptNoTool,
      );
      expect(tokensWithTool, inInclusiveRange(800, 1500));
      expect(tokensNoTool, inInclusiveRange(700, 1500));
      expect(promptWithTool, contains('read_ui_spec'));
      expect(promptNoTool, isNot(contains('read_ui_spec')));
      expect(promptNoTool, contains('Slider('));
      expect(promptNoTool, contains('Segmented('));
      expect(promptNoTool, contains('<phase-ui'));
      expect(promptNoTool, contains('labels='));
      expect(promptNoTool, contains('horizontal'));

      // 3. 常驻示例与 read_ui_spec 全部主题示例均零错误、零未知属性警告
      final validator = UiValidator();
      for (final topic in const [
        'all',
        'core',
        'canvas',
        'composite',
        'data',
        'actions',
      ]) {
        final payload = UiPromptSpec.specPayload(topic);
        final example = payload['example']! as String;
        final wrapped = example.trimLeft().startsWith('<phase-ui')
            ? example
            : '<phase-ui version="1" id="spec_$topic" form="card" title="示例">'
                  '<state name="angle" type="number" initial="30" min="0" max="360"/>'
                  '<state name="t" type="number" initial="0" min="0" max="360"/>'
                  '<state name="selected" type="list" initial="a"/>'
                  '<state name="startDate" type="string" initial="2026-12-19"/>'
                  '<state name="tier" type="string" initial="std"/>'
                  '<Column gap="2">$example</Column></phase-ui>';
        final doc = validator.validate(UiParser.parseDocument(wrapped));
        expect(doc.hasFatalError, isFalse, reason: 'topic=$topic');
        expect(doc.diagnostics, isEmpty, reason: 'topic=$topic');
      }
    });

    test('未闭合流式块解析 allowIncomplete: true 保留已完成子节点', () {
      const partial = '''
<phase-ui version="1" id="stream" form="panel" title="流式构树">
  <Column gap="2">
    <Text value="已完成段落"/>
    <Stat label="进度"''';
      final doc = UiParser.parseDocument(partial, allowIncomplete: true);
      expect(doc.hasFatalError, isFalse);
      expect(doc.isComplete, isFalse);
      expect(doc.title, '流式构树');
      expect(doc.children, isNotEmpty);
    });
  });
}
