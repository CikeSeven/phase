import 'dart:convert';

/// 消息内容块：消息按 Part 顺序承载正文、附件与工具引用。
///
/// 工具 Part 只保存 [ToolCallRecord] 的 id，参数和结果不在消息里复制
/// （见 product_and_technical_design.md 第五部分 §2.3）。
sealed class MessagePart {
  const MessagePart();

  /// 与 design 的 Part 名称一致，用于 JSON 与数据库往返。
  String get type;

  Map<String, dynamic> toJson();
}

/// 正文块语义角色：最终回答（[answer]）或工具循环内的自然语言中间进度（[progress]）。
enum TextPartKind { answer, progress }

/// 助手可见正文。
class TextPart extends MessagePart {
  const TextPart({
    required this.text,
    this.partId,
    this.providerData,
    this.kind = TextPartKind.answer,
  });

  /// 仅供同源协议回放的消息边界与阶段，不含正文副本。
  final Map<String, dynamic>? providerData;

  final String? partId;
  final String text;
  final TextPartKind kind;

  bool get isProgress => kind == TextPartKind.progress;

  @override
  String get type => 'text';

  @override
  Map<String, dynamic> toJson() => {
    'type': type,
    if (partId != null) 'partId': partId,
    'text': text,
    if (kind != TextPartKind.answer) 'kind': kind.name,
    'providerData': ?providerData,
  };

  factory TextPart.fromJson(Map<String, dynamic> json) => TextPart(
    partId: json['partId'] as String?,
    text: json['text'] as String? ?? '',
    kind: json['kind'] == 'progress'
        ? TextPartKind.progress
        : TextPartKind.answer,
    providerData: json['providerData'] as Map<String, dynamic>?,
  );
}

/// 宿主追加的运行状态快照；不作为聊天正文或外部内容解析。
class RuntimeContextPart extends MessagePart {
  const RuntimeContextPart({required this.section, required this.text});

  final String section;
  final String text;

  @override
  String get type => 'runtimeContext';

  @override
  Map<String, dynamic> toJson() => {
    'type': type,
    'section': section,
    'text': text,
  };

  factory RuntimeContextPart.fromJson(Map<String, dynamic> json) =>
      RuntimeContextPart(
        section: json['section'] as String,
        text: json['text'] as String,
      );

  /// 只比较当前分支最后一次发布的同类状态，不改写历史。
  static List<RuntimeContextPart> changes(
    Iterable<MessagePart> history,
    List<RuntimeContextPart> current,
  ) {
    final previous = <String, String>{};
    for (final part in history.whereType<RuntimeContextPart>()) {
      previous[part.section] = part.text;
    }
    return [
      for (final part in current)
        if (previous[part.section] != part.text) part,
    ];
  }
}

/// 接口实际公开的思考文本/摘要；签名与加密字段属于 [ProviderPart]。
class ReasoningPart extends MessagePart {
  const ReasoningPart({
    required this.publicText,
    this.partId,
    this.providerData,
    this.startedAt,
    this.durationMs,
  });

  final String? partId;

  /// 实际公开的思考文本。
  final String publicText;

  /// 该块需要随后续请求回传的协议状态。
  final Map<String, dynamic>? providerData;

  /// 本地首次收到该块公开文本的时间；供流式视图在重建后继续计时。
  final DateTime? startedAt;

  /// 公开思考接收阶段的耗时；未结束或没有计时依据时为 null。
  final int? durationMs;

  @override
  String get type => 'reasoning';

  @override
  Map<String, dynamic> toJson() => {
    'type': type,
    if (partId != null) 'partId': partId,
    'publicText': publicText,
    if (providerData != null) 'providerData': providerData,
    if (startedAt != null) 'startedAt': startedAt!.toIso8601String(),
    if (durationMs != null) 'durationMs': durationMs,
  };

  factory ReasoningPart.fromJson(Map<String, dynamic> json) => ReasoningPart(
    partId: json['partId'] as String?,
    publicText: json['publicText'] as String? ?? '',
    providerData: json['providerData'] as Map<String, dynamic>?,
    startedAt: json['startedAt'] == null
        ? null
        : DateTime.parse(json['startedAt'] as String),
    durationMs: json['durationMs'] as int?,
  );
}

/// 图片输入，正文本体在 AttachmentStorage。
class ImagePart extends MessagePart {
  const ImagePart({required this.attachmentId});

  final String attachmentId;

  @override
  String get type => 'image';

  @override
  Map<String, dynamic> toJson() => {'type': type, 'attachmentId': attachmentId};

  factory ImagePart.fromJson(Map<String, dynamic> json) =>
      ImagePart(attachmentId: json['attachmentId'] as String);
}

/// 文本类文档输入（PDF/DOCX 抽取结果随附件保存）。
class DocumentPart extends MessagePart {
  const DocumentPart({required this.attachmentId});

  final String attachmentId;

  @override
  String get type => 'document';

  @override
  Map<String, dynamic> toJson() => {'type': type, 'attachmentId': attachmentId};

  factory DocumentPart.fromJson(Map<String, dynamic> json) =>
      DocumentPart(attachmentId: json['attachmentId'] as String);
}

/// 引用一次工具调用；参数与结果在 tool_calls 表。
///
/// [providerData] 保存随后续请求回传的协议状态（如 Google 的
/// thoughtSignature），由 Provider 解析并写入对应工具记录。
class ToolCallPart extends MessagePart {
  const ToolCallPart({required this.toolCallId, this.providerData});

  final String toolCallId;
  final Map<String, dynamic>? providerData;

  @override
  String get type => 'toolCall';

  @override
  Map<String, dynamic> toJson() => {
    'type': type,
    'toolCallId': toolCallId,
    if (providerData != null) 'providerData': providerData,
  };

  factory ToolCallPart.fromJson(Map<String, dynamic> json) => ToolCallPart(
    toolCallId: json['toolCallId'] as String,
    providerData: json['providerData'] as Map<String, dynamic>?,
  );
}

/// 引用一条工具结果消息对应的工具记录。
class ToolResultPart extends MessagePart {
  const ToolResultPart({required this.toolCallId});

  final String toolCallId;

  @override
  String get type => 'toolResult';

  @override
  Map<String, dynamic> toJson() => {'type': type, 'toolResultId': toolCallId};

  factory ToolResultPart.fromJson(Map<String, dynamic> json) =>
      ToolResultPart(toolCallId: json['toolResultId'] as String);
}

/// 流式生成工具调用未完成的原因。
enum IncompleteToolCallReason { cancelled, interrupted }

/// 流式生成中途取消或中断的工具调用记录。
///
/// 仅用于消息区保留未完成痕迹，不写入 tool_calls 表，也不进入后续模型上下文。
class IncompleteToolCallPart extends MessagePart {
  const IncompleteToolCallPart({
    required this.toolName,
    required this.reason,
    this.partId,
    this.displayLabel,
    this.description,
    this.target,
    this.lineCount = 0,
    this.charCount = 0,
    this.rawBytes = 0,
  });

  final String? partId;
  final String toolName;
  final IncompleteToolCallReason reason;
  final String? displayLabel;
  final String? description;
  final String? target;
  final int lineCount;
  final int charCount;
  final int rawBytes;

  @override
  String get type => 'incompleteToolCall';

  @override
  Map<String, dynamic> toJson() => {
    'type': type,
    if (partId != null) 'partId': partId,
    'toolName': toolName,
    'reason': reason.name,
    if (displayLabel != null) 'displayLabel': displayLabel,
    if (description != null) 'description': description,
    if (target != null) 'target': target,
    if (lineCount > 0) 'lineCount': lineCount,
    if (charCount > 0) 'charCount': charCount,
    if (rawBytes > 0) 'rawBytes': rawBytes,
  };

  factory IncompleteToolCallPart.fromJson(Map<String, dynamic> json) =>
      IncompleteToolCallPart(
        partId: json['partId'] as String?,
        toolName: json['toolName'] as String? ?? '',
        reason: json['reason'] == IncompleteToolCallReason.interrupted.name
            ? IncompleteToolCallReason.interrupted
            : IncompleteToolCallReason.cancelled,
        displayLabel: json['displayLabel'] as String?,
        description: json['description'] as String?,
        target: json['target'] as String?,
        lineCount: (json['lineCount'] as num?)?.toInt() ?? 0,
        charCount: (json['charCount'] as num?)?.toInt() ?? 0,
        rawBytes: (json['rawBytes'] as num?)?.toInt() ?? 0,
      );
}

/// 协议要求保存的不透明内容（服务端搜索块、签名等），不作为思考展示。
class ProviderPart extends MessagePart {
  const ProviderPart({
    required this.protocol,
    required this.modelId,
    required this.data,
    this.partId,
  });

  final String? partId;
  final String protocol;
  final String modelId;
  final Map<String, dynamic> data;

  bool get isNativeWebSearch => data['kind'] == 'native_web_search';

  @override
  String get type => 'provider';

  @override
  Map<String, dynamic> toJson() => {
    'type': type,
    if (partId != null) 'partId': partId,
    'protocol': protocol,
    'modelId': modelId,
    'data': data,
  };

  factory ProviderPart.fromJson(Map<String, dynamic> json) => ProviderPart(
    partId: json['partId'] as String?,
    protocol: json['protocol'] as String,
    modelId: json['modelId'] as String? ?? '',
    data: json['data'] as Map<String, dynamic>? ?? const {},
  );
}

/// 生成式 UI 块的解析与生命周期状态。
enum GeneratedUiStatus {
  streaming,
  ready,
  incomplete,
  cancelled,
  invalid,
  unsupportedVersion,
}

/// 生成式 UI 内容块：保存不可变原始描述与元数据，交互状态独立持久化。
class GeneratedUiPart extends MessagePart {
  const GeneratedUiPart({
    required this.uiId,
    required this.blockId,
    required this.rawSource,
    this.protocolVersion = 1,
    this.revision = 1,
    this.baseRevision,
    this.form = 'card',
    this.title,
    this.summary = '',
    this.status = GeneratedUiStatus.ready,
    this.nodeCount = 0,
    this.partId,
    this.errorMessage,
  });

  final String uiId;
  final String blockId;
  final int protocolVersion;
  final int revision;
  final int? baseRevision;
  final String form;
  final String? title;
  final String summary;
  final String rawSource;
  final GeneratedUiStatus status;
  final int nodeCount;
  final String? partId;
  final String? errorMessage;

  @override
  String get type => 'generatedUi';

  GeneratedUiPart copyWith({
    String? uiId,
    String? blockId,
    int? protocolVersion,
    int? revision,
    int? baseRevision,
    String? form,
    String? title,
    String? summary,
    String? rawSource,
    GeneratedUiStatus? status,
    int? nodeCount,
    String? partId,
    String? errorMessage,
  }) => GeneratedUiPart(
    uiId: uiId ?? this.uiId,
    blockId: blockId ?? this.blockId,
    protocolVersion: protocolVersion ?? this.protocolVersion,
    revision: revision ?? this.revision,
    baseRevision: baseRevision ?? this.baseRevision,
    form: form ?? this.form,
    title: title ?? this.title,
    summary: summary ?? this.summary,
    rawSource: rawSource ?? this.rawSource,
    status: status ?? this.status,
    nodeCount: nodeCount ?? this.nodeCount,
    partId: partId ?? this.partId,
    errorMessage: errorMessage ?? this.errorMessage,
  );

  @override
  Map<String, dynamic> toJson() => {
    'type': type,
    'uiId': uiId,
    'blockId': blockId,
    'protocolVersion': protocolVersion,
    'revision': revision,
    if (baseRevision != null) 'baseRevision': baseRevision,
    'form': form,
    if (title != null) 'title': title,
    'summary': summary,
    'rawSource': rawSource,
    'status': status.name,
    if (nodeCount > 0) 'nodeCount': nodeCount,
    if (partId != null) 'partId': partId,
    if (errorMessage != null) 'errorMessage': errorMessage,
  };

  factory GeneratedUiPart.fromJson(Map<String, dynamic> json) =>
      GeneratedUiPart(
        uiId: json['uiId'] as String? ?? 'ui',
        blockId: json['blockId'] as String? ?? (json['uiId'] as String? ?? ''),
        protocolVersion: (json['protocolVersion'] as num?)?.toInt() ?? 1,
        revision: (json['revision'] as num?)?.toInt() ?? 1,
        baseRevision: (json['baseRevision'] as num?)?.toInt(),
        form: json['form'] as String? ?? 'card',
        title: json['title'] as String?,
        summary: json['summary'] as String? ?? '',
        rawSource: json['rawSource'] as String? ?? '',
        status: GeneratedUiStatus.values.firstWhere(
          (v) => v.name == json['status'],
          orElse: () => GeneratedUiStatus.ready,
        ),
        nodeCount: (json['nodeCount'] as num?)?.toInt() ?? 0,
        partId: json['partId'] as String?,
        errorMessage: json['errorMessage'] as String?,
      );
}

/// 生成式 UI 结构化用户事件类型。
enum UiEventKind { submit, followup, toolFeedback, stateSnapshot }

/// 结构化用户事件字段项。
class UiEventField {
  const UiEventField({
    required this.label,
    required this.value,
    this.shortValue,
    this.initialValue,
    this.uiTitle,
    this.uiId,
    this.revision,
    this.derived = false,
  });

  final String label;
  final String value;
  final String? shortValue;
  final String? initialValue;
  final String? uiTitle;
  final String? uiId;
  final int? revision;
  final bool derived;

  Map<String, dynamic> toJson() => {
    'label': label,
    'value': value,
    if (shortValue != null) 'shortValue': shortValue,
    if (initialValue != null) 'initialValue': initialValue,
    if (uiTitle != null) 'uiTitle': uiTitle,
    if (uiId != null) 'uiId': uiId,
    if (revision != null) 'revision': revision,
    if (derived) 'derived': true,
  };

  factory UiEventField.fromJson(Map<String, dynamic> json) => UiEventField(
    label: json['label'] as String? ?? '',
    value: json['value'] as String? ?? '',
    shortValue: json['shortValue'] as String?,
    initialValue: json['initialValue'] as String?,
    uiTitle: json['uiTitle'] as String?,
    uiId: json['uiId'] as String?,
    revision: (json['revision'] as num?)?.toInt(),
    derived: json['derived'] as bool? ?? false,
  );
}

/// 用户由生成式 UI 触发的结构化事件或发送时冻结的界面状态观察快照。
class UiEventPart extends MessagePart {
  const UiEventPart({
    required this.kind,
    required this.uiId,
    required this.title,
    this.blockId,
    this.revision = 1,
    this.actionId,
    this.summary = '',
    this.fields = const [],
    this.observationText,
    this.frozenAt,
    this.uiCount = 1,
    this.fieldCount = 0,
    this.meta,
  });

  final UiEventKind kind;
  final String uiId;
  final String? blockId;
  final String title;
  final int revision;
  final String? actionId;
  final String summary;
  final List<UiEventField> fields;

  /// 发送时冻结的 `<host_observation>` 文本，避免推理中本地状态变动改写快照。
  final String? observationText;
  final DateTime? frozenAt;
  final int uiCount;
  final int fieldCount;

  /// 仅供宿主内部对账的持久化结构化元数据（如冻结文案快照），不渲染气泡也不拼接进模型正文。
  final Map<String, dynamic>? meta;

  @override
  String get type => 'uiEvent';

  @override
  Map<String, dynamic> toJson() => {
    'type': type,
    'kind': kind.name,
    'uiId': uiId,
    if (blockId != null) 'blockId': blockId,
    'title': title,
    'revision': revision,
    if (actionId != null) 'actionId': actionId,
    'summary': summary,
    if (fields.isNotEmpty) 'fields': [for (final f in fields) f.toJson()],
    if (observationText != null) 'observationText': observationText,
    if (frozenAt != null) 'frozenAt': frozenAt!.toIso8601String(),
    if (uiCount > 1) 'uiCount': uiCount,
    if (fieldCount > 0) 'fieldCount': fieldCount,
    if (meta != null && meta!.isNotEmpty) 'meta': meta,
  };

  factory UiEventPart.fromJson(Map<String, dynamic> json) => UiEventPart(
    kind: UiEventKind.values.firstWhere(
      (v) => v.name == json['kind'],
      orElse: () => UiEventKind.submit,
    ),
    uiId: json['uiId'] as String? ?? '',
    blockId: json['blockId'] as String?,
    title: json['title'] as String? ?? '',
    revision: (json['revision'] as num?)?.toInt() ?? 1,
    actionId: json['actionId'] as String?,
    summary: json['summary'] as String? ?? '',
    fields: [
      for (final item in (json['fields'] as List? ?? const []))
        if (item is Map<String, dynamic>) UiEventField.fromJson(item),
    ],
    observationText: json['observationText'] as String?,
    frozenAt: json['frozenAt'] is String
        ? DateTime.tryParse(json['frozenAt'] as String)
        : null,
    uiCount: (json['uiCount'] as num?)?.toInt() ?? 1,
    fieldCount: (json['fieldCount'] as num?)?.toInt() ?? 0,
    meta: json['meta'] is Map
        ? Map<String, dynamic>.from(json['meta'] as Map)
        : null,
  );
}

/// 可编辑文案块（`<phase-draft>`）的流式解析与渲染状态。
enum WritingBlockStatus { streaming, ready, incomplete, cancelled, invalid }

/// 助手生成的原生可编辑文案块（如 Issue、邮件、文章、回复、文档草稿）。
class WritingBlockPart extends MessagePart {
  const WritingBlockPart({
    required this.draftId,
    required this.blockId,
    required this.content,
    this.rawSource = '',
    this.title = '',
    this.kind = 'doc',
    this.revision = 1,
    this.baseRevision,
    this.status = WritingBlockStatus.ready,
    this.partId,
  });

  /// 同篇文案跨轮润色演进的逻辑标识（来自 `<phase-draft id="...">`）。
  final String draftId;

  /// 单条消息内唯一的块标识（结合 `messageId` 与 `branchId` 组成持久化主键）。
  final String blockId;
  final String title;

  /// 文案类型：`issue` | `email` | `article` | `reply` | `doc`。
  final String kind;
  final int revision;
  final int? baseRevision;

  /// 纯净 Markdown 成稿正文（不含 `<phase-draft>` 协议标签）。
  final String content;
  final String rawSource;
  final WritingBlockStatus status;
  final String? partId;

  @override
  String get type => 'writingBlock';

  WritingBlockPart copyWith({
    String? title,
    String? kind,
    int? revision,
    int? baseRevision,
    String? content,
    String? rawSource,
    WritingBlockStatus? status,
  }) => WritingBlockPart(
    draftId: draftId,
    blockId: blockId,
    title: title ?? this.title,
    kind: kind ?? this.kind,
    revision: revision ?? this.revision,
    baseRevision: baseRevision ?? this.baseRevision,
    content: content ?? this.content,
    rawSource: rawSource ?? this.rawSource,
    status: status ?? this.status,
    partId: partId,
  );

  @override
  Map<String, dynamic> toJson() => {
    'type': type,
    if (partId != null) 'partId': partId,
    'draftId': draftId,
    'blockId': blockId,
    if (title.isNotEmpty) 'title': title,
    'kind': kind,
    'revision': revision,
    if (baseRevision != null) 'baseRevision': baseRevision,
    'content': content,
    'rawSource': rawSource,
    'status': status.name,
  };

  factory WritingBlockPart.fromJson(Map<String, dynamic> json) =>
      WritingBlockPart(
        partId: json['partId'] as String?,
        draftId: json['draftId'] as String? ?? 'draft',
        blockId:
            json['blockId'] as String? ?? (json['partId'] as String? ?? ''),
        title: json['title'] as String? ?? '',
        kind: json['kind'] as String? ?? 'doc',
        revision: (json['revision'] as num?)?.toInt() ?? 1,
        baseRevision: (json['baseRevision'] as num?)?.toInt(),
        content: json['content'] as String? ?? '',
        rawSource: json['rawSource'] as String? ?? '',
        status: WritingBlockStatus.values.firstWhere(
          (s) => s.name == json['status'],
          orElse: () => WritingBlockStatus.ready,
        ),
      );
}

/// 解码消息的 parts_json 列。
///
/// 未定义的 Part 类型是明确的协议/数据错误，不静默丢弃（避免正文悄悄缺失）。
List<MessagePart> decodeMessageParts(Object? json) {
  if (json == null) return const [];
  if (json is! List) {
    throw FormatException('parts 不是列表：${json.runtimeType}');
  }
  return [
    for (final item in json)
      if (item is Map<String, dynamic>) _partFromJson(item),
  ];
}

MessagePart _partFromJson(Map<String, dynamic> json) {
  return switch (json['type']) {
    'text' => TextPart.fromJson(json),
    'runtimeContext' => RuntimeContextPart.fromJson(json),
    'reasoning' => ReasoningPart.fromJson(json),
    'image' => ImagePart.fromJson(json),
    'document' => DocumentPart.fromJson(json),
    'toolCall' => ToolCallPart.fromJson(json),
    'toolResult' => ToolResultPart.fromJson(json),
    'incompleteToolCall' => IncompleteToolCallPart.fromJson(json),
    'generatedUi' => GeneratedUiPart.fromJson(json),
    'writingBlock' => WritingBlockPart.fromJson(json),
    'uiEvent' => UiEventPart.fromJson(json),
    'provider' => ProviderPart.fromJson(json),
    final unknown => throw FormatException('未定义的内容块类型：$unknown'),
  };
}

String encodeMessageParts(List<MessagePart> parts) {
  return jsonEncode([for (final part in parts) part.toJson()]);
}
