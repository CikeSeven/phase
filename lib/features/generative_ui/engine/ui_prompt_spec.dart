import 'dart:convert';

import '../../../data/models/tool_policy.dart';
import '../../tools/tool.dart';
import 'ui_component_registry.dart';

/// 生成式 UI 常驻基础规范与按需高级规范工具（对齐 Issue #43 / #53 与 AGENTS.md §4）。
///
/// 策略：
/// - 启用生成式 UI 时，通过稳定前缀常驻注入精简基础规范（由 [UiComponentRegistry] 生成），
///   使计算器、参数调节器、表单、基础图表可在一次响应中直接输出，且兼容无工具模型；
/// - 矢量画布、扩展复合组件、工具数据绑定与界面内工具调用仍通过 `read_ui_spec` 按需获取。
abstract final class UiPromptSpec {
  static final String _corePromptWithTool = _buildCorePrompt(
    includeSpecToolHint: true,
  );
  static final String _corePromptWithoutTool = _buildCorePrompt(
    includeSpecToolHint: false,
  );

  /// 启用生成式 UI 且暴露 `read_ui_spec` 时的常驻基础规范（稳定前缀）。
  static String get corePrompt => _corePromptWithTool;

  /// 按当前轮是否具备 `read_ui_spec` 工具返回对应常驻基础规范。
  static String corePromptFor({required bool includeSpecToolHint}) =>
      includeSpecToolHint ? _corePromptWithTool : _corePromptWithoutTool;

  static const String coreExample = '''
<phase-ui version="1" id="loan" form="card" title="房贷试算">
  <state name="principal" type="number" initial="100" min="10" max="500" step="5" perceive="贷款本金" unit="万"/>
  <state name="years" type="number" initial="30" perceive="期限" unit="年"/>
  <computed name="monthly" label="月供" unit="元" perceive="月供" expr="pmt(0.036 / 12, years * 12, principal * 10000)"/>
  <Column gap="3">
    <Row gap="3">
      <Stat label="每月月供" value={formatNumber(monthly)} unit="元"/>
      <Stat label="总利息" value={formatNumber((monthly * years * 12 - principal * 10000) / 10000, 1)} unit="万"/>
    </Row>
    <Slider bind="principal" label="贷款本金" min={10} max={500} step={5} unit="万"/>
    <Segmented bind="years" label="贷款期限" options={[{label: "20年", value: 20}, {label: "30年", value: 30}]}/>
    <Row gap="2">
      <Button label="重置" variant="secondary" action="reset"/>
      <Button label="复制结果" variant="secondary" action="copy" value={`本金\${principal}万 \${years}年 月供\${formatNumber(monthly)}元`}/>
    </Row>
  </Column>
  <fallback>贷款 100 万、30 年、年化 3.6%，月供约 4,546 元。</fallback>
</phase-ui>''';

  static const String _canvasExample = '''
<Canvas viewBox="0 0 312 200" ariaLabel="单位圆与正弦波">
  <Circle cx={92} cy={100} r={72} stroke="ink2"/>
  <Line x1={92} y1={100} x2={92 + 72 * cos(rad(angle))} y2={100 - 72 * sin(rad(angle))} stroke="c2" dashed/>
  <Path d={samplePath(0, 360, 72, a => [188 + a / 360 * 116, 100 - 72 * sin(rad(a))])} stroke="c1"/>
  <CanvasText x={20} y={24} text="sin(θ)" color="ink2" fontSize={12}/>
</Canvas>''';

  static const String _compositeExample = '''
<Tabs defaultTab="plan">
  <Tab label="方案" value="plan">
    <Column gap="3">
      <DatePicker bind="startDate" label="出发日期"/>
      <Collapsible title="详细说明" summary="按需展开">
        <Tooltip label="说明" text="支持单日与区间选择" tip="轻量提示"/>
      </Collapsible>
    </Column>
  </Tab>
  <Tab label="对比" value="compare">
    <RadioGroup bind="tier" label="方案档位" options={[{label: "标准", value: "std", subtitle: "均衡"}, {label: "进阶", value: "pro", subtitle: "高配"}]}/>
  </Tab>
</Tabs>''';

  static const String _dataExample = '''
<phase-ui version="1" id="sales_view" form="card" title="销售数据">
  <data name="rows" source="tool:latest:query_sales" field="rows"/>
  <Column gap="3">
    <LineChart data={rows} labels={map(rows, r => r.month)} series={[{name: "收入", values: map(rows, r => r.revenue)}]} unit="万" showLegend/>
    <DataTable rows={rows} columns={[{key: "month", label: "月份"}, {key: "revenue", label: "收入"}]} sortable filterable pageSize={10}/>
  </Column>
  <fallback>展示已查询到的销售趋势与明细表。</fallback>
</phase-ui>''';

  static const String _actionsExample = '''
<Action kind="play" target="t" label="播放" pauseLabel="暂停" step={2} intervalMs={33}/>
<Action kind="step" target="t" label="单步" step={15}/>
<Action kind="set" target="t" value={0} label="归零"/>
<Action kind="toolCall" actionId="install" tool="install_packages" label="安装所选" args={{packages: selected}} footer/>''';

  static const String _toolCallExample =
      '<Action kind="toolCall" actionId="install" tool="install_packages" '
      'label="安装所选" args={{packages: selected}} footer/>';

  static String _buildCorePrompt({required bool includeSpecToolHint}) {
    final buf = StringBuffer()
      ..writeln(
        '支持 `<phase-ui version="1" id="..." form="inline|panel|card" title="...">...</phase-ui>` 输出原生交互界面（计算器、参数调节、对比切换、交互图表、表单）；纯问答或简短静态表用文字。',
      )
      ..writeln('语法：')
      ..writeln(
        '- form：inline(无框)|panel(有框无头)|card(含标题栏)；修订同 id 递增 revision+baseRevision；块末附 `<fallback>简明结论</fallback>`。',
      )
      ..writeln(
        '- 状态：`<state name type="number|string|boolean|list|object" initial min max step options perceive unit required/>`；`<computed name label unit perceive expr/>`。',
      )
      ..writeln(
        '- 表达式：双引号支持 `{expr}` 插值，Math 公式和绑定的预设值按原文读取，动态值用 `{expr}`（算术/比较/三元/`??`/数组/对象/箭头/反引号模板）；`options` 支持 `"a,b"`/`["a","b"]`/`[{label,value}]`。',
      )
      ..writeln(
        '- 函数：abs/min/max/clamp/round/floor/ceil/sqrt/pow/sin/cos/tan/rad/deg/isFinite；pmt(r,nper,pv)/fv(r,nper,pmt,pv)/fixed(x,d)/formatNumber(x,d=0)/percent(x,d=1)/str/rgb/hex/hsl；range/sum/avg/count/filter/map/sortBy/take/join/at。',
      )
      ..writeln(
        '- 图表与表：BarChart/LineChart 传 `labels={[...]}`+`series={[{name,values:[...]}]}`（或 `data={rows}`+`series={[{key,label}]}`），多分类或长标签优先 `horizontal`；PieChart 传 `data={[{label,value}]}`；Table 传 `rows`+`columns={[{key,label}]}`。',
      )
      ..writeln(
        '- 语义：tone 取 neutral|secondary|success|warning|error|accent；Text.variant 取 title|heading|body|caption|stat|mono；Button.variant 取 primary|secondary|text|danger。',
      )
      ..writeln('基础组件（公共属性 key/id/ariaLabel/visible/grow）：');

    final coreSpecs = [
      ...UiComponentRegistry.byTier(UiComponentTier.structural),
      ...UiComponentRegistry.byTier(UiComponentTier.core),
    ];
    final byCategory = <String, List<UiComponentSpec>>{};
    for (final spec in coreSpecs) {
      byCategory.putIfAbsent(spec.category, () => []).add(spec);
    }
    const categoryOrder = ['结构', '布局', '内容', '交互', '数据'];
    for (final cat in categoryOrder) {
      final list = byCategory[cat];
      if (list == null || list.isEmpty) continue;
      final compact = list.map(_compactSpecSignature).join('、');
      buf.writeln('- $cat：$compact');
    }

    buf
      ..writeln(
        '动作：Button(action)/Action(kind) 支持 set(target,value)|reset|play(target,step,intervalMs,pauseLabel)|pause|step(target,step)|copy(value)|openUrl(url)|submit|followup(prompt)。多字段同时赋值用 `action="set" value={{q:q+1,a:-1}}`（切题时清空选择）。',
      )
      ..writeln('示例：')
      ..write(coreExample);

    if (includeSpecToolHint) {
      buf
        ..writeln()
        ..write(
          '进阶按需读 `read_ui_spec(topic)`：基础计算/表单/图表直接生成；仅需矢量画布(canvas)、扩展复合组件(composite：Tabs/Accordion/DatePicker/Heatmap/Image 等)、工具数据绑定(data)或界面工具动作(actions)时调用并复用。',
        );
    }
    return buf.toString();
  }

  static String _compactSpecSignature(UiComponentSpec spec) {
    final attrs = spec.effectivePromptAttrs;
    if (attrs.isEmpty) return spec.name;
    return '${spec.name}(${attrs.join(',')})';
  }

  static List<Map<String, Object?>> _componentEntries(
    Iterable<UiComponentSpec> specs,
  ) => [
    for (final s in specs)
      {'name': s.name, 'attrs': s.effectivePromptAttrs, 'summary': s.summary},
  ];

  static Map<String, Object?> specPayload(String topic) {
    final normalized = topic.trim().toLowerCase();
    return switch (normalized) {
      'canvas' || 'math' || 'draw' => {
        'topic': 'canvas',
        'components': _componentEntries(
          UiComponentRegistry.byTier(UiComponentTier.canvas),
        ),
        'coordinates':
            '左上角为 (0,0)，按 viewBox="0 0 W H" 等比适配；支持嵌套 If/Else 与 ForEach。',
        'helpers': [
          'samplePath(minX, maxX, steps, x => [px, py])',
          'polyline(list, item => [px, py])',
          'arcPath(cx, cy, r, startDeg, endDeg)',
        ],
        'colors':
            '支持语义令牌 ink/ink2/outline/dashed/code/c1..c5 与内容色 #RRGGBB/rgb/hsl',
        'example': _canvasExample,
      },
      'composite' || 'extended' => {
        'topic': 'composite',
        'components': _componentEntries(
          UiComponentRegistry.byTier(UiComponentTier.composite),
        ),
        'example': _compositeExample,
      },
      'data' || 'binding' || 'table' => {
        'topic': 'data',
        'declaration': '<data name="rows" source="tool:<toolCallId>" field="rows"/> 或 source="tool:latest:<toolName>" 或 source="artifact:<id>"',
        'chartFormats': {
          'BarChart/LineChart': 'labels={[...]} + series={[{name, values: [...], color?}]}，或 data={rows} + series={[{key, label?, color?}]}',
          'PieChart': 'data={[{label, value}]}（可自定义 labelKey/valueKey）',
          'Heatmap': 'values={[[...]]}，可选 rows={[...]} / cols={[...]} / color',
        },
        'components': _componentEntries([
          UiComponentRegistry.lookup('DataTable')!,
          UiComponentRegistry.lookup('BarChart')!,
          UiComponentRegistry.lookup('LineChart')!,
          UiComponentRegistry.lookup('PieChart')!,
          UiComponentRegistry.lookup('Heatmap')!,
        ]),
        'tableAttrs': UiComponentRegistry.lookup('DataTable')!
            .effectivePromptAttrs,
        'chartAttrs': UiComponentRegistry.lookup('LineChart')!
            .effectivePromptAttrs,
        'example': _dataExample,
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
        'components': _componentEntries([
          UiComponentRegistry.lookup('Button')!,
          UiComponentRegistry.lookup('Action')!,
        ]),
        'example': _actionsExample,
        'toolCallExample': _toolCallExample,
        'versioning':
            '跨轮次修订已有界面：保持相同 id，设置 revision="2" baseRevision="1"，兼容 state 自动迁移。',
      },
      'core' => {
        'topic': 'core',
        'components': _componentEntries([
          ...UiComponentRegistry.byTier(UiComponentTier.structural),
          ...UiComponentRegistry.byTier(UiComponentTier.core),
        ]),
        'tones': [
          'neutral',
          'secondary',
          'success',
          'warning',
          'error',
          'accent',
        ],
        'helpers': [
          'abs/min/max/clamp/round/floor/ceil/sqrt/pow/sin/cos/tan/rad/deg/isFinite',
          'pmt/fv/fixed(x,d)/formatNumber(x,d=0)/percent(x,d=1)/str/rgb/hex/hsl',
          'range/sum/avg/count/filter/map/sortBy/take/join/at',
        ],
        'example': coreExample,
      },
      _ => {
        'topic': 'all',
        'topics': ['canvas', 'composite', 'data', 'actions', 'core'],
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
          'range/sum/avg/count/filter/map/sortBy/take/join/at',
        ],
        'versioning': 'form: inline(无框) | panel(有框无脚) | card(完整头与动作脚)；跨轮次修订递增 revision 并附 baseRevision。',
        'example': coreExample,
      },
    };
  }
}

/// 按需读取生成式 UI 高级规范与协议目录的内置只读工具（Issue #43 / #53）。
class ReadUiSpecTool extends Tool {
  const ReadUiSpecTool();

  static const String toolName = 'read_ui_spec';

  @override
  String get name => toolName;

  @override
  String get description =>
      '按需读取生成式 UI 高级规范（canvas 矢量画布、composite 扩展组件、data 工具数据绑定、actions 工具动作）或完整目录；'
      '基础计算器、调节器与表单规范已常驻，无需调用；已读取主题直接复用。';

  @override
  String? get promptSnippet => '按需读取生成式 UI 高级规范（画布/扩展组件/数据绑定/工具动作）';

  @override
  Set<String> get requiredCapabilities => const {};

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {
      'topic': {
        'type': 'string',
        'enum': ['canvas', 'composite', 'data', 'actions', 'core', 'all'],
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
      'core' => '查看基础组件规范',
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
