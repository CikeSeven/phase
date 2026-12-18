import '../../data/models/chat_message.dart';
import '../../data/models/message_part.dart';
import '../../data/models/writing_block.dart';
import '../../data/repositories/writing_block_repository.dart';

/// 当前分支上可供关联的可编辑文案块候选。
class WritingBlockCandidate {
  const WritingBlockCandidate({
    required this.conversationId,
    required this.branchId,
    required this.messageId,
    required this.part,
    required this.record,
    required this.effectiveContent,
    required this.hasLocalEdits,
    required this.isLatestOnBranch,
    required this.updatedAt,
  });

  final String conversationId;
  final String branchId;
  final String messageId;
  final WritingBlockPart part;
  final WritingBlockStateRecord? record;
  final String effectiveContent;
  final bool hasLocalEdits;
  final bool isLatestOnBranch;
  final DateTime updatedAt;

  String get blockId => part.blockId;
  String get draftId => part.draftId;
  String get displayTitle => part.title.trim().isNotEmpty
      ? part.title.trim()
      : _kindFallbackLabel(part.kind);
  String get activeVersionId => record?.activeVersionId ?? 'v${part.revision}';
  String get compositeKey => WritingBlockRepository.stateMapKey(
    messageId: messageId,
    blockId: blockId,
  );

  WritingBlockTargetRef toTargetRef() => WritingBlockTargetRef(
    conversationId: conversationId,
    branchId: branchId,
    messageId: messageId,
    blockId: blockId,
    draftId: draftId,
    title: displayTitle,
    selectedVersionId: activeVersionId,
  );

  static String _kindFallbackLabel(String kind) => switch (kind) {
    'issue' => 'Issue 草稿',
    'email' => '邮件草稿',
    'article' => '文章草稿',
    'reply' => '回复草稿',
    _ => '文案草稿',
  };
}

/// 关联草稿判定状态。
enum WritingBlockPerceptionStatus {
  /// 无可关联草稿或当前输入明显是无关新话题。
  none,

  /// 用户点击「继续润色」或手动选定了目标。
  manualSelected,

  /// 规则匹配命中唯一候选（改写口令 / 标题提及 / 刚刚手改）。
  autoSelected,

  /// 存在多个合理候选，提示用户点选确认目标。
  ambiguous,
}

/// 关联草稿评估输出（纯本地确定性规则，零额外模型请求）。
class WritingBlockPerceptionResult {
  const WritingBlockPerceptionResult({
    required this.status,
    this.selected,
    this.candidates = const [],
    this.reason = '',
  });

  static const empty = WritingBlockPerceptionResult(
    status: WritingBlockPerceptionStatus.none,
  );

  final WritingBlockPerceptionStatus status;
  final WritingBlockCandidate? selected;
  final List<WritingBlockCandidate> candidates;
  final String reason;

  bool get isVisible => status != WritingBlockPerceptionStatus.none;
  bool get hasSelected => selected != null;
}

/// 文案块纯规则感知引擎（驱动输入栏「关联草稿」芯片）。
///
/// 职责边界：
/// - 输入：当前分支消息、持久化文案状态、用户手动绑定/排除态与当前输入草稿
/// - 输出：[WritingBlockPerceptionResult]
/// - 副作用：无（不调用模型、不读写磁盘）
abstract final class WritingBlockPerceptionEngine {
  static final _polishCuePattern = RegExp(
    r'(润色|改写|改一下|改短|缩短|精简|精炼|简洁|更正式|更克制|更自然|口语化|书面化|语气|标题|重拟|重写|扩写|补充|调整|删掉|去掉|换成|翻译成|改成|草稿|这段|这篇|这封|上面这|刚才那|版本号|polish|rewrite|shorter|concise|formal|tone|draft|revise)',
    caseSensitive: false,
  );

  /// 从当前分支提取全部已就绪的可编辑文案块候选（按时间倒序，最新在前）。
  static List<WritingBlockCandidate> collectCandidates({
    required String conversationId,
    required String branchId,
    required List<ChatMessage> branchMessages,
    required Map<String, WritingBlockStateRecord> states,
  }) {
    final collected = <WritingBlockCandidate>[];
    for (var i = branchMessages.length - 1; i >= 0; i--) {
      final msg = branchMessages[i];
      if (msg.role != ChatRole.assistant) continue;
      for (var p = msg.parts.length - 1; p >= 0; p--) {
        final part = msg.parts[p];
        if (part is! WritingBlockPart) continue;
        if (part.status == WritingBlockStatus.streaming ||
            part.status == WritingBlockStatus.invalid) {
          continue;
        }
        final key = WritingBlockRepository.stateMapKey(
          messageId: msg.id,
          blockId: part.blockId,
        );
        final record = states[key];
        final effective =
            record?.effectiveContent(part.content) ?? part.content;
        if (effective.trim().isEmpty) continue;
        collected.add(
          WritingBlockCandidate(
            conversationId: conversationId,
            branchId: branchId,
            messageId: msg.id,
            part: part,
            record: record,
            effectiveContent: effective,
            hasLocalEdits: record?.hasUnsavedEdits(part.content) ?? false,
            isLatestOnBranch: collected.isEmpty,
            updatedAt: record?.updatedAt ?? msg.createdAt,
          ),
        );
      }
    }
    return collected;
  }

  /// 评估当前输入是否应关联某份文案草稿。
  static WritingBlockPerceptionResult evaluate({
    required List<WritingBlockCandidate> candidates,
    required String composerText,
    WritingBlockTargetRef? manualTarget,
    Set<String> dismissedKeys = const {},
  }) {
    if (candidates.isEmpty) return WritingBlockPerceptionResult.empty;

    // 1. 显式手动绑定（「继续润色」或芯片内点选）最高优先级
    if (manualTarget != null) {
      final key = WritingBlockRepository.stateMapKey(
        messageId: manualTarget.messageId,
        blockId: manualTarget.blockId,
      );
      for (final c in candidates) {
        if (c.compositeKey == key) {
          return WritingBlockPerceptionResult(
            status: WritingBlockPerceptionStatus.manualSelected,
            selected: c,
            candidates: candidates,
            reason: '已选定润色目标',
          );
        }
      }
      // 绑定目标已失效（切分支或消息已删），交由提交阶段或 UI 明确提示，不悄悄回退到错误草稿
      return WritingBlockPerceptionResult.empty;
    }

    final available = [
      for (final c in candidates)
        if (!dismissedKeys.contains(c.compositeKey)) c,
    ];
    if (available.isEmpty) return WritingBlockPerceptionResult.empty;

    final query = composerText.trim();
    if (query.isEmpty) {
      // 未输入文字时，仅当存在刚手改且唯一的未提交草稿时温和提示，避免无故占用输入区
      final edited = [
        for (final c in available)
          if (c.hasLocalEdits) c,
      ];
      if (edited.length == 1) {
        return WritingBlockPerceptionResult(
          status: WritingBlockPerceptionStatus.autoSelected,
          selected: edited.first,
          candidates: available,
          reason: '包含手改草稿',
        );
      }
      return WritingBlockPerceptionResult.empty;
    }

    // 2. 精确提及某份草稿的标题或 draftId
    final queryLower = query.toLowerCase();
    final titleMatches = <WritingBlockCandidate>[];
    for (final c in available) {
      final title = c.part.title.trim().toLowerCase();
      final id = c.draftId.trim().toLowerCase();
      if ((title.length >= 2 && queryLower.contains(title)) ||
          (id.length >= 3 && queryLower.contains(id))) {
        titleMatches.add(c);
      }
    }
    if (titleMatches.length == 1) {
      return WritingBlockPerceptionResult(
        status: WritingBlockPerceptionStatus.autoSelected,
        selected: titleMatches.first,
        candidates: available,
        reason: '提及标题',
      );
    }

    // 3. 命中改写 / 润色 / 局部指代口令
    if (_polishCuePattern.hasMatch(query)) {
      final edited = [
        for (final c in available)
          if (c.hasLocalEdits) c,
      ];
      if (edited.length == 1) {
        return WritingBlockPerceptionResult(
          status: WritingBlockPerceptionStatus.autoSelected,
          selected: edited.first,
          candidates: available,
          reason: '已修改草稿',
        );
      }
      if (available.length == 1) {
        return WritingBlockPerceptionResult(
          status: WritingBlockPerceptionStatus.autoSelected,
          selected: available.first,
          candidates: available,
          reason: '与润色要求相关',
        );
      }
      // 多个候选且无法唯一确定：提示用户点选
      return WritingBlockPerceptionResult(
        status: WritingBlockPerceptionStatus.ambiguous,
        candidates: available,
        reason: '存在多份草稿，点选关联目标',
      );
    }

    // 4. 无关新话题默认不自动勾选
    return WritingBlockPerceptionResult.empty;
  }
}
