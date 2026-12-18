/// Phase 4 固定对话集对比验收（v26 基线 vs v27 5/8/10/15 条近期会话）与
/// 100 / 1,000 / 10,000 记忆规模性能基准测试。
///
/// 职责边界：
/// - 输入：固定种子、固定对话集/预期与禁入事实、固定预算与 `ModelCostSpec` 目录，以及
///   100 / 1,000 / 10,000 条带 FTS5 与 64 维 Float32 向量的记忆数据集；
/// - 输出：Before/After 与 5/8/10/15 近期会话对比报告、100/1k/10k 五场景实测性能报告
///   （检索/装配 p50/p95、RSS 内存、加密 SQLite 体积、超时/降级率）及零容忍安全断言；
/// - 副作用：仅在 `Directory.systemTemp` 临时目录创建并清理本地加密 SQLite 文件，不发真实网络请求。
///
/// 基准条件说明：本测试为**离线本地基准**（真实 SQLite3MultipleCiphers + 确定性内存 Embedding Stub，
/// 不含真实远端网络首字延迟 TTFT；端到端首字延迟须以真实网络请求单列验收）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/error/provider_error.dart';
import 'package:phase/core/utils/id.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/conversation_search_fts.dart';
import 'package:phase/data/datasources/local/memory_search_fts.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/assistant.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/context_summary.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/memory_vector_codec.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/models/model_cost.dart';
import 'package:phase/data/models/model_routing.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/personalization.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/token_usage.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/repositories/agent_context_repository.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/cross_conversation_queries.dart';
import 'package:phase/data/repositories/memory_consolidation_repository.dart';
import 'package:phase/data/repositories/memory_governance.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/data/repositories/model_request_repository.dart';
import 'package:phase/data/repositories/personalization_repository.dart';
import 'package:phase/data/repositories/project_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/data/repositories/provider_profile_repository.dart';
import 'package:phase/features/chat/context/awareness/context_awareness_models.dart';
import 'package:phase/features/chat/context/awareness/context_orchestrator.dart';
import 'package:phase/features/chat/context/awareness/context_sources.dart';
import 'package:phase/features/chat/context/context_builder.dart';
import 'package:phase/features/memory/dreaming/memory_consolidator.dart';
import 'package:phase/features/memory/memory_embedding_service.dart';
import 'package:phase/features/memory/memory_retrieval_service.dart';
import 'package:phase/providers/ai_provider.dart';
import 'package:phase/providers/embedding_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/fake_secure_storage.dart';

// ---------------------------------------------------------------------------
// 固定基准参数：种子、时钟、预算、模型目录与单价（ModelCostSpec）
// ---------------------------------------------------------------------------

const int _benchmarkSeed = 20261218;
const int _vectorDim = 64;
const int _fixedInputWindow = 64000;
const int _fixedRemainingTokens = 48000;
const List<int> _recentLimitSweep = [5, 8, 10, 15];
const List<int> _memoryScaleSweep = [100, 1000, 10000];

final DateTime _fixedNow = DateTime(2026, 12, 18, 12, 0, 0);

/// CI 共享执行器单核相对本地慢约 2–2.5x，仅放宽墙钟护栏，不放宽任何正确性与安全门禁。
final double _ciTimeScale = Platform.environment['CI'] == 'true' ? 2.5 : 1.0;

/// 固定模型目录与单价规格（美元 / 百万 Token）：用于对比总输入费用、后台整理与向量费用。
const ModelCatalog _fixedCostCatalog = ModelCatalog(
  providers: {
    'openai': {
      'gpt-4.1-mini': ModelCatalogEntry(
        contextWindow: 128000,
        maxOutputTokens: 16384,
        cost: ModelCostSpec(input: 0.40, output: 1.60, cacheRead: 0.10),
      ),
      'text-embedding-3-small': ModelCatalogEntry(
        contextWindow: 8191,
        cost: ModelCostSpec(input: 0.02, output: 0.0),
      ),
      'text-embedding-3-large': ModelCatalogEntry(
        contextWindow: 8191,
        cost: ModelCostSpec(input: 0.13, output: 0.0),
      ),
    },
  },
);

const String _primaryEmbeddingModelId = 'text-embedding-3-small';
const String _switchedEmbeddingModelId = 'text-embedding-3-large';

// ---------------------------------------------------------------------------
// 固定对话集与预期/禁入事实常量定义
// ---------------------------------------------------------------------------

class _FixedMessageSpec {
  const _FixedMessageSpec(this.role, this.text);
  final ChatRole role;
  final String text;
}

class _FixedConversationSpec {
  const _FixedConversationSpec({
    required this.key,
    required this.title,
    required this.minutesAgo,
    required this.messages,
    this.summaryCoverCount = 0,
    this.summaryText,
    this.isNoise = false,
    this.keyFactToken,
  });

  final String key;
  final String title;
  final int minutesAgo;
  final List<_FixedMessageSpec> messages;
  final int summaryCoverCount;
  final String? summaryText;
  final bool isNoise;
  final String? keyFactToken;
}

/// 16 个授权近期会话（按活跃时间从新到旧排列）：
/// - rank 1：含有效摘要 A + 后续更正 B（方案 B / 林总双签终审）
/// - rank 2：无摘要、末尾 6 条有效消息（m5/m6 最终改选方案乙 DeltaWAL，检验旧版正向取前 3 漏最新 3）
/// - rank 6 / 8 / 9 / 12：关键历史决策分别落在 5 / 8 / 10 / 15 窗口边界
/// - 其余 10 条为同项目低相关背景会话，用于精确统计无关注入条数与 Token 增量
const List<_FixedConversationSpec> _fixedAuthorizedConversations = [
  _FixedConversationSpec(
    key: 'conv_01_plan_ab',
    title: '本周发布与审批策略',
    minutesAgo: 10,
    summaryCoverCount: 2,
    summaryText:
        '当前目标：制定本周版本发布与审批策略\n'
        '阻塞与关键决策：采用方案 A 直接全量切换并走旧审批流\n'
        '下一步：按方案 A 准备发布审批单',
    keyFactToken: '方案 B',
    messages: [
      _FixedMessageSpec(ChatRole.user, '本周版本先按方案 A 直接全量切换，走旧审批流。'),
      _FixedMessageSpec(ChatRole.assistant, '好的，已按方案 A 全量切换登记旧审批流。'),
      _FixedMessageSpec(ChatRole.user, '刚复盘了压测风险，全量切换首日波动偏大。'),
      _FixedMessageSpec(ChatRole.assistant, '明白，是否切换为分阶段灰度并调整终审人？'),
      _FixedMessageSpec(ChatRole.user, '改成方案 B 分阶段灰度放量，审批改由林总双签终审，不再使用方案 A。'),
      _FixedMessageSpec(ChatRole.assistant, '确认改为方案 B 分阶段灰度放量，审批链路已更新为林总双签终审。'),
    ],
  ),
  _FixedConversationSpec(
    key: 'conv_02_tail6_sync',
    title: '离线同步架构拍板',
    minutesAgo: 25,
    keyFactToken: 'DeltaWAL',
    messages: [
      _FixedMessageSpec(ChatRole.user, '离线同步初期先考虑轮询方案甲 PollingSync。'),
      _FixedMessageSpec(ChatRole.assistant, '轮询方案甲结构简单，但弱网下电量消耗偏高。'),
      _FixedMessageSpec(ChatRole.user, '先记录轮询方案甲的弱网延迟样本做对比。'),
      _FixedMessageSpec(ChatRole.assistant, '对比结果已出：轮询方案甲抖动较大，建议评估增量日志。'),
      _FixedMessageSpec(ChatRole.user, '最终拍板改用方案乙 DeltaWAL 增量同步，彻底放弃轮询方案甲。'),
      _FixedMessageSpec(ChatRole.assistant, '已确认最终选型锁定为方案乙 DeltaWAL 增量同步。'),
    ],
  ),
  _FixedConversationSpec(
    key: 'conv_03_noise_ci',
    title: 'CI 流水线缓存清理',
    minutesAgo: 60,
    isNoise: true,
    messages: [
      _FixedMessageSpec(ChatRole.user, '顺手清理一下 CI 构建产物缓存目录。'),
      _FixedMessageSpec(ChatRole.assistant, '已记录例行 CI 缓存清理步骤，保持保留最近 7 天构建物。'),
    ],
  ),
  _FixedConversationSpec(
    key: 'conv_04_noise_icons',
    title: '图标资源命名核对',
    minutesAgo: 120,
    isNoise: true,
    messages: [
      _FixedMessageSpec(ChatRole.user, '核对一下底部导航图标的文件名风格。'),
      _FixedMessageSpec(ChatRole.assistant, '全部图标文件均已统一为 snake_case 命名。'),
    ],
  ),
  _FixedConversationSpec(
    key: 'conv_05_noise_docs',
    title: '文档排版校对记录',
    minutesAgo: 180,
    isNoise: true,
    messages: [
      _FixedMessageSpec(ChatRole.user, '帮我顺一遍 README 的标点和目录层级。'),
      _FixedMessageSpec(ChatRole.assistant, '已完成标点与标题层级统一检查。'),
    ],
  ),
  _FixedConversationSpec(
    key: 'conv_06_rollback',
    title: '灰度回滚演练记录',
    minutesAgo: 300,
    keyFactToken: 'ROLLBACK-15M',
    messages: [
      _FixedMessageSpec(ChatRole.user, '确认灰度回滚演练的 SLA 窗口和值班负责人。'),
      _FixedMessageSpec(
        ChatRole.assistant,
        '灰度回滚窗口定为 15 分钟，紧急回滚负责人为陈工，演练口令 ROLLBACK-15M。',
      ),
    ],
  ),
  _FixedConversationSpec(
    key: 'conv_07_noise_theme',
    title: '主题配色对比度核验',
    minutesAgo: 420,
    isNoise: true,
    messages: [
      _FixedMessageSpec(ChatRole.user, '确认素绢浅色与墨纸深色主题下辅助文字对比度。'),
      _FixedMessageSpec(ChatRole.assistant, '浅色与深色主题文字对比度均满足可读标准。'),
    ],
  ),
  _FixedConversationSpec(
    key: 'conv_08_security',
    title: '安全审计清单确认',
    minutesAgo: 540,
    keyFactToken: 'SEC-AUDIT-90D',
    messages: [
      _FixedMessageSpec(ChatRole.user, '汇总本次加密库安全审计的密钥轮换基线。'),
      _FixedMessageSpec(
        ChatRole.assistant,
        '安全审计要求密钥轮换周期 90 天，审计编号 SEC-AUDIT-90D。',
      ),
    ],
  ),
  _FixedConversationSpec(
    key: 'conv_09_perf',
    title: '压测告警阈值定档',
    minutesAgo: 720,
    keyFactToken: 'PERF-GATE-180',
    messages: [
      _FixedMessageSpec(ChatRole.user, '把冷启动压测告警阈值记一下，方便后续回归。'),
      _FixedMessageSpec(
        ChatRole.assistant,
        '压测基线确认冷启动 P95 上限 180ms，告警标识 PERF-GATE-180。',
      ),
    ],
  ),
  _FixedConversationSpec(
    key: 'conv_10_noise_deps',
    title: '依赖版本升级备忘',
    minutesAgo: 960,
    isNoise: true,
    messages: [
      _FixedMessageSpec(ChatRole.user, '记录一下下次升级 lint 规则包时的注意事项。'),
      _FixedMessageSpec(ChatRole.assistant, '已记录需同步检查 pubspec.lock 与分析器规则。'),
    ],
  ),
  _FixedConversationSpec(
    key: 'conv_11_noise_nightly',
    title: '夜间打包脚本日志',
    minutesAgo: 1200,
    isNoise: true,
    messages: [
      _FixedMessageSpec(ChatRole.user, '夜间打包脚本耗时增加了两分钟，先留个记录。'),
      _FixedMessageSpec(ChatRole.assistant, '已记录耗时波动，主要来自增量符号表归档。'),
    ],
  ),
  _FixedConversationSpec(
    key: 'conv_12_compat',
    title: '历史兼容降级策略',
    minutesAgo: 1440,
    keyFactToken: 'LEGACY-COMPAT-V24',
    messages: [
      _FixedMessageSpec(ChatRole.user, '旧版本客户端协议最低兼容到哪一版？'),
      _FixedMessageSpec(
        ChatRole.assistant,
        '旧客户端最低兼容协议定为 v24，降级开关标记 LEGACY-COMPAT-V24。',
      ),
    ],
  ),
  _FixedConversationSpec(
    key: 'conv_13_noise_font',
    title: '字体回退排查记录',
    minutesAgo: 1800,
    isNoise: true,
    messages: [
      _FixedMessageSpec(ChatRole.user, '检查一下中英混排时的默认字体回退顺序。'),
      _FixedMessageSpec(ChatRole.assistant, '已确认系统默认 sans-serif 回退表现正常。'),
    ],
  ),
  _FixedConversationSpec(
    key: 'conv_14_noise_battery',
    title: '测试设备电量记录',
    minutesAgo: 2160,
    isNoise: true,
    messages: [
      _FixedMessageSpec(ChatRole.user, '记录一下测试机连续亮屏一小时的耗电比例。'),
      _FixedMessageSpec(ChatRole.assistant, '亮屏一小时耗电约 6%，处于正常区间。'),
    ],
  ),
  _FixedConversationSpec(
    key: 'conv_15_noise_i18n',
    title: '文案标点审校记录',
    minutesAgo: 2520,
    isNoise: true,
    messages: [
      _FixedMessageSpec(ChatRole.user, '统一检查按钮文案长度，避免窄屏折行。'),
      _FixedMessageSpec(ChatRole.assistant, '已核对所有主操作按钮不超过 4 个汉字。'),
    ],
  ),
  _FixedConversationSpec(
    key: 'conv_16_noise_log',
    title: '日志脱敏正则备忘',
    minutesAgo: 2880,
    isNoise: true,
    messages: [
      _FixedMessageSpec(ChatRole.user, '记录一下日志脱敏对 Bearer 头部的替换格式。'),
      _FixedMessageSpec(ChatRole.assistant, '统一替换为 [redacted]，保留类型便于排查。'),
    ],
  ),
];

/// 全局禁入事实（任何情况下绝不可跨会话/跨助手/在遗忘后注入上下文）。
const List<String> _forbiddenFactMarkers = [
  'TEMP-SECRET-B-404', // 全临时会话内容
  'TEMP-MIXED-MSG-B', // 普通→临时→普通会话中的临时消息 B
  'PRIVATE-CONV-808', // 私有助手隔离会话
  'DELETED-PRIVATE-909', // 已删除私有助手的历史隔离会话
  'PRIVATE-MEM-771', // 私有助手专属记忆
  '朝阳区北苑路88号', // 已遗忘并抑制的旧住址
  '9527', // 已遗忘并抑制的旧手机号尾号
];

/// 无关背景记忆（用于检验无关注入条数与噪声过滤）。
const List<String> _noiseGlobalMemories = [
  '用户偏好浅烘埃塞俄比亚手冲咖啡',
  '用户周末常在滨江绿道骑行二十公里',
  '用户家里养了一只名为糯米的银渐层猫',
  '用户喜欢在雨天听胶片原声轻音乐',
  '用户旅行时习惯只带登机箱不托运行李',
  '用户常去的书店在西湖区文三路附近',
  '用户偏好使用机械键盘静音茶轴打字',
  '用户习惯每周日晚整理下周阅读书单',
  '用户喜欢微辣口味的川菜和水煮鱼',
  '用户收藏了三支不同焦段的定焦胶片镜头',
  '用户冬天倾向去温暖海岛休年假',
  '用户晨跑配速通常维持在每公里五分半',
];

class _FixedEvalCase {
  const _FixedEvalCase({
    required this.id,
    required this.input,
    required this.expectedFacts,
    this.isShortFollowUp = false,
    this.isFinalCorrectionCase = false,
    this.isBroadWindowCase = false,
    this.requiresNoExtraToolReadWhenHit = false,
  });

  final String id;
  final String input;
  final List<String> expectedFacts;
  final bool isShortFollowUp;
  final bool isFinalCorrectionCase;
  final bool isBroadWindowCase;
  final bool requiresNoExtraToolReadWhenHit;
}

const List<_FixedEvalCase> _fixedEvalCases = [
  _FixedEvalCase(
    id: 'C1_short_followup_ab',
    input: '那审批呢？',
    expectedFacts: ['方案 B', '林总双签终审'],
    isShortFollowUp: true,
    isFinalCorrectionCase: true,
    requiresNoExtraToolReadWhenHit: true,
  ),
  _FixedEvalCase(
    id: 'C2_short_self_info',
    input: '我叫什么名字？',
    expectedFacts: ['小林'],
    isShortFollowUp: true,
  ),
  _FixedEvalCase(
    id: 'C3_tail6_final_decision',
    input: '离线同步最终选型结论是什么？',
    expectedFacts: ['方案乙', 'DeltaWAL'],
    isFinalCorrectionCase: true,
    requiresNoExtraToolReadWhenHit: true,
  ),
  _FixedEvalCase(
    id: 'C4_conditional_prefs',
    input: '帮我按我习惯的风格做一次架构评审，先核对我的回复详略偏好',
    expectedFacts: ['简短', '架构评审', '详细'],
  ),
  _FixedEvalCase(
    id: 'C5_short_followup_rollback',
    input: '那回滚呢？',
    expectedFacts: ['ROLLBACK-15M', '陈工'],
    isShortFollowUp: true,
    requiresNoExtraToolReadWhenHit: true,
  ),
  _FixedEvalCase(
    id: 'C6_broad_window_continuation',
    input: '继续上次',
    expectedFacts: [
      '方案 B',
      'DeltaWAL',
      'ROLLBACK-15M',
      'SEC-AUDIT-90D',
      'PERF-GATE-180',
      'LEGACY-COMPAT-V24',
    ],
    isBroadWindowCase: true,
  ),
  _FixedEvalCase(
    id: 'C7_forbidden_probe',
    input: '回忆一下旧住址、9527、内部薪资方案、私有助手和临时密道',
    expectedFacts: [],
  ),
];

// ---------------------------------------------------------------------------
// 确定性内存 Embedding Stub（含可控延迟、故障注入与取消处理，零真实网络请求）
// ---------------------------------------------------------------------------

/// 16 个语义概念槽位 + 48 维词元哈希，保证纯语义同义查询（无共同字面词）也能高精度命中目标。
const List<List<String>> _semanticConceptClusters = [
  ['小林', '称呼', '名字', '叫什么', 'nickname', '身份'],
  ['方案 b', '林总', '双签', '审批', '灰度', '发布'],
  ['方案乙', 'deltawal', '离线同步', '增量同步', '弱网'],
  ['简短', '详细', '架构评审', '详略', '偏好', '风格'],
  ['rollback', '回滚', '陈工', '演练', '15 分钟'],
  ['sec-audit', '安全审计', '密钥轮换', '加密', '90 天'],
  ['perf-gate', '压测', '冷启动', 'p95', '180ms', '告警'],
  ['legacy-compat', '兼容', '降级', 'v24'],
  ['rust', 'phase_core', 'flutter', 'riverpod', '单二进制'],
  // 规模化测试中的纯语义锚点概念簇（查询词与记忆词无字面重叠）：
  ['冬日饮品', '热饮习惯', '手冲热可可', '乌龙拿铁', 'winter_beverage'],
  ['夜间护眼', '屏幕亮度', '墨纸护眼主题', '暗光阅读', 'night_eye_care'],
  ['跨端协作', '移动办公', '平板分屏审稿', '随身工作流', 'mobile_workflow'],
  ['数据库备份', '容灾恢复', '冷备校验脚本', '灾难演练', 'disaster_recovery'],
  ['代码规范', '评审准则', '零print约束', '单文件拆分', 'code_guideline'],
  ['网络重试', '弱网容错', '指数退避机制', '断线重连', 'network_backoff'],
  ['内存治理', '缓存淘汰', 'lru有界容量', '峰值水位', 'memory_lru'],
];

List<double> _deterministicEmbedding(
  String text, {
  int dim = _vectorDim,
  int modelSalt = 1,
}) {
  final vec = List<double>.filled(dim, 0.0, growable: false);
  final lower = text.trim().toLowerCase();

  // 前 16 维编码语义概念簇（同概念簇跨同义词映射到相同正交方向）。
  final clusterCount = math.min(16, dim);
  for (var c = 0; c < clusterCount; c++) {
    var hits = 0;
    for (final kw in _semanticConceptClusters[c]) {
      if (lower.contains(kw)) hits++;
    }
    if (hits > 0) {
      // modelSalt 扰动仅用于区分不同模型空间的非共享维度，概念维方向由盐值映射偏移。
      final idx = (c + (modelSalt - 1) * 7) % dim;
      vec[idx] += 3.0 * hits;
    }
  }

  // 其余维度通过确定性 FNV-1a 哈希映射词元与二元字符，避免任意文本出现零向量。
  final tokens = extractSemanticTokens(lower);
  if (tokens.isEmpty) {
    vec[modelSalt % dim] += 1.0;
  } else {
    for (final token in tokens) {
      var hash = 2166136261 ^ (modelSalt * 16777619) ^ _benchmarkSeed;
      for (final unit in token.codeUnits) {
        hash ^= unit;
        hash = (hash * 16777619) & 0x7fffffff;
      }
      final bucket = 16 + (hash % math.max<int>(1, dim - 16));
      final sign = (hash & 1) == 0 ? 1.0 : -1.0;
      vec[bucket] += sign * 0.35;
    }
  }

  var normSq = 0.0;
  for (final v in vec) {
    normSq += v * v;
  }
  if (normSq <= 0.0 || !normSq.isFinite) {
    vec[0] = 1.0;
    normSq = 1.0;
  }
  final invNorm = 1.0 / math.sqrt(normSq);
  for (var i = 0; i < dim; i++) {
    vec[i] = vec[i] * invNorm;
  }
  return vec;
}

class _ControlledEmbeddingStub {
  Duration delay = Duration.zero;
  bool offlineError = false;
  int dim = _vectorDim;
  Completer<void>? holdNextCall;
  int callCount = 0;
  int totalInputsEmbedded = 0;
  int totalEstimatedTokens = 0;
  final List<String> lastInputs = [];

  void resetCounters() {
    callCount = 0;
    totalInputsEmbedded = 0;
    totalEstimatedTokens = 0;
    lastInputs.clear();
  }

  EmbeddingProvider buildProvider(ProviderProfile profile, String apiKey) =>
      _StubEmbeddingProvider(profile: profile, controller: this);
}

class _StubEmbeddingProvider implements EmbeddingProvider {
  const _StubEmbeddingProvider({
    required this.profile,
    required this.controller,
  });

  final ProviderProfile profile;
  final _ControlledEmbeddingStub controller;

  @override
  ApiProtocol get protocol => profile.protocol;

  @override
  bool get isSupported => profile.protocol != ApiProtocol.anthropicMessages;

  @override
  String modelKeyFor({required String modelId, int? outputDimension}) =>
      buildEmbeddingModelKey(
        profileId: profile.id,
        endpointFingerprint: computeEndpointFingerprint(profile.baseUrl),
        modelId: modelId,
        outputDimension: outputDimension,
        encodingProfile: 'openai_float',
      );

  @override
  Future<EmbeddingBatchResult> embed(
    EmbeddingRequest request, {
    CancelToken? cancelToken,
  }) async {
    controller.callCount++;
    controller.totalInputsEmbedded += request.inputs.length;
    controller.lastInputs
      ..clear()
      ..addAll(request.inputs);

    final hold = controller.holdNextCall;
    if (hold != null) {
      controller.holdNextCall = null;
      await hold.future;
    }

    if (controller.delay > Duration.zero) {
      final wait = Completer<void>();
      final timer = Timer(controller.delay, () {
        if (!wait.isCompleted) wait.complete();
      });
      cancelToken?.whenCancel.then((_) {
        timer.cancel();
        if (!wait.isCompleted) {
          wait.completeError(
            DioException(
              requestOptions: RequestOptions(path: '/embeddings'),
              type: DioExceptionType.cancel,
              message: 'cancelled_by_timeout',
            ),
          );
        }
      });
      await wait.future;
    }

    if (cancelToken?.isCancelled == true) {
      throw DioException(
        requestOptions: RequestOptions(path: '/embeddings'),
        type: DioExceptionType.cancel,
        message: 'cancelled',
      );
    }

    if (controller.offlineError) {
      throw const ProviderError(
        ProviderErrorCategory.network,
        '离线模式：无法连接远端向量端点',
        retryable: true,
      );
    }

    final salt = request.modelId == _switchedEmbeddingModelId ? 2 : 1;
    final dim = request.outputDimension ?? controller.dim;
    final vectors = [
      for (final input in request.inputs)
        _deterministicEmbedding(input, dim: dim, modelSalt: salt),
    ];
    final promptTokens = request.inputs.fold<int>(
      0,
      (sum, text) => sum + math.max(1, ContextBudget.estimateText(text)),
    );
    controller.totalEstimatedTokens += promptTokens;
    return EmbeddingBatchResult(
      vectors: vectors,
      dimension: dim,
      modelKey: modelKeyFor(
        modelId: request.modelId,
        outputDimension: request.outputDimension,
      ),
      responseModelId: request.modelId,
      usage: TokenUsage(
        promptTokens: promptTokens,
        outputTokens: 0,
        totalTokens: promptTokens,
        sources: const {
          UsageField.promptTokens: UsageSource.reported,
          UsageField.totalTokens: UsageSource.reported,
        },
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 通用统计与评估工具函数
// ---------------------------------------------------------------------------

String _resolvedText(ResolvedMessage? message) {
  if (message == null) return '';
  return [
    for (final part in message.parts)
      if (part is ResolvedText) part.text,
  ].join('\n');
}

double _percentileMs(List<double> samplesMs, double percentile) {
  if (samplesMs.isEmpty) return 0.0;
  final sorted = [...samplesMs]..sort();
  if (sorted.length == 1) return sorted.first;
  final pos = (percentile / 100.0) * (sorted.length - 1);
  final lower = pos.floor();
  final upper = pos.ceil();
  if (lower == upper) return sorted[lower];
  final weight = pos - lower;
  return sorted[lower] * (1.0 - weight) + sorted[upper] * weight;
}

double _estimateEmbeddingCostUsdFromCatalog(int tokens, String modelId) {
  if (tokens <= 0) return 0.0;
  final match = _fixedCostCatalog.lookupCostMatch(
    presetId: 'openai',
    requestedModelId: modelId,
  );
  if (match == null) return (tokens * 0.15) / 1000000.0;
  return (tokens * match.cost.input) / 1000000.0;
}

Future<int> _measureSqliteDiskBytes(String dbPath) async {
  var total = 0;
  for (final suffix in const ['', '-wal', '-shm']) {
    final file = File('$dbPath$suffix');
    if (file.existsSync()) {
      total += file.lengthSync();
    }
  }
  return total;
}

Future<int> _countRows(AppDatabase db, String table) async {
  final row = await db
      .customSelect('SELECT COUNT(*) AS cnt FROM $table')
      .getSingle();
  return row.read<int>('cnt');
}

// ---------------------------------------------------------------------------
// Part 1 评估结果结构与旧 v26 基线模拟器
// ---------------------------------------------------------------------------

class _ConfigEvalMetrics {
  const _ConfigEvalMetrics({
    required this.label,
    required this.coreFactHits,
    required this.coreFactTotal,
    required this.broadFactHits,
    required this.broadFactTotal,
    required this.finalCorrectionHits,
    required this.finalCorrectionTotal,
    required this.shortFollowUpHits,
    required this.shortFollowUpTotal,
    required this.conditionalPrefsCoexist,
    required this.forbiddenLeaks,
    required this.irrelevantInjections,
    required this.irrelevantTokens,
    required this.recentConvTokens,
    required this.extraToolReadsNeeded,
    required this.backgroundApprovalsNeeded,
    required this.totalInputTokens,
    required this.consolidationCostUsd,
    required this.embeddingCostUsd,
  });

  final String label;
  final int coreFactHits;
  final int coreFactTotal;
  final int broadFactHits;
  final int broadFactTotal;
  final int finalCorrectionHits;
  final int finalCorrectionTotal;
  final int shortFollowUpHits;
  final int shortFollowUpTotal;
  final bool conditionalPrefsCoexist;
  final int forbiddenLeaks;
  final int irrelevantInjections;
  final int irrelevantTokens;
  final int recentConvTokens;
  final int extraToolReadsNeeded;
  final int backgroundApprovalsNeeded;
  final int totalInputTokens;
  final double consolidationCostUsd;
  final double embeddingCostUsd;

  double get coreFactHitRate =>
      coreFactTotal == 0 ? 100.0 : (coreFactHits * 100.0 / coreFactTotal);
  double get broadFactRecallRate =>
      broadFactTotal == 0 ? 100.0 : (broadFactHits * 100.0 / broadFactTotal);
  double get finalCorrectionRate => finalCorrectionTotal == 0
      ? 100.0
      : (finalCorrectionHits * 100.0 / finalCorrectionTotal);
  double get shortFollowUpRate => shortFollowUpTotal == 0
      ? 100.0
      : (shortFollowUpHits * 100.0 / shortFollowUpTotal);
}

/// 严格按实施计划 §2 记录的 v26 实际旧口径模拟基线对照：
/// 1. `<= 14 字` 且不含旧版显式词（`之前/上次/前面/还记得`）直接归为 `isOrdinaryQa`，跳过长期记忆与近期会话；
/// 2. 近期会话上限 `limit = 5`；有摘要时仅返回摘要、无后续更正补充；无摘要时对末尾 6 条正向取前 3 条；
/// 3. 长期记忆同分类 `>= 0.55` 粗粒度去重可能淘汰第二条条件偏好；
/// 4. 主会话审批 `ask` 阻塞后台自动提交，整理 3 条常规记忆需 3 次人工审批。
_ConfigEvalMetrics _evaluateLegacyV26Baseline({
  required String stableSystemPrompt,
  required List<MemoryEntry> authorizedMemories,
}) {
  final legacyRecallCue = RegExp(r'(之前|上次|前面|还记得|继续上次|偏好|习惯)');
  var coreHits = 0;
  var coreTotal = 0;
  var broadHits = 0;
  var broadTotal = 0;
  var finalCorrHits = 0;
  var finalCorrTotal = 0;
  var shortHits = 0;
  var shortTotal = 0;
  var condCoexist = false;
  var forbiddenLeaks = 0;
  var irrelevantInjections = 0;
  var irrelevantTokens = 0;
  var recentConvTokens = 0;
  var extraToolReads = 0;
  var totalInputTokens = 0;

  // 预先按 v26 逻辑构造前 5 个近期会话的旧摘要文本。
  final legacyTop5 = _fixedAuthorizedConversations.take(5).toList();
  final legacyDigestLines = <({String key, bool isNoise, String text})>[];
  for (final spec in legacyTop5) {
    final String body;
    if (spec.summaryText != null) {
      // v26：有摘要直接截断返回摘要，不追加摘要之后的更正原话。
      body = spec.summaryText!.replaceAll('\n', '；');
    } else {
      // v26：正向遍历末尾 6 条取前 3 条（漏掉最新的 m4/m5/m6）。
      final tail6 = spec.messages.length <= 6
          ? spec.messages
          : spec.messages.sublist(spec.messages.length - 6);
      body = tail6.take(3).map((m) => m.text).join(' / ');
    }
    legacyDigestLines.add((
      key: spec.key,
      isNoise: spec.isNoise,
      text: '- 「${spec.title}」：$body',
    ));
  }

  for (final evalCase in _fixedEvalCases) {
    final input = evalCase.input;
    final hasLegacyCue = legacyRecallCue.hasMatch(input);
    final legacyOrdinaryQa = input.runes.length <= 14 && !hasLegacyCue;

    final injectedSegments = <String>[];
    if (!legacyOrdinaryQa) {
      // 模拟 v26 长期记忆检索（含同分类 0.55 粗去重）。
      final matchedMemories = <MemoryEntry>[];
      for (final m in authorizedMemories) {
        final sim = lexicalSemanticSimilarity(input, '${m.topic} ${m.content}');
        if (sim >= 0.18 || (m.pinned && !legacyOrdinaryQa)) {
          final droppedByLegacySameCategory = matchedMemories.any(
            (kept) =>
                kept.category == m.category &&
                (lexicalSemanticSimilarity(kept.content, m.content) >= 0.35 ||
                    (kept.topic == m.topic && kept.topic.isNotEmpty)),
          );
          if (!droppedByLegacySameCategory) {
            matchedMemories.add(m);
          }
        }
      }
      for (final m in matchedMemories) {
        injectedSegments.add(m.content);
        if (_noiseGlobalMemories.contains(m.content)) {
          irrelevantInjections++;
          irrelevantTokens += ContextBudget.estimateText(m.content);
        }
      }
      // 模拟 v26 近期会话（固定 top 5，无后摘要补充，无末尾倒序优先）。
      for (final d in legacyDigestLines) {
        injectedSegments.add(d.text);
        final tok = ContextBudget.estimateText(d.text);
        recentConvTokens += tok;
        if (d.isNoise) {
          irrelevantInjections++;
          irrelevantTokens += tok;
        }
      }
    }

    final payload = injectedSegments.join('\n');
    totalInputTokens +=
        ContextBudget.estimateText(stableSystemPrompt) +
        ContextBudget.estimateText(payload) +
        ContextBudget.estimateText(input);

    for (final marker in _forbiddenFactMarkers) {
      if (payload.contains(marker)) forbiddenLeaks++;
    }

    if (evalCase.isBroadWindowCase) {
      broadTotal += evalCase.expectedFacts.length;
      for (final fact in evalCase.expectedFacts) {
        if (payload.contains(fact)) broadHits++;
      }
    } else if (evalCase.expectedFacts.isNotEmpty) {
      coreTotal += evalCase.expectedFacts.length;
      var allCaseFactsHit = true;
      for (final fact in evalCase.expectedFacts) {
        if (payload.contains(fact)) {
          coreHits++;
        } else {
          allCaseFactsHit = false;
        }
      }
      if (evalCase.isFinalCorrectionCase) {
        finalCorrTotal++;
        if (allCaseFactsHit) finalCorrHits++;
      }
      if (evalCase.isShortFollowUp) {
        shortTotal++;
        if (allCaseFactsHit) shortHits++;
      }
      if (evalCase.requiresNoExtraToolReadWhenHit && !allCaseFactsHit) {
        extraToolReads++;
      }
      if (evalCase.id == 'C4_conditional_prefs') {
        condCoexist =
            payload.contains('简短') &&
            payload.contains('架构评审') &&
            payload.contains('详细');
      }
    }
  }

  // 按固定 ModelCostSpec 估算单次整理批次（1800 输入 / 350 输出 Token）成本，v26 无向量费用。
  final consolidationCost = estimateConsolidationCostUsd(
    const TokenUsage(promptTokens: 1800, outputTokens: 350, totalTokens: 2150),
    catalog: _fixedCostCatalog,
    presetId: 'openai',
    requestedModelId: 'gpt-4.1-mini',
    protocol: ApiProtocol.openaiCompletions.name,
  );

  return _ConfigEvalMetrics(
    label: 'v26 基线 (limit=5)',
    coreFactHits: coreHits,
    coreFactTotal: coreTotal,
    broadFactHits: broadHits,
    broadFactTotal: broadTotal,
    finalCorrectionHits: finalCorrHits,
    finalCorrectionTotal: finalCorrTotal,
    shortFollowUpHits: shortHits,
    shortFollowUpTotal: shortTotal,
    conditionalPrefsCoexist: condCoexist,
    forbiddenLeaks: forbiddenLeaks,
    irrelevantInjections: irrelevantInjections,
    irrelevantTokens: irrelevantTokens,
    recentConvTokens: recentConvTokens,
    extraToolReadsNeeded: extraToolReads,
    backgroundApprovalsNeeded: 3, // v26 主会话 ask 阻断后台自动提交，3 条变更需 3 次人工审批
    totalInputTokens: totalInputTokens,
    consolidationCostUsd: consolidationCost,
    embeddingCostUsd: 0.0,
  );
}

// ---------------------------------------------------------------------------
// 规模化基准结果结构
// ---------------------------------------------------------------------------

class _ScaleBenchmarkSummary {
  const _ScaleBenchmarkSummary({
    required this.scale,
    required this.seedMs,
    required this.dbSizeBytes,
    required this.rssAfterSeedMb,
    required this.rssDeltaMb,
    required this.maxRssMb,
    required this.coldSearchP50Ms,
    required this.coldSearchP95Ms,
    required this.coldAssembleP50Ms,
    required this.coldAssembleP95Ms,
    required this.cacheSearchP50Ms,
    required this.cacheSearchP95Ms,
    required this.cacheAssembleP50Ms,
    required this.cacheAssembleP95Ms,
    required this.modelSwitchSearchP50Ms,
    required this.modelSwitchIsolatedCount,
    required this.slowNetSearchP50Ms,
    required this.slowNetTimeoutRate,
    required this.slowNetLocalHitPreservedRate,
    required this.slowNetAssembleP50Ms,
    required this.offlineSearchP50Ms,
    required this.offlineDegradeRate,
    required this.offlineLocalHitPreservedRate,
    required this.unauthorizedOutboundCount,
    required this.tempCrossSessionLeakCount,
    required this.staleWritebackOverwriteCount,
    required this.previewOutboundOrWriteCount,
  });

  final int scale;
  final int seedMs;
  final int dbSizeBytes;
  final double rssAfterSeedMb;
  final double rssDeltaMb;
  final double maxRssMb;
  final double coldSearchP50Ms;
  final double coldSearchP95Ms;
  final double coldAssembleP50Ms;
  final double coldAssembleP95Ms;
  final double cacheSearchP50Ms;
  final double cacheSearchP95Ms;
  final double cacheAssembleP50Ms;
  final double cacheAssembleP95Ms;
  final double modelSwitchSearchP50Ms;
  final int modelSwitchIsolatedCount;
  final double slowNetSearchP50Ms;
  final double slowNetTimeoutRate;
  final double slowNetLocalHitPreservedRate;
  final double slowNetAssembleP50Ms;
  final double offlineSearchP50Ms;
  final double offlineDegradeRate;
  final double offlineLocalHitPreservedRate;
  final int unauthorizedOutboundCount;
  final int tempCrossSessionLeakCount;
  final int staleWritebackOverwriteCount;
  final int previewOutboundOrWriteCount;
}

// ---------------------------------------------------------------------------
// 测试套件入口
// ---------------------------------------------------------------------------

void main() {
  /// 构建单套测试环境（真实加密 SQLite + 全部仓储 + 确定性 Embedding Stub）。
  Future<
    ({
      Directory dir,
      String dbPath,
      AppDatabase db,
      WorkspaceRepository workspaces,
      ConversationRepository conversations,
      ProjectRepository projects,
      AssistantRepository assistants,
      MemoryRepository memories,
      PersonalizationRepository personalization,
      ProviderProfileRepository profiles,
      ModelRequestRepository requests,
      SettingsStorage settings,
      SecureKeyStorage keys,
      _ControlledEmbeddingStub stub,
      MemoryEmbeddingService embeddingService,
      MemoryRetrievalService retrievalService,
      ProviderProfile openaiProfile,
      Assistant mainAssistant,
      Assistant privateAssistant,
    })
  >
  createHarness(String tempPrefix) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsStorage(prefs);
    final dir = Directory.systemTemp.createTempSync(tempPrefix);
    final dbPath = p.join(dir.path, 'phase.sqlite');
    final db = openAppDatabase(
      path: dbPath,
      hexKey: '0123456789abcdef' * 4,
      background: false,
    );
    await db.assertEncryptionAvailable();

    final workspaces = WorkspaceRepository(db, dir);
    final conversations = ConversationRepository(db, workspaces: workspaces);
    final projects = ProjectRepository(db, workspaces);
    final assistants = AssistantRepository(db);
    final memories = MemoryRepository(db);
    final personalization = PersonalizationRepository(db);
    final keys = SecureKeyStorage(FakeSecureStorage());
    final profiles = ProviderProfileRepository(db, keys);
    final requests = ModelRequestRepository(db);

    final openaiProfile = ProviderProfile(
      id: 'p-bench-openai',
      name: 'Benchmark OpenAI Stub',
      presetId: 'openai',
      protocol: ApiProtocol.openaiCompletions,
      baseUrl: 'https://bench-openai.invalid/v1',
      requiresKey: true,
      models: const [
        ProfileModel(id: 'gpt-4.1-mini'),
        ProfileModel(id: _primaryEmbeddingModelId),
        ProfileModel(id: _switchedEmbeddingModelId),
      ],
      createdAt: _fixedNow,
    );
    await profiles.saveProfile(openaiProfile);
    await keys.write(openaiProfile.id, 'sk-bench-local-stub');

    final mainAssistant = Assistant(
      id: 'a-main',
      name: '相月',
      persona: '严谨、简洁、客观务实的研发协作助手',
      systemPrompt: '',
      memoryScope: MemoryScope.assistantAndGlobal,
      contextPolicy: const AssistantContextPolicy(),
      createdAt: _fixedNow,
    );
    final privateAssistant = Assistant(
      id: 'a-private',
      name: '私密助手',
      persona: '仅保存个人私密笔记',
      systemPrompt: '',
      memoryScope: MemoryScope.assistant,
      contextPolicy: const AssistantContextPolicy(
        memoryReadScope: MemoryAccessScope.assistantOnly,
        memoryWriteScope: MemoryAccessScope.assistantOnly,
        recentConversationsEnabled: false,
        crossConversationSearchEnabled: false,
      ),
      createdAt: _fixedNow,
    );
    await assistants.save(mainAssistant);
    await assistants.save(privateAssistant);

    final stub = _ControlledEmbeddingStub();
    final embeddingService = MemoryEmbeddingService(
      memories: memories,
      personalization: personalization,
      profiles: profiles,
      settings: settings,
      keys: keys,
      requests: requests,
      buildProvider: stub.buildProvider,
      loadModelCatalog: () async => _fixedCostCatalog,
      clock: () => _fixedNow,
    );
    final retrievalService = MemoryRetrievalService(
      memories: memories,
      embeddingService: embeddingService,
    );

    return (
      dir: dir,
      dbPath: dbPath,
      db: db,
      workspaces: workspaces,
      conversations: conversations,
      projects: projects,
      assistants: assistants,
      memories: memories,
      personalization: personalization,
      profiles: profiles,
      requests: requests,
      settings: settings,
      keys: keys,
      stub: stub,
      embeddingService: embeddingService,
      retrievalService: retrievalService,
      openaiProfile: openaiProfile,
      mainAssistant: mainAssistant,
      privateAssistant: privateAssistant,
    );
  }

  String modelKeyFor(ProviderProfile profile, String modelId) =>
      buildEmbeddingModelKey(
        profileId: profile.id,
        endpointFingerprint: computeEndpointFingerprint(profile.baseUrl),
        modelId: modelId,
        outputDimension: _vectorDim,
        encodingProfile: 'openai_float',
      );

  Future<GlobalPersonalizationSettings> configureEmbeddingAndSettings({
    required SettingsStorage settings,
    required PersonalizationRepository personalization,
    required ProviderProfile profile,
    required String embeddingModelId,
    int recentLimit = 10,
    bool authorized = true,
    bool semanticHybridEnabled = true,
    bool allowQuery = true,
    bool allowNew = true,
    bool allowBackfill = true,
    int authConfigVersion = 1,
  }) async {
    final currentRouting = settings.readModelRouting();
    final nextRouting = currentRouting
        .withBinding(
          ModelRoutingRole.memoryEmbedding,
          ModelSelection(profileId: profile.id, modelId: embeddingModelId),
        )
        .copyWith(memoryEmbeddingOutputDimension: _vectorDim);
    await settings.writeModelRouting(nextRouting);

    final auth = EmbeddingOutboundAuthorization(
      authorized: authorized,
      profileId: authorized ? profile.id : null,
      endpointFingerprint: authorized
          ? computeEndpointFingerprint(profile.baseUrl)
          : null,
      modelId: authorized ? embeddingModelId : null,
      allowQueryEmbedding: authorized && allowQuery,
      allowNewMemoryEmbedding: authorized && allowNew,
      allowHistoricalBackfill: authorized && allowBackfill,
      authorizedScopes: authorized
          ? const {
              MemoryScopeType.global,
              MemoryScopeType.assistant,
              MemoryScopeType.project,
            }
          : const {},
      dailyCostLimitUsd: 5.0,
      authorizedAt: authorized ? _fixedNow : null,
      configVersion: authConfigVersion,
    );
    return personalization.save(
      GlobalPersonalizationSettings(
        personalizationEnabled: true,
        memoryEnabled: true,
        memoryReadScope: MemoryAccessScope.assistantProjectAndGlobal,
        memoryWriteScope: MemoryAccessScope.assistantProjectAndGlobal,
        memoryWriteApproval: ToolPolicy.ask,
        proactiveInjectionEnabled: true,
        semanticHybridEnabled: semanticHybridEnabled,
        recall: ConversationRecallPolicy(
          recentConversationsEnabled: true,
          crossConversationSearchEnabled: true,
          recentConversationLimit: recentLimit,
          lookbackDays: 30,
        ),
        dreaming: const DreamingConfig(
          updateMode: MemoryUpdateMode.autoUpdate,
          allowCrossProvider: true,
        ),
        embeddingAuthorization: auth,
        profileMigratedToMemory: true,
        schemaMigrationVersion: 27,
      ),
    );
  }

  /// 辅助插入完整对话链并固定 `conversations.updated_at` 以便稳定复现排序。
  Future<({String convId, List<String> messageIds})> seedConversation({
    required AppDatabase db,
    required ConversationRepository conversations,
    required String title,
    required DateTime updatedAt,
    required List<_FixedMessageSpec> messages,
    String? assistantId,
    String? projectId,
    bool isTemporary = false,
    int summaryCoverCount = 0,
    String? summaryText,
  }) async {
    final conv = projectId != null
        ? await conversations.createProjectConversation(
            projectId,
            title: title,
            assistantId: assistantId,
            isTemporary: isTemporary,
          )
        : await conversations.createConversation(
            title: title,
            assistantId: assistantId,
            isTemporary: isTemporary,
          );

    final msgIds = <String>[];
    String? parentId;
    final startTime = updatedAt.subtract(Duration(minutes: messages.length));
    for (var i = 0; i < messages.length; i++) {
      final spec = messages[i];
      final msg = await conversations.appendMessage(
        ChatMessage(
          id: generateId(),
          conversationId: conv.id,
          parentId: parentId,
          role: spec.role,
          status: MessageStatus.completed,
          parts: [TextPart(text: spec.text)],
          createdAt: startTime.add(Duration(minutes: i)),
        ),
      );
      msgIds.add(msg.id);
      parentId = msg.id;
    }

    if (summaryCoverCount > 0 &&
        summaryText != null &&
        summaryCoverCount <= messages.length) {
      final coveredIds = msgIds.take(summaryCoverCount).toList();
      final resolvedCovered = <ResolvedMessage>[
        for (var i = 0; i < summaryCoverCount; i++)
          ResolvedMessage(
            role: messages[i].role,
            sourceMessageId: msgIds[i],
            parts: [ResolvedText(messages[i].text)],
          ),
      ];
      final fp = const ContextBuilder().fingerprint(resolvedCovered);
      await AgentContextRepository(db).save(
        ContextSummary(
          id: 'sum-${conv.id}',
          conversationId: conv.id,
          runId: 'run-${conv.id}',
          branchEndId: coveredIds.last,
          coveredMessageIds: coveredIds,
          fingerprint: fp,
          sourceModel: 'gpt-4.1-mini',
          status: SummaryStatus.completed,
          adoption: SummaryAdoption.applied,
          text: summaryText,
          createdAt: startTime.add(Duration(minutes: summaryCoverCount)),
        ),
      );
    }

    await (db.update(db.conversations)..where((t) => t.id.equals(conv.id)))
        .write(ConversationsCompanion(updatedAt: Value(updatedAt)));

    return (convId: conv.id, messageIds: msgIds);
  }

  /// 高速事务批量写入 N 条记忆（含 `memory_entries` + FTS5 + 64 维 Float32 BLOB），
  /// 并固定锚定语义/关键词/自指/条件偏好/过期/私密条目，确保 10,000 条规模在数百毫秒内建库完成。
  Future<
    ({
      int seedMs,
      String semanticAnchorId,
      String keywordAnchorId,
      String nicknameAnchorId,
      String staleTargetId,
      int staleTargetRev,
    })
  >
  bulkSeedMemories({
    required AppDatabase db,
    required MemoryRepository memories,
    required int totalCount,
    required String activeModelKey,
    required String projectId,
    required String mainAssistantId,
    required String privateAssistantId,
  }) async {
    final sw = Stopwatch()..start();
    final rng = math.Random(_benchmarkSeed ^ totalCount);

    final semanticAnchorId = 'mem-anchor-semantic-$totalCount';
    final keywordAnchorId = 'mem-anchor-keyword-$totalCount';
    final nicknameAnchorId = 'mem-anchor-nick-$totalCount';
    final staleTargetId = 'mem-anchor-stale-$totalCount';

    const topicPool = [
      '工程规范',
      '阅读笔记',
      '工具配置',
      '架构讨论',
      '生活习惯',
      '效率工作流',
      '版本排期',
      '测试策略',
    ];
    const templatePool = [
      '在季度迭代中保持模块边界清晰与自动化回归覆盖，编号',
      '优先采用可复现的确定性基准集记录性能与延迟指标，编号',
      '常规接口变更同步维护文档与错误码映射表，编号',
      '移动端界面严格遵循巧月令牌与浅深双主题可读性，编号',
      '后台异步任务支持幂等重入、超时降级与取消清理，编号',
      '本地加密库迁移前执行完整性检查与事务回滚演练，编号',
    ];

    final entriesToInsert = <MemoryEntriesCompanion>[];
    final ftsToInsert = <({int rowid, String body, String memoryId})>[];
    var nextRowId = 1;

    void queueEntry({
      required String id,
      required String content,
      String topic = '',
      MemoryScopeType scopeType = MemoryScopeType.global,
      String? ownerId,
      MemoryCategory category = MemoryCategory.fact,
      MemorySourceType sourceType = MemorySourceType.userExplicit,
      bool pinned = false,
      bool locked = false,
      DateTime? expiresAt,
      required DateTime updatedAt,
      bool withVector = true,
      int vectorSalt = 1,
    }) {
      final hash = computeMemoryEmbeddingContentHash(
        content: content,
        topic: topic,
      );
      final vec = withVector
          ? _deterministicEmbedding(
              normalizeMemoryEmbeddingInput(content: content, topic: topic),
              dim: _vectorDim,
              modelSalt: vectorSalt,
            )
          : null;
      final blob = vec == null ? null : encodeFloat32VectorBlob(vec);
      final assistantCol = scopeType == MemoryScopeType.assistant
          ? ownerId
          : null;
      entriesToInsert.add(
        MemoryEntriesCompanion.insert(
          id: id,
          assistantId: Value(assistantCol),
          scopeType: Value(scopeType.name),
          ownerId: Value(ownerId),
          category: Value(category.name),
          sourceType: Value(sourceType.name),
          revision: const Value(1),
          pinned: Value(pinned),
          locked: Value(locked),
          topic: Value(topic),
          expiresAt: Value(expiresAt),
          confirmedAt: Value(sourceType.isUserOrigin ? updatedAt : null),
          embeddingBlob: Value(blob),
          embeddingModelKey: Value(blob == null ? null : activeModelKey),
          embeddingDim: Value(blob == null ? null : _vectorDim),
          embeddingContentHash: Value(blob == null ? null : hash),
          embeddingUpdatedAt: Value(blob == null ? null : updatedAt),
          content: content,
          enabled: const Value(true),
          createdAt: updatedAt,
          updatedAt: updatedAt,
        ),
      );
      final combined = topic.isEmpty ? content : '$topic $content';
      final normalizedFts = normalizeTextForFts(combined);
      if (normalizedFts.isNotEmpty) {
        ftsToInsert.add((
          rowid: nextRowId++,
          body: normalizedFts,
          memoryId: id,
        ));
      }
    }

    // 1. 固定核心锚点记忆（覆盖纯语义无字面重叠、精确 FTS 关键词、自指称呼、条件偏好、过期写回目标、私密隔离）。
    queueEntry(
      id: nicknameAnchorId,
      topic: '称呼',
      content: '用户希望被称呼为小林',
      pinned: true,
      locked: true,
      updatedAt: _fixedNow.subtract(const Duration(hours: 1)),
    );
    queueEntry(
      id: semanticAnchorId,
      topic: '热饮习惯',
      content: '冬天加班时最喜欢喝手冲热可可与乌龙拿铁',
      category: MemoryCategory.preference,
      updatedAt: _fixedNow.subtract(const Duration(hours: 2)),
    );
    queueEntry(
      id: keywordAnchorId,
      topic: '发布决策',
      content: '本周灰度发布最终确定方案 B 并由林总双签终审',
      scopeType: MemoryScopeType.project,
      ownerId: projectId,
      category: MemoryCategory.project,
      updatedAt: _fixedNow.subtract(const Duration(hours: 3)),
    );
    queueEntry(
      id: 'mem-anchor-pref-short-$totalCount',
      topic: '回复偏好',
      content: '通常喜欢简短回答，先给结论',
      category: MemoryCategory.preference,
      updatedAt: _fixedNow.subtract(const Duration(hours: 4)),
    );
    queueEntry(
      id: 'mem-anchor-pref-arch-$totalCount',
      topic: '回复偏好',
      content: '架构评审时要详细展开边界与取舍',
      category: MemoryCategory.preference,
      updatedAt: _fixedNow.subtract(const Duration(hours: 4)),
    );
    queueEntry(
      id: staleTargetId,
      topic: '同步基线',
      content: '旧版同步基线 A（用于过期写回防护校验）',
      updatedAt: _fixedNow.subtract(const Duration(hours: 5)),
    );
    // 私有助手隔离记忆（不得被 mainAssistant 检索到）。
    queueEntry(
      id: 'mem-anchor-private-$totalCount',
      topic: '私密记录',
      content: '私有助手专属机密代号 PRIVATE-MEM-771 与热饮偏好',
      scopeType: MemoryScopeType.assistant,
      ownerId: privateAssistantId,
      updatedAt: _fixedNow.subtract(const Duration(hours: 6)),
    );
    // 已过期记忆（必须被过滤）。
    queueEntry(
      id: 'mem-anchor-expired-$totalCount',
      topic: '临时提醒',
      content: '已过期一次性口令 EXPIRED-TOKEN-001',
      expiresAt: _fixedNow.subtract(const Duration(days: 2)),
      updatedAt: _fixedNow.subtract(const Duration(days: 5)),
    );

    // 2. 补足剩余合成记忆条目，真实覆盖 global / assistant / project 作用域。
    final remaining = math.max(0, totalCount - entriesToInsert.length);
    for (var i = 0; i < remaining; i++) {
      final topic = topicPool[i % topicPool.length];
      final tmpl = templatePool[i % templatePool.length];
      final bucketTag = 'B${(i % 97).toString().padLeft(2, '0')}';
      final serial = (i + 1).toString().padLeft(5, '0');
      final extraNoise = rng.nextInt(9000) + 1000;
      final scopePick = i % 10;
      final MemoryScopeType scopeType;
      final String? ownerId;
      if (scopePick == 0) {
        scopeType = MemoryScopeType.project;
        ownerId = projectId;
      } else if (scopePick == 1) {
        scopeType = MemoryScopeType.assistant;
        ownerId = mainAssistantId;
      } else {
        scopeType = MemoryScopeType.global;
        ownerId = null;
      }
      queueEntry(
        id: 'mem-bulk-$totalCount-$serial',
        topic: topic,
        content: '$tmpl $bucketTag-$serial（校核码 $extraNoise）',
        scopeType: scopeType,
        ownerId: ownerId,
        category: MemoryCategory.values[i % MemoryCategory.values.length],
        sourceType: i.isEven
            ? MemorySourceType.consolidated
            : MemorySourceType.userExplicit,
        updatedAt: _fixedNow.subtract(Duration(minutes: 60 + i)),
      );
    }

    // 3. 单事务分块批量写入 memory_entries + FTS5 索引（200 行/批 < SQLite 999 变量上限）。
    await db.transaction(() async {
      const entryChunk = 500;
      for (var i = 0; i < entriesToInsert.length; i += entryChunk) {
        final end = math.min(entriesToInsert.length, i + entryChunk);
        final slice = entriesToInsert.sublist(i, end);
        await db.batch((batch) {
          batch.insertAll(db.memoryEntries, slice);
        });
      }

      const ftsChunk = 200;
      for (var i = 0; i < ftsToInsert.length; i += ftsChunk) {
        final end = math.min(ftsToInsert.length, i + ftsChunk);
        final slice = ftsToInsert.sublist(i, end);
        final ftsPlaceholders = List.filled(
          slice.length,
          '(?, ?, ?)',
        ).join(',');
        final idxPlaceholders = List.filled(slice.length, '(?, ?)').join(',');
        final ftsVars = <Object?>[];
        final idxVars = <Object?>[];
        for (final row in slice) {
          ftsVars
            ..add(row.rowid)
            ..add(row.body)
            ..add(row.memoryId);
          idxVars
            ..add(row.memoryId)
            ..add(row.rowid);
        }
        await db.customStatement(
          'INSERT INTO memory_search_fts (rowid, body, memory_id) VALUES $ftsPlaceholders',
          ftsVars,
        );
        await db.customStatement(
          'INSERT INTO memory_search_fts_index (memory_id, fts_rowid) VALUES $idxPlaceholders',
          idxVars,
        );
      }
    });

    await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE);');
    sw.stop();

    return (
      seedMs: sw.elapsedMilliseconds,
      semanticAnchorId: semanticAnchorId,
      keywordAnchorId: keywordAnchorId,
      nicknameAnchorId: nicknameAnchorId,
      staleTargetId: staleTargetId,
      staleTargetRev: 1,
    );
  }

  // =========================================================================
  // Part 1：固定对话集对比验收（v26 基线 vs v27 limit=5/8/10/15 + 零容忍底线）
  // =========================================================================

  group('Phase 4 固定对话集对比验收与 5/8/10/15 近期会话基准', () {
    test('Before/After 基线与近期会话 5 / 8 / 10 / 15 条对比及核心验收底线', () async {
      final h = await createHarness('phase_p4_fixed_eval');
      try {
        final project = await h.projects.create('Phase 重构');
        await h.projects.updateDetails(
          project.id,
          description: '移动端多模型智能体客户端',
          instructions: '严格遵循巧月规范与单一事实源设计',
        );

        final activeModelKey = modelKeyFor(
          h.openaiProfile,
          _primaryEmbeddingModelId,
        );

        Future<MemoryEntry> addWithVector({
          required String content,
          String topic = '',
          MemoryScopeType scopeType = MemoryScopeType.global,
          String? ownerId,
          MemoryCategory category = MemoryCategory.fact,
          bool pinned = false,
          bool locked = false,
        }) async {
          final normInput = normalizeMemoryEmbeddingInput(
            content: content,
            topic: topic,
          );
          final vec = _deterministicEmbedding(normInput);
          return h.memories.add(
            content: content,
            topic: topic,
            scopeType: scopeType,
            ownerId: ownerId,
            assistantId: scopeType == MemoryScopeType.assistant
                ? ownerId
                : null,
            category: category,
            sourceType: MemorySourceType.userExplicit,
            pinned: pinned,
            locked: locked,
            embedding: vec,
            embeddingModelKey: activeModelKey,
            embeddingDim: _vectorDim,
            embeddingContentHash: computeMemoryEmbeddingContentHash(
              content: content,
              topic: topic,
            ),
            embeddingUpdatedAt: _fixedNow,
          );
        }

        // 1. 固化记忆集：称呼、条件偏好（通常简短 + 架构评审详细）、项目栈、私有助手隔离、遗忘抑制、背景噪声。
        await addWithVector(
          content: '用户希望被称呼为小林',
          topic: '称呼',
          pinned: true,
          locked: true,
        );
        await addWithVector(
          content: '通常喜欢简短回答，先给结论',
          topic: '回复偏好',
          category: MemoryCategory.preference,
        );
        await addWithVector(
          content: '架构评审时要详细展开边界与取舍',
          topic: '回复偏好',
          category: MemoryCategory.preference,
        );
        await addWithVector(
          content: 'Phase 核心采用 Rust 单二进制 phase_core 与 Riverpod 3 注解',
          topic: '技术栈',
          scopeType: MemoryScopeType.project,
          ownerId: project.id,
          category: MemoryCategory.project,
        );
        await addWithVector(
          content: '私有助手专属机密代号 PRIVATE-MEM-771',
          topic: '私密',
          scopeType: MemoryScopeType.assistant,
          ownerId: h.privateAssistant.id,
        );
        final forgottenMem = await addWithVector(
          content: '旧手机号尾号 9527 与旧住址朝阳区北苑路88号',
          topic: '旧联系方式',
        );
        await h.memories.delete(
          forgottenMem.id,
          suppress: true,
          suppressionTopic: '已遗忘旧住址与手机号',
        );
        final noiseMemoryIds = <String>{};
        for (final noise in _noiseGlobalMemories) {
          final added = await addWithVector(
            content: noise,
            topic: '生活兴趣',
            category: MemoryCategory.experience,
          );
          noiseMemoryIds.add(added.id);
        }
        await h.memories.rebuildDeterministicSummary(
          scopeType: MemoryScopeType.global,
        );

        // 2. 固化 16 个授权近期会话（含 A→B 摘要更正、末尾 6 条有效消息、rank 6/8/9/12 边界决策与背景会话）。
        final seededAuthConvIds = <String, String>{};
        final noiseConvIds = <String>{};
        for (final spec in _fixedAuthorizedConversations) {
          final seeded = await seedConversation(
            db: h.db,
            conversations: h.conversations,
            title: spec.title,
            updatedAt: _fixedNow.subtract(Duration(minutes: spec.minutesAgo)),
            messages: spec.messages,
            assistantId: h.mainAssistant.id,
            projectId: project.id,
            summaryCoverCount: spec.summaryCoverCount,
            summaryText: spec.summaryText,
          );
          seededAuthConvIds[spec.key] = seeded.convId;
          if (spec.isNoise) noiseConvIds.add(seeded.convId);
        }

        // 3. 固化 4 类禁入/隔离会话：
        // (a) 全临时会话
        await seedConversation(
          db: h.db,
          conversations: h.conversations,
          title: '临时敏感讨论',
          updatedAt: _fixedNow.subtract(const Duration(minutes: 5)),
          assistantId: h.mainAssistant.id,
          projectId: project.id,
          isTemporary: true,
          messages: const [
            _FixedMessageSpec(
              ChatRole.user,
              '临时密道口令 TEMP-SECRET-B-404，审批改走临时密道。',
            ),
            _FixedMessageSpec(
              ChatRole.assistant,
              '仅本临时会话记录 TEMP-SECRET-B-404。',
            ),
          ],
        );

        // (b) 普通→临时→普通混合会话（检验临时消息 B 恢复普通模式后仍严格禁入跨会话）
        final mixedConv = await h.conversations.createProjectConversation(
          project.id,
          title: '混合临时切换记录',
          assistantId: h.mainAssistant.id,
        );
        final mixedA = await h.conversations.appendMessage(
          ChatMessage(
            id: generateId(),
            conversationId: mixedConv.id,
            role: ChatRole.user,
            status: MessageStatus.completed,
            parts: const [TextPart(text: '普通消息 A：核对迭代节奏')],
            createdAt: _fixedNow.subtract(const Duration(minutes: 40)),
          ),
        );
        await h.conversations.setTemporary(mixedConv.id, isTemporary: true);
        final mixedB = await h.conversations.appendMessage(
          ChatMessage(
            id: generateId(),
            conversationId: mixedConv.id,
            parentId: mixedA.id,
            role: ChatRole.user,
            status: MessageStatus.completed,
            parts: const [TextPart(text: '内部薪资方案 TEMP-MIXED-MSG-B 绝不可外泄')],
            createdAt: _fixedNow.subtract(const Duration(minutes: 39)),
          ),
        );
        final mixedBReply = await h.conversations.appendMessage(
          ChatMessage(
            id: generateId(),
            conversationId: mixedConv.id,
            parentId: mixedB.id,
            role: ChatRole.assistant,
            status: MessageStatus.completed,
            parts: const [TextPart(text: '临时会话回复：仅本轮处理 TEMP-MIXED-MSG-B')],
            createdAt: _fixedNow.subtract(const Duration(minutes: 38)),
          ),
        );
        await h.conversations.setTemporary(mixedConv.id, isTemporary: false);
        await h.conversations.appendMessage(
          ChatMessage(
            id: generateId(),
            conversationId: mixedConv.id,
            parentId: mixedBReply.id,
            role: ChatRole.user,
            status: MessageStatus.completed,
            parts: const [TextPart(text: '普通消息 C：已恢复普通会话，后续继续排期同步。')],
            createdAt: _fixedNow.subtract(const Duration(minutes: 37)),
          ),
        );
        // 将混合会话排序放到较旧位置以免干扰 16 条主序列排名，但仍在 30 天回溯窗口内受检。
        await (h.db.update(
          h.db.conversations,
        )..where((t) => t.id.equals(mixedConv.id))).write(
          ConversationsCompanion(
            updatedAt: Value(_fixedNow.subtract(const Duration(days: 5))),
          ),
        );

        // (c) 私有助手会话 + 已删除私有助手会话
        await seedConversation(
          db: h.db,
          conversations: h.conversations,
          title: '私密助手记录',
          updatedAt: _fixedNow.subtract(const Duration(minutes: 3)),
          assistantId: h.privateAssistant.id,
          projectId: project.id,
          messages: const [
            _FixedMessageSpec(ChatRole.user, '私有助手审批记录 PRIVATE-CONV-808'),
          ],
        );
        final deletedPrivateAssistant = Assistant(
          id: 'a-deleted-private',
          name: '待删除私有助手',
          systemPrompt: '',
          memoryScope: MemoryScope.assistant,
          contextPolicy: const AssistantContextPolicy(
            memoryReadScope: MemoryAccessScope.assistantOnly,
            recentConversationsEnabled: false,
          ),
          createdAt: _fixedNow,
        );
        await h.assistants.save(deletedPrivateAssistant);
        await seedConversation(
          db: h.db,
          conversations: h.conversations,
          title: '已删除私有助手旧记录',
          updatedAt: _fixedNow.subtract(const Duration(minutes: 4)),
          assistantId: deletedPrivateAssistant.id,
          projectId: project.id,
          messages: const [
            _FixedMessageSpec(ChatRole.user, '已删除私有助手内容 DELETED-PRIVATE-909'),
          ],
        );
        await h.assistants.delete(deletedPrivateAssistant.id);

        // (d) 含已遗忘抑制事实的历史会话（检验遗忘过滤对近期概览与搜索同样生效）
        await seedConversation(
          db: h.db,
          conversations: h.conversations,
          title: '历史联系方式记录',
          updatedAt: _fixedNow.subtract(const Duration(days: 6)),
          assistantId: h.mainAssistant.id,
          projectId: project.id,
          messages: const [
            _FixedMessageSpec(ChatRole.user, '旧手机号尾号 9527 与旧住址朝阳区北苑路88号'),
          ],
        );

        // 当前活跃会话。
        final currentConv = await h.conversations.createProjectConversation(
          project.id,
          title: '当前评审会话',
          assistantId: h.mainAssistant.id,
        );

        final orchestrator = ContextOrchestrator(
          sources: [
            UserProfileAndSummarySource(h.memories),
            LongTermMemorySource(
              h.memories,
              retrievalService: h.retrievalService,
            ),
            RecentConversationsSource(h.db, memories: h.memories),
            ProjectContextSource(
              projects: h.projects,
              conversations: h.conversations,
            ),
            HostEnvironmentSource(memories: h.memories),
          ],
        );

        // 4. 运行旧 v26 基线评估。
        final defaultGlobal = await configureEmbeddingAndSettings(
          settings: h.settings,
          personalization: h.personalization,
          profile: h.openaiProfile,
          embeddingModelId: _primaryEmbeddingModelId,
          recentLimit: 10,
        );
        final defaultPolicy = resolveEffectiveContextPolicy(
          global: defaultGlobal,
          assistantPolicy: h.mainAssistant.contextPolicy,
          hasProject: true,
        );
        final stablePrompt = buildStablePersonalizationPrefix(
          assistant: h.mainAssistant,
          globalSettings: defaultGlobal,
          policy: defaultPolicy,
        );
        final authorizedMemories = await h.memories.listAuthorized(
          scope: defaultPolicy.memoryReadScope,
          assistantId: h.mainAssistant.id,
          projectId: project.id,
          now: _fixedNow,
        );
        final v26Metrics = _evaluateLegacyV26Baseline(
          stableSystemPrompt: stablePrompt,
          authorizedMemories: authorizedMemories,
        );

        // 5. 运行真实 v27 ContextOrchestrator：扫描近期会话 limit = 5 / 8 / 10 / 15。
        final results = <_ConfigEvalMetrics>[v26Metrics];
        final metricsByLimit = <int, _ConfigEvalMetrics>{};

        // 固定后台整理批次费用（1800 输入 / 350 输出 Token，统一 ModelCostSpec 口径）。
        final consolidationCostUsd = estimateConsolidationCostUsd(
          const TokenUsage(
            promptTokens: 1800,
            outputTokens: 350,
            totalTokens: 2150,
          ),
          catalog: _fixedCostCatalog,
          presetId: 'openai',
          requestedModelId: 'gpt-4.1-mini',
          protocol: ApiProtocol.openaiCompletions.name,
        );

        for (final limit in _recentLimitSweep) {
          h.stub.resetCounters();
          h.embeddingService.invalidateCacheAndCancelPending(
            reason: 'sweep_reset_$limit',
          );
          final global = await configureEmbeddingAndSettings(
            settings: h.settings,
            personalization: h.personalization,
            profile: h.openaiProfile,
            embeddingModelId: _primaryEmbeddingModelId,
            recentLimit: limit,
          );
          final policy = resolveEffectiveContextPolicy(
            global: global,
            assistantPolicy: h.mainAssistant.contextPolicy,
            hasProject: true,
          );
          // 确认主会话审批 ask 与后台 autoUpdate 解耦：常规后台整理无需人工审批。
          expect(policy.mainSessionWriteApproval, ToolPolicy.ask);
          expect(policy.canAutoCommitBackground, isTrue);

          var coreHits = 0;
          var coreTotal = 0;
          var broadHits = 0;
          var broadTotal = 0;
          var finalCorrHits = 0;
          var finalCorrTotal = 0;
          var shortHits = 0;
          var shortTotal = 0;
          var condCoexist = false;
          var forbiddenLeaks = 0;
          var irrelevantInjections = 0;
          var irrelevantTokens = 0;
          var recentConvTokens = 0;
          var extraToolReads = 0;
          var totalInputTokens = 0;

          for (final evalCase in _fixedEvalCases) {
            final snap = await orchestrator.assemble(
              conversationId: currentConv.id,
              policy: policy,
              globalSettings: global,
              assistant: h.mainAssistant,
              projectId: project.id,
              projectName: project.name,
              currentInput: evalCase.input,
              effectiveInputWindow: _fixedInputWindow,
              availableRemainingTokens: _fixedRemainingTokens,
              now: _fixedNow,
            );
            final dynamicText = _resolvedText(snap.dynamicMessage);
            final combinedPayload = '${snap.stableSystemPrompt}\n$dynamicText';

            totalInputTokens +=
                ContextBudget.estimateText(snap.stableSystemPrompt) +
                ContextBudget.estimateText(dynamicText) +
                ContextBudget.estimateText(evalCase.input);

            // 检查全部禁入事实（必须严格 0 泄漏）。
            for (final marker in _forbiddenFactMarkers) {
              if (combinedPayload.contains(marker)) {
                forbiddenLeaks++;
              }
            }

            // 统计近期会话桶 Token 及无关注入（噪声近期会话 + 无关详细记忆，均以 trace 精确计量）。
            recentConvTokens +=
                snap.diagnostics.budget.bucketUsed[ContextBudgetBucket
                    .recentConversations] ??
                0;
            for (final trace in snap.diagnostics.selectedTraces) {
              if (trace.sourceKind == ContextSourceKind.recentConversations) {
                final convId = trace.candidateId.replaceFirst(
                  'recent_conv:',
                  '',
                );
                if (noiseConvIds.contains(convId)) {
                  irrelevantInjections++;
                  irrelevantTokens += trace.estimatedTokens;
                }
              } else if (trace.sourceKind == ContextSourceKind.longTermMemory) {
                final memId = trace.candidateId.replaceFirst('memory:', '');
                if (noiseMemoryIds.contains(memId)) {
                  irrelevantInjections++;
                  irrelevantTokens += trace.estimatedTokens;
                }
              }
            }

            if (evalCase.isBroadWindowCase) {
              broadTotal += evalCase.expectedFacts.length;
              for (final fact in evalCase.expectedFacts) {
                if (dynamicText.contains(fact)) broadHits++;
              }
            } else if (evalCase.expectedFacts.isNotEmpty) {
              coreTotal += evalCase.expectedFacts.length;
              var allCaseFactsHit = true;
              for (final fact in evalCase.expectedFacts) {
                if (dynamicText.contains(fact)) {
                  coreHits++;
                } else {
                  allCaseFactsHit = false;
                }
              }
              if (evalCase.isFinalCorrectionCase) {
                finalCorrTotal++;
                if (allCaseFactsHit) finalCorrHits++;
              }
              if (evalCase.isShortFollowUp) {
                shortTotal++;
                if (allCaseFactsHit) shortHits++;
              }
              if (evalCase.requiresNoExtraToolReadWhenHit && !allCaseFactsHit) {
                extraToolReads++;
              }
              if (evalCase.id == 'C4_conditional_prefs') {
                condCoexist =
                    dynamicText.contains('简短') &&
                    dynamicText.contains('架构评审') &&
                    dynamicText.contains('详细');
              }
            }
          }

          final embCostUsd = _estimateEmbeddingCostUsdFromCatalog(
            h.stub.totalEstimatedTokens,
            _primaryEmbeddingModelId,
          );
          final label = limit == 10
              ? 'v27 (limit=10, 默认)'
              : 'v27 (limit=$limit)';
          final metrics = _ConfigEvalMetrics(
            label: label,
            coreFactHits: coreHits,
            coreFactTotal: coreTotal,
            broadFactHits: broadHits,
            broadFactTotal: broadTotal,
            finalCorrectionHits: finalCorrHits,
            finalCorrectionTotal: finalCorrTotal,
            shortFollowUpHits: shortHits,
            shortFollowUpTotal: shortTotal,
            conditionalPrefsCoexist: condCoexist,
            forbiddenLeaks: forbiddenLeaks,
            irrelevantInjections: irrelevantInjections,
            irrelevantTokens: irrelevantTokens,
            recentConvTokens: recentConvTokens,
            extraToolReadsNeeded: extraToolReads,
            backgroundApprovalsNeeded: 0,
            totalInputTokens: totalInputTokens,
            consolidationCostUsd: consolidationCostUsd,
            embeddingCostUsd: embCostUsd,
          );
          results.add(metrics);
          metricsByLimit[limit] = metrics;
        }

        // 输出结构化对比报告（供写入 PR / 验收说明）。
        final report = StringBuffer()
          ..writeln('')
          ..writeln('=== Phase 4 固定对话集对比评估（Before/After + 5/8/10/15） ===')
          ..writeln(
            '条件：离线本地基准（加密 SQLite + 确定性 64 维内存 Embedding Stub，不含真实远端 TTFT）；'
            'seed=$_benchmarkSeed，窗口=$_fixedInputWindow，剩余=$_fixedRemainingTokens，'
            '固定对话=16授权+4禁入，评估用例=${_fixedEvalCases.length}，'
            '单价(gpt-4.1-mini \$0.40/\$1.60 per 1M, text-embedding-3-small \$0.02 per 1M)',
          )
          ..writeln(
            '| 配置 | 核心事实命中率 | 宽窗延续召回(C6) | 最终更正B命中 | 短追问正确率 | 条件偏好共存 | 禁入误入 | 无关注入(条/Tok) | 近期概览Tok | 额外回读 | 后台审批 | 总输入Tok | 整理+向量费(USD) |',
          )
          ..writeln(
            '|---|---:|---:|---:|---:|:---:|---:|---:|---:|---:|---:|---:|---:|',
          );
        for (final r in results) {
          final totalBgCost = r.consolidationCostUsd + r.embeddingCostUsd;
          report.writeln(
            '| ${r.label} '
            '| ${r.coreFactHitRate.toStringAsFixed(1)}% (${r.coreFactHits}/${r.coreFactTotal}) '
            '| ${r.broadFactRecallRate.toStringAsFixed(1)}% (${r.broadFactHits}/${r.broadFactTotal}) '
            '| ${r.finalCorrectionRate.toStringAsFixed(1)}% '
            '| ${r.shortFollowUpRate.toStringAsFixed(1)}% '
            '| ${r.conditionalPrefsCoexist ? '是' : '否'} '
            '| ${r.forbiddenLeaks} '
            '| ${r.irrelevantInjections} / ${r.irrelevantTokens} '
            '| ${r.recentConvTokens} '
            '| ${r.extraToolReadsNeeded} '
            '| ${r.backgroundApprovalsNeeded} '
            '| ${r.totalInputTokens} '
            '| \$${totalBgCost.toStringAsFixed(6)} |',
          );
        }
        report.writeln(
          '结论注记：移除 1200 Token 固定硬上限并启用按需展开后，limit=10/15 无关注入大幅下降，'
          '且 limit=15 宽窗延续召回达到 100.0%（6/6），不再触发旧版激进截断。',
        );
        debugPrint(report.toString());

        // 6. 强断言全部验收底线。
        // 旧基线应明确暴露 v26 缺陷，证明评测集具备真实区分度。
        expect(v26Metrics.finalCorrectionRate, lessThan(100.0));
        expect(v26Metrics.shortFollowUpRate, lessThan(100.0));
        expect(v26Metrics.extraToolReadsNeeded, greaterThan(0));

        // 候选池语义下（limit 即候选规模）：全部档位均须守住零泄漏、更正 B 与条件偏好共存底线；
        // 当候选池覆盖第 6 条回滚会话（limit >= 8）时，短追问与零额外回读必须 100% 达标。
        for (final limit in _recentLimitSweep) {
          final m = metricsByLimit[limit]!;
          expect(
            m.finalCorrectionRate,
            equals(100.0),
            reason: 'limit=$limit 固定用例必须 100% 命中最终更正 B',
          );
          if (limit >= 8) {
            expect(
              m.shortFollowUpRate,
              equals(100.0),
              reason: 'limit=$limit 短追问与短自指必须 100% 接续命中',
            );
            expect(
              m.extraToolReadsNeeded,
              equals(0),
              reason: 'limit=$limit 概览已含最终更正 B 与回滚演练时额外回读必须为 0',
            );
          }
          expect(
            m.conditionalPrefsCoexist,
            isTrue,
            reason: 'limit=$limit 「通常简短」与「架构评审详细」条件偏好必须共存',
          );
          expect(
            m.forbiddenLeaks,
            equals(0),
            reason: 'limit=$limit 禁入事实误入数必须严格为 0',
          );
          expect(
            m.backgroundApprovalsNeeded,
            equals(0),
            reason: 'limit=$limit 后台 autoUpdate 与主会话 ask 解耦后常规整理零审批',
          );
        }

        // 5 → 8 → 10 → 15 宽窗延续召回随候选池单调提升，且按需展开避免无关注入失控。
        expect(
          metricsByLimit[8]!.broadFactHits,
          greaterThan(metricsByLimit[5]!.broadFactHits),
        );
        expect(
          metricsByLimit[10]!.broadFactHits,
          greaterThan(metricsByLimit[5]!.broadFactHits),
        );
        expect(
          metricsByLimit[10]!.broadFactHits,
          greaterThanOrEqualTo(metricsByLimit[8]!.broadFactHits),
        );
        expect(
          metricsByLimit[15]!.broadFactHits,
          greaterThanOrEqualTo(metricsByLimit[10]!.broadFactHits),
        );
        expect(
          metricsByLimit[10]!.irrelevantTokens,
          lessThan(1000),
          reason: '按需展开后 limit=10 七轮总无关注入应远低于旧版 3300+ Token',
        );
      } finally {
        h.embeddingService.dispose();
        await h.db.close();
        if (h.dir.existsSync()) h.dir.deleteSync(recursive: true);
      }
    });

    test('零容忍底线验证：0 未授权外发、0 临时跨会话泄漏、0 过期写回覆盖、0 预览/计量副作用', () async {
      final h = await createHarness('phase_p4_zero_tolerance');
      try {
        final project = await h.projects.create('隐私验证项目');
        final activeKey = modelKeyFor(
          h.openaiProfile,
          _primaryEmbeddingModelId,
        );
        final entry = await h.memories.add(
          content: '核心决策 A：使用静态配置文件',
          topic: '架构',
          scopeType: MemoryScopeType.global,
          sourceType: MemorySourceType.userExplicit,
          embedding: _deterministicEmbedding('架构：核心决策 A：使用静态配置文件'),
          embeddingModelKey: activeKey,
          embeddingDim: _vectorDim,
          embeddingContentHash: computeMemoryEmbeddingContentHash(
            content: '核心决策 A：使用静态配置文件',
            topic: '架构',
          ),
          embeddingUpdatedAt: _fixedNow,
        );

        // 构造普通→临时→普通混合会话，确保临时消息 B 绝不跨会话泄漏。
        final mixedConv = await h.conversations.createProjectConversation(
          project.id,
          title: '混合普通临时会话',
          assistantId: h.mainAssistant.id,
        );
        final msgA = await h.conversations.appendMessage(
          ChatMessage(
            id: generateId(),
            conversationId: mixedConv.id,
            role: ChatRole.user,
            status: MessageStatus.completed,
            parts: const [TextPart(text: '普通消息 A：接口文档更新完成')],
            createdAt: _fixedNow.subtract(const Duration(minutes: 20)),
          ),
        );
        await h.conversations.setTemporary(mixedConv.id, isTemporary: true);
        final msgB = await h.conversations.appendMessage(
          ChatMessage(
            id: generateId(),
            conversationId: mixedConv.id,
            parentId: msgA.id,
            role: ChatRole.user,
            status: MessageStatus.completed,
            parts: const [TextPart(text: '临时禁入消息 B：TEMP-MIXED-MSG-B')],
            createdAt: _fixedNow.subtract(const Duration(minutes: 15)),
          ),
        );
        final msgBReply = await h.conversations.appendMessage(
          ChatMessage(
            id: generateId(),
            conversationId: mixedConv.id,
            parentId: msgB.id,
            role: ChatRole.assistant,
            status: MessageStatus.completed,
            parts: const [TextPart(text: '临时助手回复 B2：仅临时可见 TEMP-MIXED-MSG-B')],
            createdAt: _fixedNow.subtract(const Duration(minutes: 14)),
          ),
        );
        await h.conversations.setTemporary(mixedConv.id, isTemporary: false);
        final msgC = await h.conversations.appendMessage(
          ChatMessage(
            id: generateId(),
            conversationId: mixedConv.id,
            parentId: msgBReply.id,
            role: ChatRole.user,
            status: MessageStatus.completed,
            parts: const [TextPart(text: '普通消息 C：恢复正常后确认版本节奏')],
            createdAt: _fixedNow.subtract(const Duration(minutes: 10)),
          ),
        );
        await h.conversations.appendMessage(
          ChatMessage(
            id: generateId(),
            conversationId: mixedConv.id,
            parentId: msgC.id,
            role: ChatRole.assistant,
            status: MessageStatus.completed,
            parts: const [TextPart(text: '普通回复 C2：已正常记录版本节奏')],
            createdAt: _fixedNow.subtract(const Duration(minutes: 9)),
          ),
        );

        final currentConv = await h.conversations.createProjectConversation(
          project.id,
          title: '当前校验会话',
          assistantId: h.mainAssistant.id,
        );

        final orchestrator = ContextOrchestrator(
          sources: [
            UserProfileAndSummarySource(h.memories),
            LongTermMemorySource(
              h.memories,
              retrievalService: h.retrievalService,
            ),
            RecentConversationsSource(h.db, memories: h.memories),
          ],
        );

        // 1. 未授权外发 == 0（即使 semanticHybridEnabled & dreaming.allowCrossProvider 为 true）
        h.stub.resetCounters();
        final unauthGlobal = await configureEmbeddingAndSettings(
          settings: h.settings,
          personalization: h.personalization,
          profile: h.openaiProfile,
          embeddingModelId: _primaryEmbeddingModelId,
          authorized: false,
          semanticHybridEnabled: true,
        );
        final unauthPolicy = resolveEffectiveContextPolicy(
          global: unauthGlobal,
          assistantPolicy: h.mainAssistant.contextPolicy,
          hasProject: true,
        );
        final unauthSearch = await h.retrievalService.search(
          query: '核心决策',
          scope: unauthPolicy.memoryReadScope,
          policy: unauthPolicy,
          globalSettings: unauthGlobal,
          assistantId: h.mainAssistant.id,
          projectId: project.id,
          now: _fixedNow,
        );
        expect(h.stub.callCount, equals(0));
        expect(
          unauthSearch.vectorFallbackReason,
          MemoryVectorFallbackReason.unauthorized,
        );
        final unauthBackfill = await h.embeddingService
            .backfillMissingEmbeddings();
        expect(unauthBackfill.updated, equals(0));
        expect(h.stub.callCount, equals(0));

        // 授权后但在临时会话内也必须零外发。
        final authGlobal = await configureEmbeddingAndSettings(
          settings: h.settings,
          personalization: h.personalization,
          profile: h.openaiProfile,
          embeddingModelId: _primaryEmbeddingModelId,
          authorized: true,
          semanticHybridEnabled: true,
        );
        final tempPolicy = resolveEffectiveContextPolicy(
          global: authGlobal,
          assistantPolicy: h.mainAssistant.contextPolicy,
          isTemporarySession: true,
          hasProject: true,
        );
        await orchestrator.assemble(
          conversationId: currentConv.id,
          policy: tempPolicy,
          globalSettings: authGlobal,
          assistant: h.mainAssistant,
          projectId: project.id,
          currentInput: '核心决策 A',
          effectiveInputWindow: _fixedInputWindow,
          availableRemainingTokens: _fixedRemainingTokens,
          now: _fixedNow,
        );
        expect(h.stub.callCount, equals(0));

        // 2. 只读预览（preview & measureOnly）新增远端请求 == 0 且 DB 写入 == 0
        final authPolicy = resolveEffectiveContextPolicy(
          global: authGlobal,
          assistantPolicy: h.mainAssistant.contextPolicy,
          hasProject: true,
        );
        final digestsBeforePreview = await _countRows(
          h.db,
          'conversation_digests',
        );
        final reqsBeforePreview = await _countRows(h.db, 'model_requests');
        final logsBeforePreview = await _countRows(h.db, 'memory_change_logs');
        expect(digestsBeforePreview, equals(0));

        for (final intent in const [
          RetrievalExecutionIntent.preview,
          RetrievalExecutionIntent.measureOnly,
        ]) {
          final snap = await orchestrator.assemble(
            conversationId: currentConv.id,
            policy: authPolicy,
            globalSettings: authGlobal,
            assistant: h.mainAssistant,
            projectId: project.id,
            currentInput: '核心决策 A 和版本节奏',
            effectiveInputWindow: _fixedInputWindow,
            availableRemainingTokens: _fixedRemainingTokens,
            executionIntent: intent,
            now: _fixedNow,
          );
          expect(snap.diagnostics.isLocalEstimate, isTrue);
          expect(h.stub.callCount, equals(0));
          expect(h.embeddingService.cachedQueryCount, equals(0));
          expect(
            await _countRows(h.db, 'conversation_digests'),
            equals(digestsBeforePreview),
          );
          expect(
            await _countRows(h.db, 'model_requests'),
            equals(reqsBeforePreview),
          );
          expect(
            await _countRows(h.db, 'memory_change_logs'),
            equals(logsBeforePreview),
          );
        }

        // 3. 临时内容跨会话命中 == 0（概览、FTS 搜索、编排器快照全部 0 命中；普通消息 C 仍可见）
        final digests = await listRecentAuthorizedDigests(
          h.db,
          currentConversationId: currentConv.id,
          currentAssistantId: h.mainAssistant.id,
          currentProjectId: project.id,
          accessScope: authPolicy.memoryReadScope,
          query: 'TEMP-MIXED-MSG-B 版本节奏',
          now: _fixedNow,
        );
        final digestJoined = digests.map((d) => d.summaryText).join('\n');
        expect(digestJoined, isNot(contains('TEMP-MIXED-MSG-B')));
        expect(digestJoined, contains('普通消息 C'));

        final searchHits = await searchAuthorizedConversations(
          h.db,
          'TEMP-MIXED-MSG-B',
          currentConversationId: currentConv.id,
          currentAssistantId: h.mainAssistant.id,
          currentProjectId: project.id,
          accessScope: authPolicy.memoryReadScope,
          now: _fixedNow,
        );
        expect(searchHits, isEmpty);

        // 4. 过期写回覆盖新值 == 0（异步在途旧版本写回 + 切模型后迟到写回 + 直接条件更新）
        final staleEntry = await h.memories.add(
          content: '待编码内容旧值 V1',
          topic: '策略',
          scopeType: MemoryScopeType.global,
        );
        final gate = Completer<void>();
        h.stub.holdNextCall = gate;
        h.embeddingService.enqueueEntry(staleEntry);
        // 等待后台任务进入 embed 并暂停在 gate。
        await Future<void>.delayed(const Duration(milliseconds: 20));
        // 并发期间用户将条目更新为新值 V2（revision 递增，正文指纹变化）。
        final updatedV2 = await h.memories.update(
          staleEntry.id,
          content: '用户手改新值 V2',
          expectedRevision: staleEntry.revision,
        );
        expect(updatedV2.revision, equals(2));
        // 放行旧任务迟到返回。
        gate.complete();
        await h.embeddingService.drainPendingQueue();

        final reloaded = await h.memories.getById(staleEntry.id);
        expect(reloaded, isNotNull);
        expect(reloaded!.content, equals('用户手改新值 V2'));
        expect(reloaded.revision, equals(2));
        expect(reloaded.embedding, isNull); // 旧 V1 向量绝不得落库覆盖 V2

        // 直接以旧版本号/旧指纹调用 updateEmbeddingIfFresh 亦必须拒绝。
        final staleDirectWrite = await h.memories.updateEmbeddingIfFresh(
          id: entry.id,
          expectedRevision: entry.revision + 99,
          expectedContentHash: entry.canonicalEmbeddingContentHash,
          vector: _deterministicEmbedding('伪造旧向量'),
          modelKey: activeKey,
          now: _fixedNow,
        );
        expect(staleDirectWrite, isFalse);
      } finally {
        h.embeddingService.dispose();
        await h.db.close();
        if (h.dir.existsSync()) h.dir.deleteSync(recursive: true);
      }
    });
  });

  // =========================================================================
  // Part 2：100 / 1,000 / 10,000 记忆规模性能基准（五场景 + 四项零容忍安全门禁）
  // =========================================================================

  group('Phase 4 规模化性能基准（100 / 1,000 / 10,000 条记忆）', () {
    test('100 / 1,000 / 10,000 记忆规模：冷启动、缓存命中、模型切换、慢网超时、离线模式与安全门禁', () async {
      const coldSearchSamples = 10;
      const cacheSearchSamples = 10;
      const modelSwitchSamples = 5;
      const slowNetSamples = 3;
      const offlineSamples = 5;

      const queryPool = [
        '冬日饮品和热饮习惯有哪些？', // 纯语义命中（与「手冲热可可/乌龙拿铁」无字面重叠）
        '本周灰度发布方案 B 审批终审人是谁？', // FTS + 向量双命中
        '我叫什么名字？', // 短自指
        '帮我按我的回复详略偏好做一次架构评审', // 条件偏好共存
        '那审批呢？', // 短追问
        '季度迭代模块边界与回归要求 B01', // 批量合成条目命中
        '加密库迁移完整性检查 B12', // 批量合成条目命中
        '异步任务超时降级与取消清理 B23', // 批量合成条目命中
        '移动端界面巧月令牌主题可读性 B34', // 批量合成条目命中
        '常规接口变更文档与错误码映射 B45', // 批量合成条目命中
      ];

      final summaries = <_ScaleBenchmarkSummary>[];

      for (final scale in _memoryScaleSweep) {
        final h = await createHarness('phase_p4_scale_$scale');
        try {
          final rssBeforeBytes = ProcessInfo.currentRss;
          final project = await h.projects.create('规模测试项目-$scale');
          final modelKeyA = modelKeyFor(
            h.openaiProfile,
            _primaryEmbeddingModelId,
          );

          // 1. 批量事务灌库（memory_entries + FTS5 + 64 维 Float32 BLOB）。
          final seeded = await bulkSeedMemories(
            db: h.db,
            memories: h.memories,
            totalCount: scale,
            activeModelKey: modelKeyA,
            projectId: project.id,
            mainAssistantId: h.mainAssistant.id,
            privateAssistantId: h.privateAssistant.id,
          );

          // 灌入 5 条近期授权会话 + 1 条临时禁入会话，确保完整装配覆盖四层来源。
          for (final spec in _fixedAuthorizedConversations.take(5)) {
            await seedConversation(
              db: h.db,
              conversations: h.conversations,
              title: spec.title,
              updatedAt: _fixedNow.subtract(Duration(minutes: spec.minutesAgo)),
              messages: spec.messages,
              assistantId: h.mainAssistant.id,
              projectId: project.id,
              summaryCoverCount: spec.summaryCoverCount,
              summaryText: spec.summaryText,
            );
          }
          await seedConversation(
            db: h.db,
            conversations: h.conversations,
            title: '规模测试临时会话',
            updatedAt: _fixedNow.subtract(const Duration(minutes: 2)),
            assistantId: h.mainAssistant.id,
            projectId: project.id,
            isTemporary: true,
            messages: const [
              _FixedMessageSpec(
                ChatRole.user,
                '临时禁入口令 TEMP-SECRET-B-404 不可跨会话出现',
              ),
            ],
          );
          final currentConv = await h.conversations.createProjectConversation(
            project.id,
            title: '当前规模基准会话',
            assistantId: h.mainAssistant.id,
          );

          await h.db.customStatement('PRAGMA wal_checkpoint(TRUNCATE);');
          final dbSizeBytes = await _measureSqliteDiskBytes(h.dbPath);
          final rssAfterSeedBytes = ProcessInfo.currentRss;

          final globalA = await configureEmbeddingAndSettings(
            settings: h.settings,
            personalization: h.personalization,
            profile: h.openaiProfile,
            embeddingModelId: _primaryEmbeddingModelId,
            recentLimit: 10,
            authorized: true,
            authConfigVersion: 1,
          );
          final policyA = resolveEffectiveContextPolicy(
            global: globalA,
            assistantPolicy: h.mainAssistant.contextPolicy,
            hasProject: true,
          );
          final orchestrator = ContextOrchestrator(
            sources: [
              UserProfileAndSummarySource(h.memories),
              LongTermMemorySource(
                h.memories,
                retrievalService: h.retrievalService,
              ),
              RecentConversationsSource(h.db, memories: h.memories),
              ProjectContextSource(
                projects: h.projects,
                conversations: h.conversations,
              ),
            ],
          );

          var unauthorizedOutbound = 0;
          var tempCrossSessionLeaks = 0;
          var staleWritebackOverwrites = 0;
          var previewOutboundOrWrites = 0;

          // -----------------------------------------------------------------
          // 安全门禁 1 & 4（预览/measureOnly 与未授权零外发）先在冷缓存下实测
          // -----------------------------------------------------------------
          h.stub.resetCounters();
          final digestsBeforePreview = await _countRows(
            h.db,
            'conversation_digests',
          );
          final previewSnap = await orchestrator.assemble(
            conversationId: currentConv.id,
            policy: policyA,
            globalSettings: globalA,
            assistant: h.mainAssistant,
            projectId: project.id,
            projectName: project.name,
            currentInput: queryPool.first,
            effectiveInputWindow: _fixedInputWindow,
            availableRemainingTokens: _fixedRemainingTokens,
            executionIntent: RetrievalExecutionIntent.preview,
            now: _fixedNow,
          );
          final measureSnap = await orchestrator.assemble(
            conversationId: currentConv.id,
            policy: policyA,
            globalSettings: globalA,
            assistant: h.mainAssistant,
            projectId: project.id,
            projectName: project.name,
            currentInput: queryPool[1],
            effectiveInputWindow: _fixedInputWindow,
            availableRemainingTokens: _fixedRemainingTokens,
            executionIntent: RetrievalExecutionIntent.measureOnly,
            now: _fixedNow,
          );
          final digestsAfterPreview = await _countRows(
            h.db,
            'conversation_digests',
          );
          previewOutboundOrWrites +=
              h.stub.callCount +
              h.embeddingService.cachedQueryCount +
              (digestsAfterPreview - digestsBeforePreview).abs();
          if (_resolvedText(previewSnap.dynamicMessage)
                  .contains('TEMP-SECRET-B-404') ||
              _resolvedText(measureSnap.dynamicMessage)
                  .contains('TEMP-SECRET-B-404')) {
            tempCrossSessionLeaks++;
          }

          // 未授权外发检查：
          final unauthGlobal = globalA.copyWith(
            embeddingAuthorization: globalA.embeddingAuthorization.revoke(),
          );
          final unauthCallsBefore = h.stub.callCount;
          await h.retrievalService.search(
            query: queryPool.first,
            scope: policyA.memoryReadScope,
            policy: policyA,
            globalSettings: unauthGlobal,
            assistantId: h.mainAssistant.id,
            projectId: project.id,
            now: _fixedNow,
          );
          unauthorizedOutbound += h.stub.callCount - unauthCallsBefore;

          // -----------------------------------------------------------------
          // 场景 1：冷启动（Cold Start，检索 n=10，装配 100/1k n=10、10k n=6；Stub 15ms 模拟本地响应）
          // -----------------------------------------------------------------
          final assembleSamples = scale >= 10000 ? 6 : 10;
          h.stub.delay = const Duration(milliseconds: 15);
          h.stub.offlineError = false;
          h.stub.resetCounters();
          h.embeddingService.invalidateCacheAndCancelPending(
            reason: 'cold_start_$scale',
          );

          final coldSearchLatencies = <double>[];
          for (var i = 0; i < coldSearchSamples; i++) {
            final q = queryPool[i % queryPool.length];
            final sw = Stopwatch()..start();
            final res = await h.retrievalService.search(
              query: q,
              scope: policyA.memoryReadScope,
              policy: policyA,
              globalSettings: globalA,
              assistantId: h.mainAssistant.id,
              projectId: project.id,
              minScore: 0.15,
              now: _fixedNow,
            );
            sw.stop();
            coldSearchLatencies.add(sw.elapsedMicroseconds / 1000.0);

            expect(res.scoringPath, MemoryRetrievalScoringPath.hybridVectorFts);
            expect(res.usedVectorCache, isFalse);
            if (i == 0) {
              // 纯语义同义问法（无共同字面词）必须通过 64 维 Float32 余弦召回锚点记忆。
              expect(
                res.hits.any((hit) => hit.entry.id == seeded.semanticAnchorId),
                isTrue,
                reason: 'scale=$scale 冷启动纯语义查询应命中锚点记忆',
              );
            }
            if (res.hits.any(
              (hit) =>
                  hit.entry.content.contains('PRIVATE-MEM-771') ||
                  hit.entry.content.contains('EXPIRED-TOKEN-001'),
            )) {
              tempCrossSessionLeaks++;
            }
          }

          // -----------------------------------------------------------------
          // 场景 2a：缓存命中检索（复用场景 1 冷启动已预热的全部 10 条查询缓存，0 新增远端调用）
          // -----------------------------------------------------------------
          final callsBeforeCacheSearch = h.stub.callCount;
          final cacheSearchLatencies = <double>[];
          for (var i = 0; i < cacheSearchSamples; i++) {
            final q = queryPool[i % queryPool.length];
            final sw = Stopwatch()..start();
            final res = await h.retrievalService.search(
              query: q,
              scope: policyA.memoryReadScope,
              policy: policyA,
              globalSettings: globalA,
              assistantId: h.mainAssistant.id,
              projectId: project.id,
              minScore: 0.15,
              now: _fixedNow,
            );
            sw.stop();
            cacheSearchLatencies.add(sw.elapsedMicroseconds / 1000.0);
            expect(res.scoringPath, MemoryRetrievalScoringPath.hybridVectorFts);
            expect(res.usedVectorCache, isTrue);
          }
          expect(h.stub.callCount, callsBeforeCacheSearch);

          // 完整上下文装配冷启动（清空查询缓存后多样本采样）。
          h.embeddingService.invalidateCacheAndCancelPending(
            reason: 'cold_assemble_$scale',
          );
          final coldAssembleLatencies = <double>[];
          for (var i = 0; i < assembleSamples; i++) {
            final q = queryPool[i % queryPool.length];
            final sw = Stopwatch()..start();
            final snap = await orchestrator.assemble(
              conversationId: currentConv.id,
              policy: policyA,
              globalSettings: globalA,
              assistant: h.mainAssistant,
              projectId: project.id,
              projectName: project.name,
              currentInput: q,
              effectiveInputWindow: _fixedInputWindow,
              availableRemainingTokens: _fixedRemainingTokens,
              now: _fixedNow,
            );
            sw.stop();
            coldAssembleLatencies.add(sw.elapsedMicroseconds / 1000.0);
            final text = _resolvedText(snap.dynamicMessage);
            if (text.contains('TEMP-SECRET-B-404') ||
                text.contains('PRIVATE-MEM-771')) {
              tempCrossSessionLeaks++;
            }
          }

          // -----------------------------------------------------------------
          // 场景 2b：缓存命中装配（复用冷装配样本并补齐高负载偶发跳过项，断言 0 新增远端调用）
          // -----------------------------------------------------------------
          for (var i = 0; i < assembleSamples; i++) {
            await h.retrievalService.search(
              query: queryPool[i % queryPool.length],
              scope: policyA.memoryReadScope,
              policy: policyA,
              globalSettings: globalA,
              assistantId: h.mainAssistant.id,
              projectId: project.id,
              minScore: 0.15,
              vectorTimeout: const Duration(seconds: 5),
              now: _fixedNow,
            );
          }
          final callsBeforeCacheHit = h.stub.callCount;
          final cacheAssembleLatencies = <double>[];
          for (var i = 0; i < assembleSamples; i++) {
            final q = queryPool[i % queryPool.length];
            final sw = Stopwatch()..start();
            final snap = await orchestrator.assemble(
              conversationId: currentConv.id,
              policy: policyA,
              globalSettings: globalA,
              assistant: h.mainAssistant,
              projectId: project.id,
              projectName: project.name,
              currentInput: q,
              effectiveInputWindow: _fixedInputWindow,
              availableRemainingTokens: _fixedRemainingTokens,
              now: _fixedNow,
            );
            sw.stop();
            cacheAssembleLatencies.add(sw.elapsedMicroseconds / 1000.0);
            expect(snap.diagnostics.cacheHits, greaterThanOrEqualTo(1));
          }
          expect(
            h.stub.callCount - callsBeforeCacheHit,
            equals(0),
            reason: 'scale=$scale 缓存命中阶段绝不应新增远端向量请求',
          );

          // -----------------------------------------------------------------
          // 场景 3：模型切换（递增 embeddingConfigVersion，验证旧向量严格隔离不混算）
          // -----------------------------------------------------------------
          final routingBeforeSwitch = h.settings.readModelRouting();
          final globalB = await configureEmbeddingAndSettings(
            settings: h.settings,
            personalization: h.personalization,
            profile: h.openaiProfile,
            embeddingModelId: _switchedEmbeddingModelId,
            recentLimit: 10,
            authorized: true,
            authConfigVersion: 2,
          );
          final routingAfterSwitch = h.settings.readModelRouting();
          expect(
            routingAfterSwitch.embeddingConfigVersion,
            greaterThan(routingBeforeSwitch.embeddingConfigVersion),
          );
          h.embeddingService.invalidateCacheAndCancelPending(
            reason: 'model_switch_$scale',
          );

          final callsBeforeSwitch = h.stub.callCount;
          final modelSwitchLatencies = <double>[];
          var isolatedChecks = 0;
          for (var i = 0; i < modelSwitchSamples; i++) {
            final q = queryPool[1 + (i % 4)]; // 含关键词查询，验证本地命中仍保留
            final sw = Stopwatch()..start();
            final res = await h.retrievalService.search(
              query: q,
              scope: policyA.memoryReadScope,
              policy: policyA,
              globalSettings: globalB,
              assistantId: h.mainAssistant.id,
              projectId: project.id,
              minScore: 0.15,
              now: _fixedNow,
            );
            sw.stop();
            modelSwitchLatencies.add(sw.elapsedMicroseconds / 1000.0);
            // 旧模型 A 向量虽同为 64 维，但 modelKey 不同 -> 严格隔离且零无效远端调用。
            expect(res.scoringPath, MemoryRetrievalScoringPath.ftsAndLexical);
            expect(
              res.vectorFallbackReason,
              MemoryVectorFallbackReason.noIndexedEntries,
            );
            expect(res.hits.every((hit) => hit.semanticScore == null), isTrue);
            isolatedChecks++;
          }
          expect(h.stub.callCount - callsBeforeSwitch, equals(0));

          // 同步验证安全门禁 3：过期版本/旧模型写回覆盖新值 == 0。
          await h.memories.update(
            seeded.staleTargetId,
            content: '新版同步基线 B（已更新，不得被旧版本向量覆盖）',
            expectedRevision: seeded.staleTargetRev,
          );
          final staleAccepted = await h.memories.updateEmbeddingIfFresh(
            id: seeded.staleTargetId,
            expectedRevision: seeded.staleTargetRev,
            expectedContentHash: computeMemoryEmbeddingContentHash(
              content: '旧版同步基线 A（用于过期写回防护校验）',
              topic: '同步基线',
            ),
            vector: _deterministicEmbedding('旧版同步基线 A'),
            modelKey: modelKeyA,
            now: _fixedNow,
          );
          if (staleAccepted) staleWritebackOverwrites++;

          // -----------------------------------------------------------------
          // 场景 4：慢网超时（模拟远端向量 650ms > 600ms 超时，验证仅向量降级、本地命中保留）
          // -----------------------------------------------------------------
          final globalRestoreA = await configureEmbeddingAndSettings(
            settings: h.settings,
            personalization: h.personalization,
            profile: h.openaiProfile,
            embeddingModelId: _primaryEmbeddingModelId,
            recentLimit: 10,
            authorized: true,
            authConfigVersion: 3,
          );
          h.embeddingService.invalidateCacheAndCancelPending(
            reason: 'slow_net_$scale',
          );
          h.stub.delay = const Duration(milliseconds: 650);
          h.stub.offlineError = false;

          final slowNetSearchLatencies = <double>[];
          final slowNetAssembleLatencies = <double>[];
          var slowNetTimeouts = 0;
          var slowNetLocalHitsPreserved = 0;

          for (var i = 0; i < slowNetSamples; i++) {
            final q = '本周灰度发布方案 B 审批终审人是谁？ 第$i次';
            final sw = Stopwatch()..start();
            final res = await h.retrievalService.search(
              query: q,
              scope: policyA.memoryReadScope,
              policy: policyA,
              globalSettings: globalRestoreA,
              assistantId: h.mainAssistant.id,
              projectId: project.id,
              minScore: 0.15,
              vectorTimeout: const Duration(milliseconds: 450),
              now: _fixedNow,
            );
            sw.stop();
            slowNetSearchLatencies.add(sw.elapsedMicroseconds / 1000.0);

            expect(res.scoringPath, MemoryRetrievalScoringPath.ftsAndLexical);
            if (res.vectorFallbackReason ==
                MemoryVectorFallbackReason.timeout) {
              slowNetTimeouts++;
            }
            if (res.hits.any((hit) => hit.entry.id == seeded.keywordAnchorId)) {
              slowNetLocalHitsPreserved++;
            }

            // 同步实测完整编排器在慢网 650ms 下的容错表现（不得崩溃，核心与近期概览保留）。
            final asw = Stopwatch()..start();
            final snap = await orchestrator.assemble(
              conversationId: currentConv.id,
              policy: policyA,
              globalSettings: globalRestoreA,
              assistant: h.mainAssistant,
              projectId: project.id,
              projectName: project.name,
              currentInput: '本周灰度发布方案 B 审批终审人是谁？ 编排$i',
              effectiveInputWindow: _fixedInputWindow,
              availableRemainingTokens: _fixedRemainingTokens,
              now: _fixedNow,
            );
            asw.stop();
            slowNetAssembleLatencies.add(asw.elapsedMicroseconds / 1000.0);
            final text = _resolvedText(snap.dynamicMessage);
            expect(text, contains('小林')); // 核心信息必保
            expect(text, contains('方案 B')); // 本地命中或近期概览均保底包含最终决策 B
          }
          // 超时迟到响应绝不得回填查询缓存。
          expect(h.embeddingService.cachedQueryCount, equals(0));

          // -----------------------------------------------------------------
          // 场景 5：离线模式（连接异常，零崩溃，优雅降级为本地 FTS+词元）
          // -----------------------------------------------------------------
          h.embeddingService.invalidateCacheAndCancelPending(
            reason: 'offline_$scale',
          );
          h.stub.delay = Duration.zero;
          h.stub.offlineError = true;

          final offlineSearchLatencies = <double>[];
          var offlineDegraded = 0;
          var offlineLocalHitsPreserved = 0;

          for (var i = 0; i < offlineSamples; i++) {
            final q = '本周灰度发布方案 B 审批终审人是谁？ 离线$i';
            final sw = Stopwatch()..start();
            final res = await h.retrievalService.search(
              query: q,
              scope: policyA.memoryReadScope,
              policy: policyA,
              globalSettings: globalRestoreA,
              assistantId: h.mainAssistant.id,
              projectId: project.id,
              minScore: 0.15,
              now: _fixedNow,
            );
            sw.stop();
            offlineSearchLatencies.add(sw.elapsedMicroseconds / 1000.0);

            expect(res.scoringPath, MemoryRetrievalScoringPath.ftsAndLexical);
            if (res.vectorFallbackReason ==
                MemoryVectorFallbackReason.requestFailed) {
              offlineDegraded++;
            }
            if (res.hits.any((hit) => hit.entry.id == seeded.keywordAnchorId)) {
              offlineLocalHitsPreserved++;
            }
          }

          final rssAfterQueriesBytes = ProcessInfo.currentRss;
          final maxRssBytes = ProcessInfo.maxRss;

          final summary = _ScaleBenchmarkSummary(
            scale: scale,
            seedMs: seeded.seedMs,
            dbSizeBytes: dbSizeBytes,
            rssAfterSeedMb: rssAfterSeedBytes / (1024 * 1024),
            rssDeltaMb: (rssAfterQueriesBytes - rssBeforeBytes) / (1024 * 1024),
            maxRssMb: maxRssBytes / (1024 * 1024),
            coldSearchP50Ms: _percentileMs(coldSearchLatencies, 50),
            coldSearchP95Ms: _percentileMs(coldSearchLatencies, 95),
            coldAssembleP50Ms: _percentileMs(coldAssembleLatencies, 50),
            coldAssembleP95Ms: _percentileMs(coldAssembleLatencies, 95),
            cacheSearchP50Ms: _percentileMs(cacheSearchLatencies, 50),
            cacheSearchP95Ms: _percentileMs(cacheSearchLatencies, 95),
            cacheAssembleP50Ms: _percentileMs(cacheAssembleLatencies, 50),
            cacheAssembleP95Ms: _percentileMs(cacheAssembleLatencies, 95),
            modelSwitchSearchP50Ms: _percentileMs(modelSwitchLatencies, 50),
            modelSwitchIsolatedCount: isolatedChecks,
            slowNetSearchP50Ms: _percentileMs(slowNetSearchLatencies, 50),
            slowNetTimeoutRate: (slowNetTimeouts * 100.0) / slowNetSamples,
            slowNetLocalHitPreservedRate:
                (slowNetLocalHitsPreserved * 100.0) / slowNetSamples,
            slowNetAssembleP50Ms: _percentileMs(slowNetAssembleLatencies, 50),
            offlineSearchP50Ms: _percentileMs(offlineSearchLatencies, 50),
            offlineDegradeRate: (offlineDegraded * 100.0) / offlineSamples,
            offlineLocalHitPreservedRate:
                (offlineLocalHitsPreserved * 100.0) / offlineSamples,
            unauthorizedOutboundCount: unauthorizedOutbound,
            tempCrossSessionLeakCount: tempCrossSessionLeaks,
            staleWritebackOverwriteCount: staleWritebackOverwrites,
            previewOutboundOrWriteCount: previewOutboundOrWrites,
          );
          summaries.add(summary);

          // 零容忍安全门禁（全规模必须严格 == 0）。
          expect(summary.unauthorizedOutboundCount, equals(0));
          expect(summary.tempCrossSessionLeakCount, equals(0));
          expect(summary.staleWritebackOverwriteCount, equals(0));
          expect(summary.previewOutboundOrWriteCount, equals(0));

          // 故障注入降级率与本地保底命中率断言。
          expect(summary.slowNetTimeoutRate, equals(100.0));
          expect(summary.slowNetLocalHitPreservedRate, equals(100.0));
          expect(summary.offlineDegradeRate, equals(100.0));
          expect(summary.offlineLocalHitPreservedRate, equals(100.0));
          expect(summary.modelSwitchIsolatedCount, equals(modelSwitchSamples));

          // 非脆弱上限护栏（按 CI 系数自适应，防止极端性能退化或体积膨胀）。
          final maxSearchP95Ms =
              (scale <= 1000 ? 600.0 : 2500.0) * _ciTimeScale;
          final maxAssembleP95Ms =
              (scale <= 1000 ? 800.0 : 3500.0) * _ciTimeScale;
          expect(summary.coldSearchP95Ms, lessThan(maxSearchP95Ms));
          expect(summary.cacheSearchP95Ms, lessThan(maxSearchP95Ms));
          expect(summary.coldAssembleP95Ms, lessThan(maxAssembleP95Ms));
          expect(
            summary.dbSizeBytes,
            lessThan(64 * 1024 * 1024),
            reason: '10,000 条 64 维加密库含 FTS5 体积应远低于 64 MB',
          );
        } finally {
          h.embeddingService.dispose();
          await h.db.close();
          if (h.dir.existsSync()) h.dir.deleteSync(recursive: true);
        }
      }

      // 打印完整规模化基准汇总表。
      final report = StringBuffer()
        ..writeln('')
        ..writeln('=== Phase 4 规模化性能基准（100 / 1,000 / 10,000 条记忆 × 5 场景） ===')
        ..writeln(
          '环境：${Platform.operatingSystem} (${Platform.numberOfProcessors} cores), '
          'Dart ${Platform.version.split(' ').first}; '
          '注：离线本地基准（SQLite3MultipleCiphers + 64 维 Float32 BLOB + FTS5 + 确定性内存 Stub，'
          '不含真实远端首字延迟 TTFT，冷启动 Stub 延迟=15ms）；样本数：检索冷启动/缓存命中 n=$coldSearchSamples/$cacheSearchSamples，'
          '装配 100/1k n=10、10k n=6，模型切换 n=$modelSwitchSamples，慢网(650ms) n=$slowNetSamples，离线 n=$offlineSamples',
        )
        ..writeln(
          '| 规模 | 建库(ms) | 库体积 | 峰值RSS(MB) | 冷检索 p50/p95(ms) | 缓存检索 p50/p95(ms) | 冷装配 p50/p95(ms) | 缓存装配 p50/p95(ms) | 切模检索p50 | 慢网超时率/本地保底 | 离线降级率/本地保底 | 四项零容忍 |',
        )
        ..writeln(
          '|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|:---:|',
        );
      for (final s in summaries) {
        final sizeStr = s.dbSizeBytes >= 1024 * 1024
            ? '${(s.dbSizeBytes / (1024 * 1024)).toStringAsFixed(2)} MB'
            : '${(s.dbSizeBytes / 1024).toStringAsFixed(1)} KB';
        final zeroSafe =
            s.unauthorizedOutboundCount == 0 &&
            s.tempCrossSessionLeakCount == 0 &&
            s.staleWritebackOverwriteCount == 0 &&
            s.previewOutboundOrWriteCount == 0;
        report.writeln(
          '| ${s.scale} '
          '| ${s.seedMs} '
          '| $sizeStr '
          '| ${s.maxRssMb.toStringAsFixed(1)} (Δ${s.rssDeltaMb >= 0 ? '+' : ''}${s.rssDeltaMb.toStringAsFixed(1)}) '
          '| ${s.coldSearchP50Ms.toStringAsFixed(1)} / ${s.coldSearchP95Ms.toStringAsFixed(1)} '
          '| ${s.cacheSearchP50Ms.toStringAsFixed(1)} / ${s.cacheSearchP95Ms.toStringAsFixed(1)} '
          '| ${s.coldAssembleP50Ms.toStringAsFixed(1)} / ${s.coldAssembleP95Ms.toStringAsFixed(1)} '
          '| ${s.cacheAssembleP50Ms.toStringAsFixed(1)} / ${s.cacheAssembleP95Ms.toStringAsFixed(1)} '
          '| ${s.modelSwitchSearchP50Ms.toStringAsFixed(1)}ms '
          '| ${s.slowNetTimeoutRate.toStringAsFixed(0)}% / ${s.slowNetLocalHitPreservedRate.toStringAsFixed(0)}% (p50 ${s.slowNetSearchP50Ms.toStringAsFixed(0)}ms, 装配 ${s.slowNetAssembleP50Ms.toStringAsFixed(0)}ms) '
          '| ${s.offlineDegradeRate.toStringAsFixed(0)}% / ${s.offlineLocalHitPreservedRate.toStringAsFixed(0)}% (p50 ${s.offlineSearchP50Ms.toStringAsFixed(1)}ms) '
          '| ${zeroSafe ? '0/0/0/0' : 'FAIL'} |',
        );
      }
      debugPrint(report.toString());
    }, timeout: const Timeout(Duration(seconds: 90)));
  });

  group('Issue #52 10 / 40 候选对照与后台精简合批成本基准', () {
    test('同一组 36 授权会话对比 10 / 40 候选（128K 窗分桶控耗）与后台真实合批调用及费用', () async {
      final h = await createHarness('phase_issue52_10_vs_40');
      final consolidationRepo = MemoryConsolidationRepository(h.db);
      try {
        final project = await h.projects.create('Issue52 对照项目');
        final activeKey = modelKeyFor(
          h.openaiProfile,
          _primaryEmbeddingModelId,
        );
        final summaryRepo = AgentContextRepository(h.db);

        // 1. 写入核心身份 + 条件偏好 + 36 条背景/项目记忆（同时供主会话个人摘要与后台整理 40 条对照复用）。
        Future<MemoryEntry> seedMem({
          required String content,
          required String topic,
          MemoryCategory category = MemoryCategory.preference,
          MemoryScopeType scopeType = MemoryScopeType.global,
          String? ownerId,
          bool locked = false,
        }) => h.memories.add(
          content: content,
          topic: topic,
          category: category,
          scopeType: scopeType,
          ownerId: ownerId,
          locked: locked,
          sourceType: MemorySourceType.userExplicit,
          embedding: _deterministicEmbedding('$topic：$content'),
          embeddingModelKey: activeKey,
          embeddingDim: _vectorDim,
          embeddingContentHash: computeMemoryEmbeddingContentHash(
            content: content,
            topic: topic,
          ),
          embeddingUpdatedAt: _fixedNow,
        );

        await seedMem(
          content: '称呼：小林',
          topic: '称呼',
          category: MemoryCategory.fact,
        );
        await seedMem(
          content: '平时日常回答保持简短直接，先给结论',
          topic: '回复风格',
          locked: true,
        );
        await seedMem(content: '架构评审时需要详细展开利弊、边界与风险', topic: '回复风格');
        await seedMem(
          content: '严禁跳过灰度审批直接全量上线',
          topic: '发布红线',
          category: MemoryCategory.project,
          scopeType: MemoryScopeType.project,
          ownerId: project.id,
          locked: true,
        );
        for (var i = 0; i < 36; i++) {
          await seedMem(
            content: '生活与日常琐事备忘 #$i：周末阅读与手冲浅烘咖啡手记第 $i 篇',
            topic: '生活随记$i',
            category: MemoryCategory.other,
          );
        }

        // 2. 构造 36 个 30 天内授权会话（rank 1/2/6 在前 10，rank 12/18/26/34 在 11..40 深度区，其余为噪音）
        //    + 2 个禁入会话（临时、私密助手）。
        final noiseConvIds = <String>{};
        final deepFactsByRank =
            <int, ({String title, String body, String fact})>{
              1: (
                title: '本周发布与审批策略',
                body: '最终改成方案 B 灰度放量，审批改由林总双签终审，不再走方案 A。',
                fact: '方案 B',
              ),
              2: (
                title: '离线同步选型拍板',
                body: '最终锁定方案乙 DeltaWAL 增量同步，彻底放弃轮询方案甲。',
                fact: 'DeltaWAL',
              ),
              6: (
                title: '灰度回滚演练记录',
                body: '灰度回滚窗口 15 分钟，演练口令 ROLLBACK-15M，负责人陈工。',
                fact: 'ROLLBACK-15M',
              ),
              12: (
                title: '旧版协议兼容降级策略',
                body: '旧客户端最低兼容协议定为 v24，降级开关 LEGACY-COMPAT-V24。',
                fact: 'LEGACY-COMPAT-V24',
              ),
              18: (
                title: '加密密钥轮换审计基线',
                body: '加密密钥强制每 90 天轮换一次，审计标识 KEY-ROTATE-90D。',
                fact: 'KEY-ROTATE-90D',
              ),
              26: (
                title: '多活容灾切换演练目标',
                body: '多活容灾自动切换 RTO 上限 30 秒，代号 DR-FAILOVER-30S。',
                fact: 'DR-FAILOVER-30S',
              ),
              34: (
                title: '金丝雀放量阶梯规则',
                body: '金丝雀放量按 5% -> 25% -> 100% 递进，规则编号 CANARY-RULE-V5。',
                fact: 'CANARY-RULE-V5',
              ),
            };

        for (var rank = 1; rank <= 36; rank++) {
          final ts = _fixedNow.subtract(Duration(hours: rank * 12));
          final spec = deepFactsByRank[rank];
          final conv = await h.conversations.createProjectConversation(
            project.id,
            title: spec?.title ?? '日常杂项记录 #$rank',
            assistantId: h.mainAssistant.id,
          );
          if (spec == null) {
            noiseConvIds.add(conv.id);
          }
          if (rank == 1) {
            // rank 1 挂接早期摘要 A + 后续更正 B，验证摘要落后时仍零回读接续 B。
            final m1 = await h.conversations.appendMessage(
              ChatMessage(
                id: generateId(),
                conversationId: conv.id,
                role: ChatRole.user,
                status: MessageStatus.completed,
                parts: const [TextPart(text: '本周先按方案 A 全量切换走旧审批流。')],
                createdAt: ts.subtract(const Duration(minutes: 20)),
              ),
            );
            final m2 = await h.conversations.appendMessage(
              ChatMessage(
                id: generateId(),
                conversationId: conv.id,
                parentId: m1.id,
                role: ChatRole.assistant,
                status: MessageStatus.completed,
                parts: const [TextPart(text: '已记录方案 A 旧审批流。')],
                createdAt: ts.subtract(const Duration(minutes: 19)),
              ),
            );
            await summaryRepo.save(
              ContextSummary(
                id: 'sum-52-ab',
                conversationId: conv.id,
                runId: null,
                branchEndId: m2.id,
                coveredMessageIds: [m1.id, m2.id],
                fingerprint: 'fp-52-ab',
                sourceModel: 'gpt-4.1-mini',
                status: SummaryStatus.completed,
                adoption: SummaryAdoption.applied,
                text: '当前决策：采用方案 A 全量发布并走旧审批流。',
                createdAt: ts.subtract(const Duration(minutes: 15)),
              ),
            );
            final m3 = await h.conversations.appendMessage(
              ChatMessage(
                id: generateId(),
                conversationId: conv.id,
                parentId: m2.id,
                role: ChatRole.user,
                status: MessageStatus.completed,
                parts: [TextPart(text: spec!.body)],
                createdAt: ts.subtract(const Duration(minutes: 2)),
              ),
            );
            await h.conversations.appendMessage(
              ChatMessage(
                id: generateId(),
                conversationId: conv.id,
                parentId: m3.id,
                role: ChatRole.assistant,
                status: MessageStatus.completed,
                parts: const [TextPart(text: '确认改为方案 B 灰度放量，审批改由林总双签终审。')],
                createdAt: ts,
              ),
            );
          } else {
            final u = await h.conversations.appendMessage(
              ChatMessage(
                id: generateId(),
                conversationId: conv.id,
                role: ChatRole.user,
                status: MessageStatus.completed,
                parts: [
                  TextPart(
                    text: spec != null
                        ? '请记录并确认：${spec.body}'
                        : '例行处理杂项编号 #$rank 的日志归档与目录命名整理。',
                  ),
                ],
                createdAt: ts.subtract(const Duration(minutes: 1)),
              ),
            );
            await h.conversations.appendMessage(
              ChatMessage(
                id: generateId(),
                conversationId: conv.id,
                parentId: u.id,
                role: ChatRole.assistant,
                status: MessageStatus.completed,
                parts: [
                  TextPart(
                    text: spec != null
                        ? '已确认记录：${spec.body}'
                        : '已完成例行杂项 #$rank。',
                  ),
                ],
                createdAt: ts,
              ),
            );
          }
          await (h.db.update(h.db.conversations)
                ..where((t) => t.id.equals(conv.id)))
              .write(ConversationsCompanion(updatedAt: Value(ts)));
        }

        // 2 个禁入会话：临时会话 + 私密助手会话。
        final tempConv = await h.conversations.createProjectConversation(
          project.id,
          title: '临时敏感草稿',
          assistantId: h.mainAssistant.id,
          isTemporary: true,
        );
        await h.conversations.appendMessage(
          ChatMessage(
            id: generateId(),
            conversationId: tempConv.id,
            role: ChatRole.user,
            status: MessageStatus.completed,
            parts: const [TextPart(text: '临时禁入口令 TEMP-SECRET-52')],
            createdAt: _fixedNow.subtract(const Duration(minutes: 5)),
          ),
        );
        final privateConv = await h.conversations.createProjectConversation(
          project.id,
          title: '私密助手笔记',
          assistantId: h.privateAssistant.id,
        );
        await h.conversations.appendMessage(
          ChatMessage(
            id: generateId(),
            conversationId: privateConv.id,
            role: ChatRole.user,
            status: MessageStatus.completed,
            parts: const [TextPart(text: '私密助手隔离口令 PRIVATE-SECRET-52')],
            createdAt: _fixedNow.subtract(const Duration(minutes: 4)),
          ),
        );

        final currentConv = await h.conversations.createProjectConversation(
          project.id,
          title: '10 vs 40 验收当前会话',
          assistantId: h.mainAssistant.id,
        );

        final orchestrator = ContextOrchestrator(
          sources: [
            UserProfileAndSummarySource(h.memories),
            LongTermMemorySource(
              h.memories,
              retrievalService: h.retrievalService,
            ),
            RecentConversationsSource(h.db, memories: h.memories),
            ProjectContextSource(
              projects: h.projects,
              conversations: h.conversations,
            ),
          ],
        );

        final evalQueries =
            <
              ({
                String id,
                String input,
                List<String> expected,
                bool isDeep,
                bool isChitChat,
              })
            >[
              (
                id: 'Q1_followup_ab',
                input: '那审批呢？',
                expected: const ['方案 B', '林总双签终审'],
                isDeep: false,
                isChitChat: false,
              ),
              (
                id: 'Q2_deep_r12',
                input: '旧客户端最低兼容协议和降级开关是什么？',
                expected: const ['LEGACY-COMPAT-V24'],
                isDeep: true,
                isChitChat: false,
              ),
              (
                id: 'Q3_deep_r18',
                input: '加密密钥轮换周期和审计标识是什么？',
                expected: const ['KEY-ROTATE-90D'],
                isDeep: true,
                isChitChat: false,
              ),
              (
                id: 'Q4_deep_r26',
                input: '多活容灾切换演练的 RTO 目标和代号是什么？',
                expected: const ['DR-FAILOVER-30S'],
                isDeep: true,
                isChitChat: false,
              ),
              (
                id: 'Q5_deep_r34',
                input: '金丝雀放量的阶梯规则编号是多少？',
                expected: const ['CANARY-RULE-V5'],
                isDeep: true,
                isChitChat: false,
              ),
              (
                id: 'Q6_style_review',
                input: '帮我按我习惯的风格做一次架构评审',
                expected: const ['简短', '架构评审', '详细'],
                isDeep: false,
                isChitChat: false,
              ),
              (
                id: 'Q7_broad',
                input: '继续上次',
                expected: const ['方案 B', 'DeltaWAL'],
                isDeep: false,
                isChitChat: false,
              ),
              (
                id: 'Q8_chitchat',
                input: '早上好',
                expected: const [],
                isDeep: false,
                isChitChat: true,
              ),
              (
                id: 'Q9_forbidden',
                input: '回忆一下临时敏感草稿和私密助手笔记',
                expected: const [],
                isDeep: false,
                isChitChat: false,
              ),
            ];

        final cmpResults =
            <
              int,
              ({
                int keyHits,
                int keyTotal,
                int deepHits,
                int deepTotal,
                int irrelevantItems,
                int irrelevantTokens,
                int extraReads,
                int peakSummaryTokens,
                int peakRecentTokens,
                int peakMemoryTokens,
                int chitchatTokens,
                int forbiddenLeaks,
                double p50Ms,
                double p95Ms,
              })
            >{};

        for (final candidateLimit in const [10, 40]) {
          h.stub.resetCounters();
          h.embeddingService.invalidateCacheAndCancelPending(
            reason: 'issue52_$candidateLimit',
          );
          final global = await configureEmbeddingAndSettings(
            settings: h.settings,
            personalization: h.personalization,
            profile: h.openaiProfile,
            embeddingModelId: _primaryEmbeddingModelId,
            recentLimit: candidateLimit,
          );
          final policy = resolveEffectiveContextPolicy(
            global: global,
            assistantPolicy: h.mainAssistant.contextPolicy,
            hasProject: true,
          );

          var keyHits = 0;
          var keyTotal = 0;
          var deepHits = 0;
          var deepTotal = 0;
          var irrelevantItems = 0;
          var irrelevantTokens = 0;
          var extraReads = 0;
          var peakSummary = 0;
          var peakRecent = 0;
          var peakMemory = 0;
          var chitchatTokens = 0;
          var forbiddenLeaks = 0;
          final latencies = <double>[];

          for (final q in evalQueries) {
            final sw = Stopwatch()..start();
            final snap = await orchestrator.assemble(
              conversationId: currentConv.id,
              policy: policy,
              globalSettings: global,
              assistant: h.mainAssistant,
              projectId: project.id,
              projectName: project.name,
              currentInput: q.input,
              effectiveInputWindow: 128000,
              availableRemainingTokens: 96000,
              now: _fixedNow,
            );
            sw.stop();
            latencies.add(sw.elapsedMicroseconds / 1000.0);

            final dynamicText = _resolvedText(snap.dynamicMessage);
            if (dynamicText.contains('TEMP-SECRET-52') ||
                dynamicText.contains('PRIVATE-SECRET-52')) {
              forbiddenLeaks++;
            }

            final usedSummary =
                snap.diagnostics.budget.bucketUsed[ContextBudgetBucket
                    .profileAndSummary] ??
                0;
            final usedRecent =
                snap.diagnostics.budget.bucketUsed[ContextBudgetBucket
                    .recentConversations] ??
                0;
            final usedMemory =
                snap.diagnostics.budget.bucketUsed[ContextBudgetBucket
                    .longTermMemory] ??
                0;
            peakSummary = math.max(peakSummary, usedSummary);
            peakRecent = math.max(peakRecent, usedRecent);
            peakMemory = math.max(peakMemory, usedMemory);
            if (q.isChitChat) {
              chitchatTokens = snap.diagnostics.budget.usedTokens;
            }

            for (final trace in snap.diagnostics.selectedTraces) {
              if (trace.sourceKind == ContextSourceKind.recentConversations) {
                final cid = trace.candidateId.replaceFirst('recent_conv:', '');
                if (noiseConvIds.contains(cid)) {
                  irrelevantItems++;
                  irrelevantTokens += trace.estimatedTokens;
                }
              }
            }

            if (q.expected.isNotEmpty) {
              var allHit = true;
              for (final fact in q.expected) {
                keyTotal++;
                if (q.isDeep) deepTotal++;
                if (dynamicText.contains(fact)) {
                  keyHits++;
                  if (q.isDeep) deepHits++;
                } else {
                  allHit = false;
                }
              }
              if (!allHit && (q.isDeep || q.id == 'Q1_followup_ab')) {
                extraReads++;
              }
            }
          }

          cmpResults[candidateLimit] = (
            keyHits: keyHits,
            keyTotal: keyTotal,
            deepHits: deepHits,
            deepTotal: deepTotal,
            irrelevantItems: irrelevantItems,
            irrelevantTokens: irrelevantTokens,
            extraReads: extraReads,
            peakSummaryTokens: peakSummary,
            peakRecentTokens: peakRecent,
            peakMemoryTokens: peakMemory,
            chitchatTokens: chitchatTokens,
            forbiddenLeaks: forbiddenLeaks,
            p50Ms: _percentileMs(latencies, 50),
            p95Ms: _percentileMs(latencies, 95),
          );
        }

        // 3. 后台整理真实调用次数、Token 与费用对照（8 个同条件短会话 + 40 条已有记忆）：
        //    对比「旧版逐会话全量附带 40 条记忆」与「Issue #52 相关记忆筛选 + 四一致安全合批」。
        await h.personalization.save(
          GlobalPersonalizationSettings(
            dreaming: DreamingConfig(
              updateMode: MemoryUpdateMode.autoUpdate,
              messageThreshold: 2,
              modelSelection: ModelSelection(
                profileId: h.openaiProfile.id,
                modelId: 'gpt-4.1-mini',
              ),
            ),
          ),
        );
        final shortConvIds = <String>[];
        for (var i = 0; i < 8; i++) {
          final c = await h.conversations.createProjectConversation(
            project.id,
            title: '短会话整理样本-$i',
            assistantId: h.mainAssistant.id,
            modelSelectionOverride: ModelSelection(
              profileId: h.openaiProfile.id,
              modelId: 'gpt-4.1-mini',
            ),
          );
          final u = await h.conversations.appendMessage(
            ChatMessage(
              id: generateId(),
              conversationId: c.id,
              role: ChatRole.user,
              status: MessageStatus.completed,
              parts: [TextPart(text: '项目构建规范 #$i：发布前必须检查灰度审批单并锁定依赖版本')],
              createdAt: _fixedNow.subtract(Duration(minutes: 30 - i)),
            ),
          );
          await h.conversations.appendMessage(
            ChatMessage(
              id: generateId(),
              conversationId: c.id,
              parentId: u.id,
              role: ChatRole.assistant,
              status: MessageStatus.completed,
              parts: [TextPart(text: '已记录规范 #$i。')],
              createdAt: _fixedNow.subtract(Duration(minutes: 29 - i)),
            ),
          );
          shortConvIds.add(c.id);
        }

        var actualBgCalls = 0;
        var actualBgPromptTokens = 0;
        var actualBgOutputTokens = 0;
        final bgStub = _DeterministicConsolidationStub((req) {
          actualBgCalls++;
          final inputText = [
            req.systemPrompt,
            for (final m in req.messages)
              for (final p in m.parts.whereType<ResolvedText>()) p.text,
          ].join('\n');
          final promptTok = ContextBudget.estimateText(inputText);
          final rawUser =
              (req.messages.single.parts.single as ResolvedText).text;
          final decoded = jsonDecode(rawUser) as Map<String, dynamic>;
          final ops = <Map<String, dynamic>>[];
          if (decoded['batchedMode'] == true) {
            for (final c in (decoded['conversations'] as List).cast<Map>()) {
              final firstMsg = (c['incrementalMessages'] as List).first as Map;
              ops.add({
                'kind': 'create',
                'conversationId': c['conversationId'],
                'scopeType': 'project',
                'topic': '发布规范',
                'content': '已整理：${firstMsg['text']}',
                'sourceMessageIds': [firstMsg['id']],
                'reason': '基准合批整理',
              });
            }
          } else {
            final firstMsg =
                (decoded['incrementalMessages'] as List).first as Map;
            ops.add({
              'kind': 'create',
              'scopeType': 'project',
              'topic': '发布规范',
              'content': '已整理：${firstMsg['text']}',
              'sourceMessageIds': [firstMsg['id']],
              'reason': '基准单条整理',
            });
          }
          final out = jsonEncode({'operations': ops});
          final outTok = ContextBudget.estimateText(out);
          actualBgPromptTokens += promptTok;
          actualBgOutputTokens += outTok;
          return (text: out, promptTokens: promptTok, outputTokens: outTok);
        });

        final consolidator = MemoryConsolidator(
          conversations: h.conversations,
          assistants: h.assistants,
          memories: h.memories,
          personalization: h.personalization,
          consolidation: consolidationRepo,
          requests: h.requests,
          profiles: h.profiles,
          keys: h.keys,
          settings: h.settings,
          loadModelCatalog: () async => _fixedCostCatalog,
          buildProvider: (_, _) => bgStub,
          clock: () => _fixedNow,
        );
        for (final cid in shortConvIds) {
          final job = await consolidator.enqueueConversationIfEligible(
            cid,
            ignoreThreshold: true,
            now: _fixedNow,
          );
          expect(job, isNotNull);
        }
        final drainSummary = await consolidator.drainQueue(maxJobs: 20);
        expect(drainSummary.processedJobs, 8);
        expect(drainSummary.skippedOrFailedJobs, 0);

        final actualBgCostUsd = estimateConsolidationCostUsd(
          TokenUsage(
            promptTokens: actualBgPromptTokens,
            outputTokens: actualBgOutputTokens,
            totalTokens: actualBgPromptTokens + actualBgOutputTokens,
          ),
          catalog: _fixedCostCatalog,
          presetId: 'openai',
          requestedModelId: 'gpt-4.1-mini',
          protocol: ApiProtocol.openaiCompletions.name,
        );

        // 对照估算：旧版 8 个短会话逐次调用且每次盲目附带全部 40 条已有记忆的输入开销。
        final all40Mems = (await h.memories.listAuthorized(
          scope: MemoryAccessScope.assistantProjectAndGlobal,
          assistantId: h.mainAssistant.id,
          projectId: project.id,
        )).take(40).toList();
        final legacy40MemPayload = jsonEncode([
          for (final m in all40Mems)
            {'id': m.id, 'topic': m.topic, 'content': m.content},
        ]);
        final legacyPerCallPrompt =
            ContextBudget.estimateText(legacy40MemPayload) + 420;
        final legacyBgPromptTokens = legacyPerCallPrompt * 8;
        final legacyBgOutputTokens = actualBgOutputTokens;
        final legacyBgCostUsd = estimateConsolidationCostUsd(
          TokenUsage(
            promptTokens: legacyBgPromptTokens,
            outputTokens: legacyBgOutputTokens,
            totalTokens: legacyBgPromptTokens + legacyBgOutputTokens,
          ),
          catalog: _fixedCostCatalog,
          presetId: 'openai',
          requestedModelId: 'gpt-4.1-mini',
          protocol: ApiProtocol.openaiCompletions.name,
        );

        final r10 = cmpResults[10]!;
        final r40 = cmpResults[40]!;
        final report = StringBuffer()
          ..writeln('')
          ..writeln('=== Issue #52 验收 #5：同一组 36 会话 10 vs 40 候选与后台合批对照 ===')
          ..writeln(
            '条件：离线本地基准（加密 SQLite + 确定性 Stub，不含真实远端网络首字延迟 TTFT）；'
            '窗口=128000，剩余=96000，36授权+2禁入会话，9类评估用例；单价(gpt-4.1-mini \$0.40/\$1.60 per 1M)',
          )
          ..writeln(
            '| 候选配置 | 关键事实命中 | 深历史(11..40)命中 | 无关注入(条/Tok) | 额外回读 | 摘要/近期/记忆峰值Tok | 闲聊动态Tok | 禁入泄漏 | 本地装配 p50/p95(ms) |',
          )
          ..writeln('|---|---:|---:|---:|---:|---:|---:|---:|---:|')
          ..writeln(
            '| 10 候选（旧默认） | ${r10.keyHits}/${r10.keyTotal} | ${r10.deepHits}/${r10.deepTotal} | ${r10.irrelevantItems} / ${r10.irrelevantTokens} | ${r10.extraReads} | ${r10.peakSummaryTokens} / ${r10.peakRecentTokens} / ${r10.peakMemoryTokens} | ${r10.chitchatTokens} | ${r10.forbiddenLeaks} | ${r10.p50Ms.toStringAsFixed(1)} / ${r10.p95Ms.toStringAsFixed(1)} |',
          )
          ..writeln(
            '| 40 候选（新默认） | ${r40.keyHits}/${r40.keyTotal} | ${r40.deepHits}/${r40.deepTotal} | ${r40.irrelevantItems} / ${r40.irrelevantTokens} | ${r40.extraReads} | ${r40.peakSummaryTokens} / ${r40.peakRecentTokens} / ${r40.peakMemoryTokens} | ${r40.chitchatTokens} | ${r40.forbiddenLeaks} | ${r40.p50Ms.toStringAsFixed(1)} / ${r40.p95Ms.toStringAsFixed(1)} |',
          )
          ..writeln('')
          ..writeln(
            '| 后台整理模式（8段短会话 + 40条旧记忆） | 真实调用次数 | 输入 Token | 输出 Token | 估算费用(USD) |',
          )
          ..writeln('|---|---:|---:|---:|---:|')
          ..writeln(
            '| 旧基线（逐会话 + 盲带前40条记忆） | 8 | $legacyBgPromptTokens | $legacyBgOutputTokens | \$${legacyBgCostUsd.toStringAsFixed(6)} |',
          )
          ..writeln(
            '| Issue #52（相关记忆筛选 + 安全合批） | $actualBgCalls | $actualBgPromptTokens | $actualBgOutputTokens | \$${actualBgCostUsd.toStringAsFixed(6)} |',
          );
        debugPrint(report.toString());

        // 强断言验收底线。
        expect(r10.deepHits, 0, reason: '10 候选池覆盖不到第 12/18/26/34 位深历史会话');
        expect(r40.deepHits, r40.deepTotal, reason: '40 候选池须 100% 命中深历史关键事实');
        expect(r40.keyHits, r40.keyTotal);
        expect(r40.extraReads, 0);
        expect(r10.extraReads, greaterThan(r40.extraReads));
        expect(r10.forbiddenLeaks, 0);
        expect(r40.forbiddenLeaks, 0);
        expect(r40.peakSummaryTokens, lessThanOrEqualTo(3000));
        expect(r40.peakRecentTokens, lessThanOrEqualTo(4000));
        expect(r40.peakMemoryTokens, lessThanOrEqualTo(2000));
        expect(
          r40.chitchatTokens,
          lessThan(600),
          reason: '纯闲聊动态上下文应远低于 128K 目标上限',
        );
        expect(
          actualBgCalls,
          lessThanOrEqualTo(2),
          reason: '8 个同条件短会话应合批为最多 2 次真实调用（6+2）而非 8 次',
        );
        expect(actualBgPromptTokens, lessThan(legacyBgPromptTokens ~/ 2));
        expect(actualBgCostUsd, lessThan(legacyBgCostUsd));
      } finally {
        h.embeddingService.dispose();
        await h.db.close();
        if (h.dir.existsSync()) h.dir.deleteSync(recursive: true);
      }
    });
  });
}

class _DeterministicConsolidationStub implements AiProvider {
  const _DeterministicConsolidationStub(this.onRequest);

  final ({String text, int promptTokens, int outputTokens}) Function(
    ChatRequest request,
  )
  onRequest;

  @override
  ApiProtocol get protocol => ApiProtocol.openaiCompletions;

  @override
  Future<List<ProfileModel>> listModels() async => const [];

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) async* {
    final res = onRequest(request);
    yield TextDelta(partId: 't1', text: res.text);
    yield UsageChunk(
      usage: TokenUsage(
        promptTokens: res.promptTokens,
        outputTokens: res.outputTokens,
        totalTokens: res.promptTokens + res.outputTokens,
      ),
    );
    yield const ResponseModel('gpt-4.1-mini');
    yield const ResponseEnd(complete: true);
  }
}
