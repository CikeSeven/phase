import 'dart:convert';

import '../../../data/models/tool_policy.dart';
import '../../tools/tool.dart';
import 'ui_component_registry.dart';

/// 生成式 UI 精简模型说明与按需扩展规范工具（对齐 Issue #43 §6 与 AGENTS.md §4）。
///
/// 系统说明保持客观极简，完整组件目录、语法示例、表达式函数、矢量画布、
/// 工具数据绑定与界面内工具调用规范统一通过 `read_ui_spec` 按需获取。
abstract final class UiPromptSpec {
  static const String corePrompt =
      '支持 `<phase-ui version="1" id="..." form="inline|panel|card" title="...">` 生成交互界面（计算器、表单、图表、矢量图）；纯问答用文字。写界面前可调 `read_ui_spec` 查语法与组件。';

  static const String _coreSyntaxExample = '''
<phase-ui version="1" id="loan" form="card" title="标题">
  <state name="x" type="number" initial="10" min="0" max="100" perceive="参数名" unit="元"/>
  <computed name="y" label="结果" unit="元" perceive="结果" expr="x * 12"/>
  <Column gap="3">
    <Stat label="结果" value={formatNumber(y)} unit="元"/>
    <Slider bind="x" label="参数名" min={0} max={100} step={1} unit="元"/>
    <Button label="复制" variant="secondary" action="copy" value={str(y)}/>
  </Column>
  <fallback>简明纯文本结论</fallback>
</phase-ui>''';

  static Map<String, Object?> specPayload(String topic) {
    final normalized = topic.trim().toLowerCase();
    return switch (normalized) {
      'canvas' || 'math' || 'draw' => {
        'topic': 'canvas',
        'components': [
          for (final s in UiComponentRegistry.byTier(UiComponentTier.canvas))
            {
              'name': s.name,
              'attrs': s.allowedAttrs.toList(),
              'summary': s.summary,
            },
        ],
        'helpers': [
          'samplePath(minX, maxX, steps, x => [px, py])',
          'polyline(list, item => [px, py])',
          'arcPath(cx, cy, r, startDeg, endDeg)',
        ],
        'colors':
            '支持语义令牌 ink/ink2/outline/dashed/code/c1..c5 与内容色 #RRGGBB/rgb/hsl',
        'example':
            '<Canvas viewBox="0 0 312 200" ariaLabel="单位圆">\n'
            '  <Circle cx={92} cy={100} r={72} stroke="ink2"/>\n'
            '  <Path d={samplePath(0, 360, 72, a => [188 + a/360*116, 100 - 72*sin(rad(a))])} stroke="c1"/>\n'
            '</Canvas>',
      },
      'composite' || 'extended' => {
        'topic': 'composite',
        'components': [
          for (final s in UiComponentRegistry.byTier(UiComponentTier.composite))
            {
              'name': s.name,
              'attrs': s.allowedAttrs.toList(),
              'summary': s.summary,
            },
        ],
      },
      'data' || 'binding' || 'table' => {
        'topic': 'data',
        'declaration': '<data name="rows" source="tool:<toolCallId>" field="rows"/> 或 source="tool:latest:<toolName>"',
        'tableAttrs': UiComponentRegistry.lookup('DataTable')!.allowedAttrs
            .toList(),
        'chartAttrs': UiComponentRegistry.lookup('LineChart')!.allowedAttrs
            .toList(),
      },
      'actions' || 'tool' || 'toolcall' => {
        'topic': 'actions',
        'kinds': [
          'set',
          'reset',
          'play',
          'pause',
          'step',
          'copy',
          'openUrl',
          'submit',
          'followup',
          'toolCall',
        ],
        'example':
            '<Action kind="play" target="t" label="播放" pauseLabel="暂停" step={2} intervalMs={33}/>\n'
            '<Action kind="step" target="t" label="单步" step={15}/>\n'
            '<Action kind="set" target="t" value={0} label="归零"/>\n'
            '<Action kind="toolCall" actionId="install" tool="install_packages" '
            'label="安装所选" args={{packages: selected}} footer/>',
        'toolCallExample':
            '<Action kind="toolCall" actionId="install" tool="install_packages" '
            'label="安装所选" args={{packages: selected}} footer/>',
        'versioning':
            '跨轮次修订已有界面：保持相同 id，设置 revision="2" baseRevision="1"，兼容 state 自动迁移。',
      },
      _ => {
        'topic': 'all',
        'topics': ['composite', 'canvas', 'data', 'actions'],
        'coreComponents': [
          for (final s in UiComponentRegistry.byTier(UiComponentTier.core))
            s.name,
        ],
        'compositeComponents': [
          for (final s in UiComponentRegistry.byTier(UiComponentTier.composite))
            s.name,
        ],
        'canvasPrimitives': [
          for (final s in UiComponentRegistry.byTier(UiComponentTier.canvas))
            s.name,
        ],
        'helpers': [
          'abs/min/max/clamp/round/floor/ceil/sqrt/pow/sin/cos/tan/rad/deg/isFinite',
          'pmt/fv/fixed(x,d)/formatNumber(x,d=0)/percent(x,d=1)/str/rgb/hex/hsl',
          'sum/avg/count/filter/map/sortBy/take/join',
        ],
        'versioning': 'form: inline(无框) | panel(有框无脚) | card(完整头与动作脚)；跨轮次修订递增 revision 并附 baseRevision。',
        'example': _coreSyntaxExample,
      },
    };
  }
}

/// 按需读取生成式 UI 扩展组件与协议规范的内置只读工具（Issue #43 §6）。
class ReadUiSpecTool extends Tool {
  const ReadUiSpecTool();

  static const String toolName = 'read_ui_spec';

  @override
  String get name => toolName;

  @override
  String get description => '读取生成式 UI 组件、画布、数据绑定与动作规范';

  @override
  String? get promptSnippet => '按需读取生成式 UI 规范';

  @override
  Set<String> get requiredCapabilities => const {};

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {
      'topic': {
        'type': 'string',
        'enum': ['all', 'composite', 'canvas', 'data', 'actions'],
        'description': '规范主题',
      },
      'description': toolDescriptionSchemaProperty,
    },
    'additionalProperties': false,
  };

  @override
  ToolPolicy get defaultPolicy => ToolPolicy.allow;

  @override
  String describeAction(Map<String, dynamic> arguments) {
    final topic = arguments['topic']?.toString() ?? 'all';
    return switch (topic) {
      'canvas' => '查看矢量画布规范',
      'composite' => '查看扩展组件规范',
      'data' => '查看数据绑定规范',
      'actions' => '查看交互动作规范',
      _ => '查看生成式 UI 规范',
    };
  }

  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    cancellation.throwIfCancelled();
    final topic = arguments['topic']?.toString() ?? 'all';
    final payload = UiPromptSpec.specPayload(topic);
    return ToolOutcome.success(jsonEncode(payload));
  }
}
