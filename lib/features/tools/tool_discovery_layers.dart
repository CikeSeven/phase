import 'dart:convert';

import '../../data/models/conversation_mode.dart';
import '../../data/models/mcp_server_profile.dart';
import '../../data/models/tool_discovery_strategy.dart';
import '../../data/models/tool_source.dart';
import 'tool.dart';
import 'tool_catalog_search.dart';

/// 统一工具发现的四层分层模型（Phase 8 · §8.1）。
enum ToolDiscoveryTier {
  /// T1：当前模式高频核心，首轮直接原生下发。
  t1AlwaysOn,

  /// T2：当前运行状态明确需要，由宿主确定性自动晋升（零发现轮次）。
  t2ContextPromoted,

  /// T3：低频 / 重 Schema 内置工具或代理模式 MCP 工具，按需发现。
  t3Deferred,

  /// T4：本运行内已通过 `tool_search` 命中并激活的低频内置工具。
  t4SessionActivated,
}

/// 宿主确定性 T2 晋升信号（不发额外模型请求，纯运行时状态驱动）。
class ToolPromotionContext {
  const ToolPromotionContext({
    this.hasActiveOrPendingTasks = false,
    this.hasActiveBrowserSession = false,
    this.hasActiveVirtualDisplay = false,
    this.memoryManagementCue = false,
  });

  final bool hasActiveOrPendingTasks;
  final bool hasActiveBrowserSession;
  final bool hasActiveVirtualDisplay;
  final bool memoryManagementCue;
}

/// 内置工具分层划分结果。
class ToolLayerPartition {
  const ToolLayerPartition({
    required this.tiers,
    required this.exposedNames,
    required this.deferredNames,
    required this.allDeferredEligibleNames,
  });

  final Map<String, ToolDiscoveryTier> tiers;

  /// 当前轮应直接写入 `ChatRequest.tools` 的内置工具集合（T1 + T2 + T4）。
  final Set<String> exposedNames;

  /// 当前轮尚未激活、暂不写入 `ChatRequest.tools` 的低频内置工具（T3 \ T4）。
  final Set<String> deferredNames;

  /// 所有属于 T3 分层的已授权内置工具（含已激活 T4，以便上下文压缩后重新查阅完整定义）。
  final Set<String> allDeferredEligibleNames;
}

/// 混合发现工具分层常量与路由策略。
abstract final class ToolDiscoveryLayers {
  /// Chat 模式常驻高频核心（T1）。
  static const Set<String> t1ChatCore = {
    'web_search',
    r'$web_search',
    'web_fetch',
    'read_history',
    'read_memory',
    'write_memory',
    'search_history',
    'read_conversation',
    'read_ui_spec',
    'read_skill',
    'read_file',
    'video_metadata',
    'video_read',
    'ask_question',
    'tool_search',
    'mcp_search',
    'mcp_call',
  };

  /// Agent 模式在 Chat 核心基础上追加的高频核心（T1）。
  static const Set<String> t1AgentAdditionalCore = {
    'edit_file',
    'write_file',
    'list_files',
    'grep',
    'find',
    'shell',
    'system_info',
  };

  static const Set<String> t2TaskTools = {
    'task_list',
    'task_output',
    'task_stop',
  };

  static const Set<String> t2MemoryManageTools = {
    'update_memory',
    'delete_memory',
  };

  static const Set<String> t2VirtualDisplayTools = {
    'root_display',
    'shizuku_display',
    'capture_screen',
  };

  /// 工具总数 ≤ 此阈值时 `auto` 直接回退 `direct`，避免为省极少 Token 多走一轮发现。
  static const int autoDirectMaxTools = 12;

  /// 工具总数超过此阈值时 `auto` 自动启用 `hybrid`。
  static const int autoHybridMinTools = 16;

  /// 模型有效上下文窗口 ≤ 此值（且工具数 > 12）时 `auto` 自动启用 `hybrid`。
  static const int autoHybridWindowThresholdTokens = 128000;

  /// 工具全量 Schema 字节超过有效窗口估算字节占比阈值时触发 `hybrid`。
  static const double autoHybridSchemaRatio = 0.08;

  /// 根据模型窗口、工具总量与全量 Schema 体积占比解析有效工具发现策略（永不返回 `auto`）。
  static ToolDiscoveryStrategy resolveEffectiveStrategy({
    required ToolDiscoveryStrategy configured,
    int? contextWindowTokens,
    required int totalToolCount,
    required int totalSchemaBytes,
    required int activeMcpToolCount,
    int mcpProxyThreshold = mcpAutoProxyThreshold,
    bool weakDiscoveryCompat = false,
  }) {
    if (configured != ToolDiscoveryStrategy.auto) {
      return configured;
    }
    if (weakDiscoveryCompat || totalToolCount <= autoDirectMaxTools) {
      return ToolDiscoveryStrategy.direct;
    }
    final effectiveWindow = contextWindowTokens ?? 128000;
    final approxWindowBytes = effectiveWindow * 4;
    final exceedsSchemaBudget =
        approxWindowBytes > 0 &&
        totalSchemaBytes > (approxWindowBytes * autoHybridSchemaRatio);
    if (effectiveWindow <= autoHybridWindowThresholdTokens ||
        exceedsSchemaBudget ||
        totalToolCount > autoHybridMinTools) {
      return ToolDiscoveryStrategy.hybrid;
    }
    if (activeMcpToolCount > mcpProxyThreshold) {
      return ToolDiscoveryStrategy.mcpProxyOnly;
    }
    return ToolDiscoveryStrategy.direct;
  }

  /// 估算工具定义列表序列化后的总 UTF-8 字节数（不含额外协议包装）。
  static int estimateDefinitionsSchemaBytes(Iterable<ToolSnapshot> snapshots) {
    var total = 0;
    for (final snap in snapshots) {
      total += utf8
          .encode(
            jsonEncode({
              'name': snap.name,
              'description': snap.description,
              'inputSchema': snap.inputSchema,
            }),
          )
          .length;
    }
    return total;
  }

  /// 将已授权内置工具集合划分为 T1 / T2 / T3 / T4 四层。
  static ToolLayerPartition partitionBuiltIns({
    required Set<String> authorizedBuiltInNames,
    required ConversationMode conversationMode,
    required ToolDiscoveryStrategy effectiveStrategy,
    ToolPromotionContext promotion = const ToolPromotionContext(),
    Set<String> activatedDeferredTools = const {},
  }) {
    if (effectiveStrategy != ToolDiscoveryStrategy.hybrid) {
      return ToolLayerPartition(
        tiers: {
          for (final name in authorizedBuiltInNames)
            name: ToolDiscoveryTier.t1AlwaysOn,
        },
        exposedNames: Set<String>.unmodifiable(authorizedBuiltInNames),
        deferredNames: const {},
        allDeferredEligibleNames: const {},
      );
    }

    final t1 = conversationMode == ConversationMode.agent
        ? {...t1ChatCore, ...t1AgentAdditionalCore}
        : t1ChatCore;
    final t2 = <String>{
      if (promotion.hasActiveOrPendingTasks) ...t2TaskTools,
      if (promotion.hasActiveBrowserSession) 'browser',
      if (promotion.hasActiveVirtualDisplay) ...t2VirtualDisplayTools,
      if (promotion.memoryManagementCue) ...t2MemoryManageTools,
    };

    final tiers = <String, ToolDiscoveryTier>{};
    final exposed = <String>{};
    final deferred = <String>{};
    final allDeferredEligible = <String>{};

    for (final name in authorizedBuiltInNames) {
      if (t1.contains(name)) {
        tiers[name] = ToolDiscoveryTier.t1AlwaysOn;
        exposed.add(name);
      } else if (t2.contains(name)) {
        tiers[name] = ToolDiscoveryTier.t2ContextPromoted;
        exposed.add(name);
      } else {
        allDeferredEligible.add(name);
        if (activatedDeferredTools.contains(name)) {
          tiers[name] = ToolDiscoveryTier.t4SessionActivated;
          exposed.add(name);
        } else {
          tiers[name] = ToolDiscoveryTier.t3Deferred;
          deferred.add(name);
        }
      }
    }

    return ToolLayerPartition(
      tiers: Map<String, ToolDiscoveryTier>.unmodifiable(tiers),
      exposedNames: Set<String>.unmodifiable(exposed),
      deferredNames: Set<String>.unmodifiable(deferred),
      allDeferredEligibleNames: Set<String>.unmodifiable(allDeferredEligible),
    );
  }

  /// 内置工具所属能力域标识（供按域筛选与能力索引聚合）。
  static String domainForBuiltIn(String toolName) => switch (toolName) {
    'read_file' ||
    'write_file' ||
    'edit_file' ||
    'list_files' ||
    'grep' ||
    'find' ||
    'shell' ||
    'install_packages' ||
    'system_info' => 'workspace',
    'task_list' || 'task_output' || 'task_stop' => 'tasks',
    'browser' => 'browser',
    'list_apps' ||
    'open_app' ||
    'inspect_ui' ||
    'click_node' ||
    'scroll' ||
    'input_text' ||
    'capture_screen' ||
    'perform_gestures' ||
    'root_display' ||
    'shizuku_display' ||
    'android_shell' ||
    'wait_for_user' => 'device',
    'http_request' ||
    'web_search' ||
    r'$web_search' ||
    'web_fetch' => 'network',
    'generate_image' || 'generate_video' => 'media',
    'read_memory' ||
    'write_memory' ||
    'update_memory' ||
    'delete_memory' ||
    'read_history' ||
    'search_history' ||
    'read_conversation' => 'memory',
    'manage_mcp' ||
    'manage_skill' ||
    'read_skill' ||
    'delegate_task' ||
    'mcp_resource' ||
    'mcp_prompt' => 'extensions',
    _ => 'builtin',
  };

  static String domainLabel(String domain) => switch (domain) {
    'workspace' => '工作区文件与终端命令',
    'tasks' => '后台命令任务管理',
    'browser' => '内置网页浏览器',
    'device' => 'Android 设备与应用操控',
    'network' => 'HTTP 接口请求',
    'media' => '图片与视频生成',
    'memory' => '记忆维护（更新与删除）',
    'extensions' => 'Skill / MCP 扩展与子代理委派',
    'mcp' => '外部 MCP 工具',
    _ => '其他内置工具',
  };

  /// 为内置工具提供中英文检索关键词，使自然语言查询可高命中发现。
  static List<String> keywordsForBuiltIn(String toolName) => switch (toolName) {
    'browser' => const ['浏览器', '网页', '点击', '表单', '截图', 'web', 'page'],
    'http_request' => const ['http', 'api', '接口', '网络请求', 'curl', 'rest'],
    'manage_mcp' => const ['mcp', '服务', '扩展', '配置', '导入', 'server'],
    'manage_skill' => const ['skill', '技能', '安装', '创建', 'github'],
    'delegate_task' => const ['子代理', '委派', '并行', 'subagent', 'delegate'],
    'android_shell' => const [
      'android',
      'adb',
      '安卓',
      '手机命令',
      'root',
      'shizuku',
    ],
    'install_packages' => const ['安装包', 'apt', 'pip', 'npm', 'linux', '环境'],
    'wait_for_user' => const ['等待用户', '手动操作', '接管', '登录', '验证码'],
    'list_apps' => const ['应用列表', '已安装应用', 'app', 'package'],
    'open_app' => const ['打开应用', '启动app', 'launch'],
    'inspect_ui' => const [
      '界面控件',
      '节点树',
      '控件树',
      '屏幕控件',
      'android ui',
      'accessibility',
    ],
    'click_node' => const ['点击控件', '按钮', 'tap', 'click'],
    'scroll' => const ['滚动', '滑动页面', 'scroll'],
    'input_text' => const ['输入文字', '填写输入框', 'type'],
    'capture_screen' => const ['截图', '截屏', '屏幕画面', 'screenshot'],
    'perform_gestures' => const ['手势', '坐标点击', '滑动', '长按', 'gesture'],
    'root_display' => const ['root虚拟屏', '虚拟屏幕', '后台屏幕'],
    'shizuku_display' => const ['shizuku虚拟屏', '虚拟屏幕', '后台屏幕'],
    'generate_image' => const [
      '画图',
      '生图',
      '生成图片',
      '文生图',
      '图生图',
      '改图',
      '修图',
      '重绘',
      '插画',
      '海报',
      'image',
      'draw',
    ],
    'generate_video' => const [
      '生成视频',
      '视频创作',
      '图生视频',
      '首尾帧',
      '视频任务',
      '动画',
      'video',
    ],
    'read_file' => const [
      '读文件',
      '读取文件',
      '查看代码',
      '图片',
      '查看图片',
      '看图',
      '音频',
      '音乐',
      '视频',
      'file',
      'read',
      'image',
      'audio',
      'video',
    ],
    'write_file' => const ['写文件', '写入文件', '新建文件', 'file', 'write'],
    'edit_file' => const ['改文件', '修改文件', '编辑代码', '替换文本', 'patch', 'edit'],
    'list_files' => const ['目录', '列出文件', 'ls', 'tree'],
    'grep' => const ['搜索代码', '全文检索', '正则', 'grep'],
    'find' => const ['查找文件', '文件名搜索', 'glob', 'find'],
    'shell' => const ['终端', '终端命令', '命令行', '执行脚本', 'bash', 'command'],
    'system_info' => const ['时间', '时区', '系统信息', 'date', 'timezone'],
    'task_list' => const ['后台任务', '任务列表', 'jobs'],
    'task_output' => const ['任务输出', '日志', '等待任务'],
    'task_stop' => const ['停止任务', '中止命令', 'kill'],
    'update_memory' => const ['修改记忆', '更新记忆', '更正偏好', '长期记忆'],
    'delete_memory' => const ['删除记忆', '忘掉', '遗忘', '清除记忆', '长期记忆'],
    'mcp_resource' => const ['mcp资源', 'resource', 'uri'],
    'mcp_prompt' => const ['mcp提示词', 'prompt', '模板'],
    _ => const [],
  };

  /// 生成 2–4 行精简能力索引（仅列出当前真实可用的延迟内置域与活跃 MCP 服务，零空壳、零工具清单抄写）。
  static String? buildCompactCapabilityIndex({
    required Set<String> deferredBuiltInNames,
    required List<McpServerEntry> activeMcpEntries,
    required bool usesUnifiedToolSearch,
    required bool usesMcpProxy,
  }) {
    if (!usesUnifiedToolSearch && !usesMcpProxy) return null;

    final deferredDomains = <String>{
      for (final name in deferredBuiltInNames) domainForBuiltIn(name),
    };
    const domainOrder = [
      'workspace',
      'tasks',
      'browser',
      'device',
      'network',
      'media',
      'memory',
      'extensions',
      'builtin',
    ];
    final orderedDomainLabels = [
      for (final domain in domainOrder)
        if (deferredDomains.contains(domain)) domainLabel(domain),
    ];

    final mcpEntriesWithTools = [
      for (final entry in activeMcpEntries)
        if (entry.tools.isNotEmpty) entry,
    ]..sort((a, b) => a.profile.id.compareTo(b.profile.id));

    if (orderedDomainLabels.isEmpty &&
        (!usesMcpProxy || mcpEntriesWithTools.isEmpty)) {
      return null;
    }

    final lines = <String>[];
    if (usesUnifiedToolSearch) {
      lines.add('以下已授权能力按需加载，需要时先用 `tool_search` 检索（内置工具检索后将自动激活原生调用）：');
      if (orderedDomainLabels.isNotEmpty) {
        lines.add('- 内置能力域：${orderedDomainLabels.join('、')}。');
      }
      if (usesMcpProxy && mcpEntriesWithTools.isNotEmpty) {
        final serverDesc = mcpEntriesWithTools
            .map((e) => '${e.profile.name}（${e.tools.length} 项）')
            .join('、');
        lines.add('- 外部 MCP 服务：$serverDesc（检索后经 `mcp_call` 调用）。');
      }
    } else if (usesMcpProxy && mcpEntriesWithTools.isNotEmpty) {
      final serverDesc = mcpEntriesWithTools
          .map((e) => '${e.profile.name}（${e.tools.length} 项）')
          .join('、');
      lines.add(
        '已绑定外部 MCP 服务：$serverDesc（先用 `mcp_search` 检索参数，再经 `mcp_call` 调用）。',
      );
    }

    return lines.isEmpty ? null : lines.join('\n');
  }

  /// 将已授权内置工具转为统一目录条目。
  static ToolCatalogEntry builtInToCatalogEntry(
    Tool tool, {
    required bool isAlreadyActive,
  }) {
    final domain = domainForBuiltIn(tool.name);
    return ToolCatalogEntry(
      sourceKind: 'builtIn',
      sourceId: 'builtIn',
      sourceName: '内置工具',
      domain: domain,
      toolName: tool.name,
      description: tool.description,
      inputSchema: tool.inputSchema,
      definitionRevision: tool.source.definitionRevision,
      activationMode: isAlreadyActive ? 'already_active' : 'native',
      keywords: [...keywordsForBuiltIn(tool.name), domainLabel(domain)],
    );
  }
}
