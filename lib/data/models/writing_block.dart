import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'conversation_branch.dart';

/// 可编辑文案块版本来源。
enum WritingBlockVersionSource { assistant, userEdit, polish, regenerate }

WritingBlockVersionSource writingBlockVersionSourceFromName(String? name) =>
    switch (name) {
      'userEdit' => WritingBlockVersionSource.userEdit,
      'polish' => WritingBlockVersionSource.polish,
      'regenerate' => WritingBlockVersionSource.regenerate,
      _ => WritingBlockVersionSource.assistant,
    };

/// 可编辑文案块的单个历史版本。
class WritingBlockVersion {
  const WritingBlockVersion({
    required this.versionId,
    required this.source,
    required this.content,
    required this.createdAt,
    this.parentVersionId,
    this.note,
  });

  final String versionId;
  final String? parentVersionId;
  final WritingBlockVersionSource source;
  final String content;
  final String? note;
  final DateTime createdAt;

  Map<String, Object?> toJson() => {
    'versionId': versionId,
    if (parentVersionId != null) 'parentVersionId': parentVersionId,
    'source': source.name,
    'content': content,
    if (note != null && note!.isNotEmpty) 'note': note,
    'createdAt': createdAt.toIso8601String(),
  };

  factory WritingBlockVersion.fromJson(Object? raw) {
    if (raw is! Map) {
      return WritingBlockVersion(
        versionId: 'v1',
        source: WritingBlockVersionSource.assistant,
        content: '',
        createdAt: DateTime.fromMillisecondsSinceEpoch(0),
      );
    }
    final map = Map<String, Object?>.from(raw);
    return WritingBlockVersion(
      versionId: (map['versionId'] as String?) ?? 'v1',
      parentVersionId: map['parentVersionId'] as String?,
      source: writingBlockVersionSourceFromName(map['source'] as String?),
      content: (map['content'] as String?) ?? '',
      note: map['note'] as String?,
      createdAt:
          DateTime.tryParse((map['createdAt'] as String?) ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}

/// 持久化在 `writing_block_states` 表中的文案块草稿与版本记录。
///
/// 主键显式包含 `messageId` 与 `branchId`，杜绝跨消息同名 `blockId` 或跨分支覆盖。
class WritingBlockStateRecord {
  const WritingBlockStateRecord({
    required this.id,
    required this.conversationId,
    required this.messageId,
    required this.branchId,
    required this.draftId,
    required this.blockId,
    required this.versions,
    required this.activeVersionId,
    this.localDraftText,
    this.localDraftBaseVersionId,
    this.conflictPendingVersionId,
    required this.updatedAt,
  });

  final String id;
  final String conversationId;
  final String messageId;
  final String branchId;
  final String draftId;
  final String blockId;
  final List<WritingBlockVersion> versions;
  final String activeVersionId;

  /// 未提交的本地手改草稿；null 表示当前无未提交修改。
  final String? localDraftText;
  final String? localDraftBaseVersionId;

  /// 润色/改写期间发生并发本地编辑时，记录迟到 AI 新版本 ID 供用户抉择，不覆盖手改稿。
  final String? conflictPendingVersionId;
  final DateTime updatedAt;

  static String recordId({
    required String conversationId,
    required String branchId,
    required String messageId,
    required String blockId,
  }) => '$conversationId::$branchId::$messageId::$blockId';

  WritingBlockVersion? get activeVersion {
    for (final v in versions) {
      if (v.versionId == activeVersionId) return v;
    }
    return versions.isEmpty ? null : versions.last;
  }

  WritingBlockVersion? get conflictPendingVersion {
    if (conflictPendingVersionId == null) return null;
    for (final v in versions) {
      if (v.versionId == conflictPendingVersionId) return v;
    }
    return null;
  }

  /// 当前生效正文：有未提交本地草稿优先取本地草稿，否则取当前选中版本。
  String effectiveContent(String originalFallback) =>
      localDraftText ?? activeVersion?.content ?? originalFallback;

  bool hasUnsavedEdits(String originalFallback) {
    final draft = localDraftText;
    if (draft == null) return false;
    final base = activeVersion?.content ?? originalFallback;
    return draft != base;
  }

  WritingBlockStateRecord copyWith({
    String? id,
    String? branchId,
    List<WritingBlockVersion>? versions,
    String? activeVersionId,
    String? localDraftText,
    bool clearLocalDraft = false,
    String? localDraftBaseVersionId,
    bool clearLocalDraftBase = false,
    String? conflictPendingVersionId,
    bool clearConflictPending = false,
    DateTime? updatedAt,
  }) {
    return WritingBlockStateRecord(
      id: id ?? this.id,
      conversationId: conversationId,
      messageId: messageId,
      branchId: branchId ?? this.branchId,
      draftId: draftId,
      blockId: blockId,
      versions: versions ?? this.versions,
      activeVersionId: activeVersionId ?? this.activeVersionId,
      localDraftText: clearLocalDraft
          ? null
          : (localDraftText ?? this.localDraftText),
      localDraftBaseVersionId: clearLocalDraftBase
          ? null
          : (localDraftBaseVersionId ?? this.localDraftBaseVersionId),
      conflictPendingVersionId: clearConflictPending
          ? null
          : (conflictPendingVersionId ?? this.conflictPendingVersionId),
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  static String encodeVersions(List<WritingBlockVersion> versions) =>
      jsonEncode([for (final v in versions) v.toJson()]);

  static List<WritingBlockVersion> decodeVersions(String raw) {
    if (raw.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [for (final item in decoded) WritingBlockVersion.fromJson(item)];
    } on FormatException {
      return const [];
    }
  }
}

/// 输入栏在点击「继续润色」或关联草稿芯片时绑定的目标身份（此时尚未冻结正文）。
class WritingBlockTargetRef {
  const WritingBlockTargetRef({
    required this.conversationId,
    this.branchId = kRootBranchId,
    required this.messageId,
    required this.blockId,
    required this.draftId,
    required this.title,
    required this.selectedVersionId,
  });

  final String conversationId;
  final String branchId;
  final String messageId;
  final String blockId;
  final String draftId;
  final String title;
  final String selectedVersionId;

  Map<String, Object?> toJson() => {
    'conversationId': conversationId,
    'branchId': branchId,
    'messageId': messageId,
    'blockId': blockId,
    'draftId': draftId,
    'title': title,
    'selectedVersionId': selectedVersionId,
  };

  factory WritingBlockTargetRef.fromJson(Object? raw) {
    final map = raw is Map
        ? Map<String, Object?>.from(raw)
        : const <String, Object?>{};
    return WritingBlockTargetRef(
      conversationId: (map['conversationId'] as String?) ?? '',
      branchId: (map['branchId'] as String?) ?? kRootBranchId,
      messageId: (map['messageId'] as String?) ?? '',
      blockId: (map['blockId'] as String?) ?? '',
      draftId: (map['draftId'] as String?) ?? '',
      title: (map['title'] as String?) ?? '',
      selectedVersionId: (map['selectedVersionId'] as String?) ?? 'v1',
    );
  }
}

/// 提交请求（或消息入队）瞬间同步刷新防抖后生成的不可变草稿快照。
class FrozenWritingDraftSnapshot {
  const FrozenWritingDraftSnapshot({
    required this.target,
    required this.baseVersionId,
    required this.contentDigest,
    required this.frozenContent,
    required this.frozenAt,
  });

  factory FrozenWritingDraftSnapshot.freeze({
    required WritingBlockTargetRef target,
    required String baseVersionId,
    required String content,
    DateTime? frozenAt,
  }) {
    final digest = sha256.convert(utf8.encode(content)).toString();
    return FrozenWritingDraftSnapshot(
      target: target,
      baseVersionId: baseVersionId,
      contentDigest: digest,
      frozenContent: content,
      frozenAt: frozenAt ?? DateTime.now(),
    );
  }

  final WritingBlockTargetRef target;
  final String baseVersionId;
  final String contentDigest;
  final String frozenContent;
  final DateTime frozenAt;

  Map<String, Object?> toJson() => {
    'target': target.toJson(),
    'baseVersionId': baseVersionId,
    'contentDigest': contentDigest,
    'frozenContent': frozenContent,
    'frozenAt': frozenAt.toIso8601String(),
  };

  factory FrozenWritingDraftSnapshot.fromJson(Object? raw) {
    final map = raw is Map
        ? Map<String, Object?>.from(raw)
        : const <String, Object?>{};
    return FrozenWritingDraftSnapshot(
      target: WritingBlockTargetRef.fromJson(map['target']),
      baseVersionId: (map['baseVersionId'] as String?) ?? 'v1',
      contentDigest: (map['contentDigest'] as String?) ?? '',
      frozenContent: (map['frozenContent'] as String?) ?? '',
      frozenAt:
          DateTime.tryParse((map['frozenAt'] as String?) ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
    );
  }

  static String? encodeNullable(FrozenWritingDraftSnapshot? snapshot) =>
      snapshot == null ? null : jsonEncode(snapshot.toJson());

  static FrozenWritingDraftSnapshot? decodeNullable(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      return FrozenWritingDraftSnapshot.fromJson(jsonDecode(raw));
    } on FormatException {
      return null;
    }
  }
}
