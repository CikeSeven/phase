import '../../../data/models/chat_message.dart';
import '../../../data/models/message_part.dart';
import '../../../data/models/tool_call_record.dart';
import '../models/ui_document.dart';
import '../models/ui_state_record.dart';
import 'ui_parser.dart';
import 'ui_state_perception.dart';
import 'ui_tool_data_resolver.dart';
import 'ui_validator.dart';
import 'ui_version_migrator.dart';

/// 当前分支上单个生成式 UI 块的拓扑元信息（取代关系、版本链、迁移来源）。
class UiBlockTopologyEntry {
  const UiBlockTopologyEntry({
    required this.blockId,
    required this.messageId,
    required this.part,
    required this.doc,
    required this.createdAt,
    this.supersededByBlockId,
    this.supersededByRevision,
    this.replacesBlockId,
    this.replacesDoc,
    this.replacesRevision,
    this.versionChain = const [],
  });

  final String blockId;
  final String messageId;
  final GeneratedUiPart part;
  final UiDocument doc;
  final DateTime createdAt;

  /// 若后续轮次发出了合法的同 `id` 更高版本，指向新版块 ID。
  final String? supersededByBlockId;
  final int? supersededByRevision;

  /// 若本块取代了前序同 `id` 旧版，指向被取代的旧版块。
  final String? replacesBlockId;
  final UiDocument? replacesDoc;
  final int? replacesRevision;

  /// 同 `id` 的历史版本摘要链（供「查看描述 → 版本」检视）。
  final List<UiVersionEntry> versionChain;

  bool get isSuperseded => supersededByBlockId != null;
}

class UiVersionEntry {
  const UiVersionEntry({
    required this.blockId,
    required this.messageId,
    required this.revision,
    required this.isCurrent,
    required this.createdAt,
    required this.rawSource,
  });

  final String blockId;
  final String messageId;
  final int revision;
  final bool isCurrent;
  final DateTime createdAt;
  final String rawSource;
}

/// 当前对话分支上所有生成式 UI 块的拓扑视图。
///
/// 统一解决三件事：
/// 1. 识别跨轮次同 `id` 的 v1 -> v2 合法取代关系；
/// 2. 为每个活跃最新版构造状态感知候选列表（排除已取代旧版）；
/// 3. 为旧版提供「已更新到 vN」单行折叠依据，为新版提供版本迁移源。
class UiBranchTopology {
  const UiBranchTopology({
    required this.entriesByBlockId,
    required this.latestBlockIdByUiId,
    required this.perceptionCandidates,
  });

  static const empty = UiBranchTopology(
    entriesByBlockId: {},
    latestBlockIdByUiId: {},
    perceptionCandidates: [],
  );

  final Map<String, UiBlockTopologyEntry> entriesByBlockId;
  final Map<String, String> latestBlockIdByUiId;
  final List<UiPerceptionCandidate> perceptionCandidates;

  UiBlockTopologyEntry? entryForBlock(String blockId) =>
      entriesByBlockId[blockId];

  /// 扫描当前分支消息、持久化状态与当前分支工具调用记录，构造确定性拓扑。
  static UiBranchTopology build({
    required List<ChatMessage> branchMessages,
    required Map<String, GeneratedUiStateRecord> stateRecords,
    Map<String, ToolCallRecord> branchToolCalls = const {},
    bool isToolDataLoading = false,
  }) {
    final validator = UiValidator();
    final parsed = <_ParsedUiItem>[];
    for (final msg in branchMessages) {
      if (msg.role != ChatRole.assistant) continue;
      for (final part in msg.parts) {
        if (part is! GeneratedUiPart) continue;
        final isStreaming = part.status == GeneratedUiStatus.streaming;
        final rawDoc = UiParser.parseDocument(
          part.rawSource,
          allowIncomplete: isStreaming,
        );
        final doc = validator.validate(rawDoc);
        parsed.add(
          _ParsedUiItem(
            messageId: msg.id,
            part: part,
            doc: doc,
            createdAt: msg.createdAt,
          ),
        );
      }
    }
    if (parsed.isEmpty) return empty;

    // 1. 按同 uiId 时间序识别合法取代关系
    final supersededByBlock = <String, String>{};
    final supersededByRev = <String, int>{};
    final replacesBlock = <String, String>{};
    final replacesDoc = <String, UiDocument>{};
    final replacesRev = <String, int>{};
    final latestByUiId = <String, _ParsedUiItem>{};
    final versionsByUiId = <String, List<_ParsedUiItem>>{};

    for (final item in parsed) {
      final uiId = item.doc.id;
      versionsByUiId.putIfAbsent(uiId, () => []).add(item);

      // 仅已完成且无致命错误的文档才能触发正式取代
      final canBecomeLatest =
          item.part.status == GeneratedUiStatus.ready &&
          !item.doc.hasFatalError;
      final prev = latestByUiId[uiId];
      if (prev == null) {
        if (canBecomeLatest) {
          latestByUiId[uiId] = item;
        }
        continue;
      }
      if (canBecomeLatest &&
          UiVersionMigrator.canSupersede(previous: prev.doc, next: item.doc)) {
        supersededByBlock[prev.part.blockId] = item.part.blockId;
        supersededByRev[prev.part.blockId] = item.doc.revision;
        replacesBlock[item.part.blockId] = prev.part.blockId;
        replacesDoc[item.part.blockId] = prev.doc;
        replacesRev[item.part.blockId] = prev.doc.revision;
        latestByUiId[uiId] = item;
      }
    }

    // 2. 组装每个块的拓扑条目
    final entries = <String, UiBlockTopologyEntry>{};
    for (final item in parsed) {
      final blockId = item.part.blockId;
      final uiId = item.doc.id;
      final latestBlockId = latestByUiId[uiId]?.part.blockId;
      final chain = [
        for (final v in versionsByUiId[uiId] ?? const <_ParsedUiItem>[])
          UiVersionEntry(
            blockId: v.part.blockId,
            messageId: v.messageId,
            revision: v.doc.revision,
            isCurrent: v.part.blockId == latestBlockId,
            createdAt: v.createdAt,
            rawSource: v.part.rawSource,
          ),
      ];
      entries[blockId] = UiBlockTopologyEntry(
        blockId: blockId,
        messageId: item.messageId,
        part: item.part,
        doc: item.doc,
        createdAt: item.createdAt,
        supersededByBlockId: supersededByBlock[blockId],
        supersededByRevision: supersededByRev[blockId],
        replacesBlockId: replacesBlock[blockId],
        replacesDoc: replacesDoc[blockId],
        replacesRevision: replacesRev[blockId],
        versionChain: chain,
      );
    }

    // 3. 仅为每个 uiId 的最新活跃版构造感知候选
    final candidates = <UiPerceptionCandidate>[];
    for (final latest in latestByUiId.values) {
      final blockId = latest.part.blockId;
      final record = stateRecords[blockId];
      Map<String, Object?> state;
      if (record != null) {
        state = record.values;
      } else if (replacesBlock[blockId] != null) {
        final prevBlockId = replacesBlock[blockId]!;
        final prevDoc = replacesDoc[blockId]!;
        final prevState =
            stateRecords[prevBlockId]?.values ?? prevDoc.initialStateMap();
        state = UiVersionMigrator.migrate(
          previousDoc: prevDoc,
          previousState: prevState,
          nextDoc: latest.doc,
        ).state;
      } else {
        state = latest.doc.initialStateMap();
      }

      final snapshots = latest.doc.dataSources.isEmpty
          ? (record?.dataSnapshots ?? const <String, UiDataSnapshot>{})
          : UiToolDataResolver.resolveAll(
              doc: latest.doc,
              branchToolCalls: branchToolCalls,
              existingSnapshots: record?.dataSnapshots ?? const {},
              isLoading: isToolDataLoading,
            );
      final dataScope = <String, Object?>{
        for (final e in snapshots.entries) e.key: e.value.data,
      };

      final migratedFrom = replacesBlock[blockId];
      final effectiveUpdatedAt =
          record?.updatedAt ??
          (migratedFrom != null
              ? stateRecords[migratedFrom]?.updatedAt
              : null) ??
          latest.createdAt;
      candidates.add(
        UiPerceptionCandidate(
          doc: latest.doc,
          blockId: blockId,
          messageId: latest.messageId,
          currentState: state,
          updatedAt: effectiveUpdatedAt,
          replacedRevision: replacesRev[blockId],
          submitted: record?.submitted ?? false,
          dataSnapshots: snapshots,
          extraDataScope: dataScope,
        ),
      );
    }

    return UiBranchTopology(
      entriesByBlockId: Map.unmodifiable(entries),
      latestBlockIdByUiId: Map.unmodifiable({
        for (final e in latestByUiId.entries) e.key: e.value.part.blockId,
      }),
      perceptionCandidates: List.unmodifiable(candidates),
    );
  }
}

class _ParsedUiItem {
  const _ParsedUiItem({
    required this.messageId,
    required this.part,
    required this.doc,
    required this.createdAt,
  });

  final String messageId;
  final GeneratedUiPart part;
  final UiDocument doc;
  final DateTime createdAt;
}
