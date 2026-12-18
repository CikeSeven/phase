/// 生成式 UI 安全与资源上限集中配置（对齐 Issue #43 §7 与设计稿规范 03）。
///
/// 所有解析器、校验器、表达式引擎、渲染器与状态感知预算均以此处为唯一来源。
abstract final class UiResourceLimits {
  /// 当前支持的最高声明式 UI 协议版本。
  static const int currentProtocolVersion = 1;

  /// 单个 `<phase-ui>` 块最大原始字节数（UTF-8）。
  static const int maxBlockBytes = 64 * 1024;

  /// 单块允许的最大 AST 节点数。
  static const int maxNodes = 250;

  /// 单块允许的最大组件树嵌套深度。
  static const int maxTreeDepth = 16;

  /// `Card` 子卡片最大嵌套层数（规范 02：Card 内最多再套一层子卡片）。
  static const int maxSubCardDepth = 1;

  /// `ForEach` / `DataTable` / 集合单次展开最大项数（超限截断并提示）。
  static const int maxCollectionItems = 200;

  /// 单个字符串属性或表达式计算结果最大字符数。
  static const int maxStringLength = 4000;

  /// 图表最大数据点数。
  static const int maxChartPoints = 200;

  /// 饼图最大扇区数（规范 02：<= 5 片，多出并入「其他」）。
  static const int maxPieSlices = 5;

  /// 通用矢量画布最大图元数量。
  static const int maxCanvasPrimitives = 150;

  /// 单个 UI 块最多声明的状态变量数。
  static const int maxStateEntries = 48;

  /// 单个 UI 块持久化状态 JSON 最大字节数。
  static const int maxStateBytes = 16 * 1024;

  /// 界面内工具动作持久化参数快照最大 UTF-8 字节数。
  static const int maxToolActionArgsBytes = 8 * 1024;

  /// 工具数据绑定原始输入最大 UTF-8 字节数（超限前即拦截或截断，避免主线程全量解析超大报文）。
  static const int maxToolDataInputBytes = 256 * 1024;

  /// 工具数据快照最大递归嵌套深度。
  static const int maxToolDataDepth = 8;

  /// 工具数据快照最大递归节点数。
  static const int maxToolDataNodes = 2000;

  /// 工具数据单层对象最大键数 / CSV 最大列数。
  static const int maxToolDataMapEntries = 64;

  /// 工具数据单条字符串最大字符数。
  static const int maxToolDataStringLength = 1024;

  /// 工具数据归一化后快照估算最大字节数。
  static const int maxToolDataSnapshotBytes = 64 * 1024;

  /// 受限表达式最大递归深度。
  static const int maxExprDepth = 32;

  /// 受限表达式单次求值最大步数（防死循环或指数爆炸；需容纳 180 点复杂曲线采样与 200 项集合变换）。
  static const int maxExprSteps = 20000;

  /// `samplePath` / `range` 一次最多生成的点数。
  static const int maxGeneratedSamples = 180;

  /// 状态感知快照注入的字符预算上限（按整块裁剪，不截断字段）。
  static const int maxPerceptionSnapshotChars = 1400;

  /// 局部状态持久化节流间隔（毫秒）。
  static const Duration statePersistThrottle = Duration(milliseconds: 350);

  /// 本地动画播放帧间隔下限（节流重绘频率）。
  static const Duration localPlayMinTick = Duration(milliseconds: 32);

  /// 允许 `OpenUrl` 打开的 URL 协议白名单。
  static const Set<String> allowedUrlSchemes = {'http', 'https'};

  /// 严禁生成式 UI 收集凭据的敏感输入类型黑名单。
  static const Set<String> forbiddenInputTypes = {
    'password',
    'secret',
    'passcode',
    'pin',
    'creditcard',
    'cvv',
  };
}
