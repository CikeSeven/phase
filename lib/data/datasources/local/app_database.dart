import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/error/failure.dart';
import '../../../core/utils/logger.dart';
import '../../models/agent_run.dart';
import '../../models/chat_message.dart';
import '../../models/conversation_mode.dart';
import '../../models/side_ask.dart';
import '../../models/tool_call_record.dart';
import '../../models/tool_policy.dart';
import '../../models/permission_mode.dart';
import '../../models/workspace.dart';
import 'chat_mode_schema_upgrade.dart';
import 'composer_draft_schema_upgrade.dart';
import 'conversation_search_fts.dart';
import 'database_key.dart';
import 'key_store.dart';
import 'mcp_server_scope_upgrade.dart';
import 'memory_search_fts.dart';
import 'memory_v27_schema_upgrade.dart';
import 'memory_v29_schema_upgrade.dart';
import 'personalization_schema_upgrade.dart';
import 'request_timing_schema_upgrade.dart';
import 'workspace_schema_upgrade.dart';
import 'project_schema_upgrade.dart';

part 'app_database.g.dart';
part 'attachment_companion.dart';

/// 服务商配置；API Key 不入库，按 id 存 SecureKeyStorage。
@DataClassName('ProviderProfileRow')
class ProviderProfiles extends Table {
  TextColumn get id => text()();
  TextColumn get name => text().withLength(min: 1, max: 100)();
  TextColumn get protocol => text()();
  TextColumn get baseUrl => text()();
  BoolColumn get requiresKey => boolean().withDefault(const Constant(true))();

  /// 创建时选用的预设 id；只用于回填表单。
  TextColumn get presetId => text().withDefault(const Constant('custom'))();

  /// 该服务商默认使用的模型 id；为空时回退到启用的第一个模型。
  TextColumn get defaultModel => text().nullable()();

  /// OpenAI 兼容协议的差异声明（OpenAiCompat JSON）。
  TextColumn get compatJson => text().nullable()();

  /// 服务商级网关非敏感配置（代理、缓存策略、自定义头与多 Key 元数据/槽位引用 JSON）。
  TextColumn get gatewayConfigJson => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// 服务商下的模型配置；profile 删除时级联删除。
@DataClassName('ModelRow')
class Models extends Table {
  TextColumn get profileId =>
      text().references(ProviderProfiles, #id, onDelete: KeyAction.cascade)();
  TextColumn get modelId => text()();
  TextColumn get displayName => text().nullable()();
  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
  BoolColumn get supportsReasoning =>
      boolean().withDefault(const Constant(false))();

  /// 自定义支持的推理等级范围（JSON 字符串数组）；为空时按模型默认规则解析。
  TextColumn get reasoningEffortsJson => text().nullable()();
  BoolColumn get supportsTools =>
      boolean().withDefault(const Constant(false))();
  BoolColumn get supportsImages =>
      boolean().withDefault(const Constant(false))();
  BoolColumn get supportsAudio =>
      boolean().withDefault(const Constant(false))();
  BoolColumn get supportsVideo =>
      boolean().withDefault(const Constant(false))();
  IntColumn get contextWindow => integer().nullable()();
  IntColumn get maxOutputTokens => integer().nullable()();

  /// 采样温度；未设置时不下发。
  RealColumn get temperature => real().nullable()();

  /// 核采样阈值 `top_p`；未设置时不下发。
  RealColumn get topP => real().nullable()();

  /// 透传扩展参数（JSON 对象）；未设置时不下发。
  TextColumn get extraBodyJson => text().nullable()();

  @override
  Set<Column> get primaryKey => {profileId, modelId};
}

/// 助手；删除助手不删除已有会话。
@DataClassName('AssistantRow')
class Assistants extends Table {
  TextColumn get id => text()();
  TextColumn get name => text().withLength(min: 1, max: 100)();
  TextColumn get avatar => text().nullable()();
  TextColumn get bio => text().withDefault(const Constant(''))();
  TextColumn get identity => text().withDefault(const Constant(''))();
  TextColumn get persona => text().withDefault(const Constant(''))();
  TextColumn get styleOverride => text().nullable()();
  TextColumn get systemPrompt => text().withDefault(const Constant(''))();

  /// ModelSelection 的 JSON；未设置默认模型时为 null。
  TextColumn get defaultSelectionJson => text().nullable()();

  /// 助手选择的 MCP 服务 ID 集合，整体开放服务的工具，不包含执行策略。
  TextColumn get mcpServerIdsJson => text().withDefault(const Constant('[]'))();
  TextColumn get memoryScope =>
      text().withDefault(const Constant('disabled'))();

  /// 助手级精细记忆与上下文策略覆盖（AssistantContextPolicy JSON）；为空时按 memoryScope 兼容解析。
  TextColumn get contextPolicyJson => text().nullable()();
  TextColumn get skillIdsJson => text().withDefault(const Constant('[]'))();
  BoolColumn get generativeUiEnabled =>
      boolean().withDefault(const Constant(true))();

  /// 助手级三槽位行为模板配置（AssistantBehaviorTemplateConfig JSON）；为空时继承内置模板。
  TextColumn get behaviorTemplateConfigJson => text().nullable()();

  /// 助手级可编辑文案块开关；默认开启，Chat / Agent 均支持。
  BoolColumn get writingBlockEnabled =>
      boolean().withDefault(const Constant(true))();

  /// 助手级对话隐私开关；开启后仅读写此助手会话，不与其他助手互通。
  BoolColumn get conversationPrivacyEnabled =>
      boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// 会话；currentMessageId 指向当前分支末尾。
@DataClassName('ConversationRow')
class Conversations extends Table {
  TextColumn get projectId => text().nullable().references(
    Projects,
    #id,
    onDelete: KeyAction.restrict,
  )();
  TextColumn get workspaceId => text().nullable().references(
    Workspaces,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get workingDirectory => text().nullable()();
  TextColumn get id => text()();

  /// 助手被删除后置空，会话保留并允许重新选择助手。
  TextColumn get assistantId => text().nullable()();
  TextColumn get title => text().withLength(min: 0, max: 200)();
  TextColumn get currentMessageId => text().nullable()();

  /// ModelSelection 的 JSON；为空时用助手默认值。
  TextColumn get selectionJson => text().nullable()();
  TextColumn get permissionMode => textEnum<PermissionMode>().withDefault(
    Constant(PermissionMode.basic.name),
  )();

  /// 对话模式（chat / agent）；表级默认 agent 供历史旧会话迁移保兼容，新会话由应用层显式写入。
  TextColumn get conversationMode => textEnum<ConversationMode>().withDefault(
    Constant(ConversationMode.agent.name),
  )();
  BoolColumn get pinned => boolean().withDefault(const Constant(false))();

  /// 临时会话标记：默认不读写个性化记忆与跨会话历史，不进入自动整理。
  BoolColumn get isTemporary => boolean().withDefault(const Constant(false))();

  /// 原归属私有助手删除后设为 true，防止清空 `assistant_id` 导致会话向其他助手暴露。
  BoolColumn get assistantVisibilityRestricted =>
      boolean().withDefault(const Constant(false))();

  /// 近期会话概览源版本号；影响概览正文、分支头或可见性的写入同事务递增。
  IntColumn get digestSourceVersion =>
      integer().withDefault(const Constant(0))();

  /// 会话级临时上下文收紧策略（SessionContextPolicy JSON）。
  TextColumn get sessionContextPolicyJson => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// 消息；父子指针构成消息树，parts_json 保存有序内容块。
@DataClassName('MessageRow')
class Messages extends Table {
  TextColumn get id => text()();
  TextColumn get conversationId =>
      text().references(Conversations, #id, onDelete: KeyAction.cascade)();

  /// 消息树父指针；null 表示本会话第一条消息。
  TextColumn get parentId => text().nullable()();

  /// 持久化分支身份标识；根分支恒为 ''，仅产生兄弟分叉时为新分支分配持久 UUID。
  TextColumn get branchId => text().withDefault(const Constant(''))();
  TextColumn get runId => text().nullable()();
  TextColumn get role => textEnum<ChatRole>()();
  TextColumn get status => textEnum<MessageStatus>()();
  TextColumn get partsJson => text().withDefault(const Constant('[]'))();
  TextColumn get modelLabel => text().nullable()();

  IntColumn get thinkingDurationMs => integer().nullable()();

  /// 消息写入时是否处于临时会话模式；为 true 时不随会话切回普通模式而解禁。
  BoolColumn get wasTemporary => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// 附件索引；二进制在 AttachmentStorage，抽取文本另有文件。
@DataClassName('AttachmentRow', companion: 'AttachmentChanges')
class Attachments extends Table {
  TextColumn get id => text()();
  TextColumn get conversationId => text().nullable().references(
    Conversations,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get projectId => text().nullable().references(
    Projects,
    #id,
    onDelete: KeyAction.restrict,
  )();
  TextColumn get kind => text()();
  TextColumn get name => text()();
  TextColumn get mimeType => text()();
  IntColumn get size => integer()();
  TextColumn get localPath => text()();
  TextColumn get sha256 => text().nullable()();
  TextColumn get extractedTextPath => text().nullable()();

  /// 抽取失败的原因（扫描件等）；成功或未尝试为 null。
  TextColumn get extractionError => text().nullable()();
  IntColumn get width => integer().nullable()();
  IntColumn get height => integer().nullable()();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// 运行；保存循环位置与计数，供中断后按已存状态恢复。
@DataClassName('AgentRunRow')
class AgentRuns extends Table {
  TextColumn get id => text()();
  TextColumn get conversationId =>
      text().references(Conversations, #id, onDelete: KeyAction.cascade)();
  TextColumn get assistantId => text().nullable()();

  /// 子代理运行归属的父运行 ID；顶层主运行为 null。
  TextColumn get parentRunId => text().nullable()();

  /// 子代理档案标识（如 explore / research / worker）；主运行为 null。
  TextColumn get agentId => text().nullable()();

  /// 触发该子运行的父工具调用 ID（`delegate_task` 记录 ID），便于卡片实时关联。
  TextColumn get parentToolCallId => text().nullable()();
  TextColumn get inputMessageId => text()();
  TextColumn get currentMessageId => text().nullable()();
  TextColumn get activeToolCallId => text().nullable()();

  /// RunConfiguration 的 JSON；密钥不在其中。
  TextColumn get configurationJson => text()();
  TextColumn get status => textEnum<RunStatus>()();
  TextColumn get finishReason => textEnum<RunFinishReason>().nullable()();
  IntColumn get turnCount => integer().withDefault(const Constant(0))();
  IntColumn get modelAttemptCount => integer().withDefault(const Constant(0))();
  IntColumn get maxTurns => integer()();

  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get finishedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// 工具调用记录：参数、用户决定与结果的唯一业务事实来源。
@DataClassName('ToolCallRow')
class ToolCalls extends Table {
  TextColumn get id => text()();
  TextColumn get runId =>
      text().references(AgentRuns, #id, onDelete: KeyAction.cascade)();
  TextColumn get assistantMessageId => text()();
  TextColumn get resultMessageId => text().nullable()();

  /// 模型协议自己的调用 id，仅用于结果回填。
  TextColumn get providerCallId => text().nullable()();
  TextColumn get toolName => text()();
  TextColumn get argumentsJson => text()();
  TextColumn get sourceJson => text().nullable()();
  TextColumn get permissionJson => text().nullable()();
  TextColumn get providerDataJson => text().nullable()();
  TextColumn get target => text().nullable()();
  TextColumn get channel => textEnum<ExecutionChannel>()();
  TextColumn get defaultPolicy => textEnum<ToolPolicy>()();
  TextColumn get status => textEnum<ToolCallStatus>()();
  TextColumn get decision => textEnum<ToolDecision>().nullable()();
  DateTimeColumn get confirmationRequestedAt => dateTime().nullable()();
  DateTimeColumn get confirmationExpiresAt => dateTime().nullable()();
  DateTimeColumn get decidedAt => dateTime().nullable()();
  TextColumn get result => text().nullable()();

  /// 产物附件 id 列表的 JSON。
  TextColumn get artifactsJson => text().withDefault(const Constant('[]'))();
  TextColumn get errorCode => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get startedAt => dateTime().nullable()();
  DateTimeColumn get finishedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// MCP 配置和发现目录；凭据只保存引用。
@DataClassName('McpServerRow')
class McpServers extends Table {
  TextColumn get id => text()();
  TextColumn get profileJson => text()();
  TextColumn get toolsJson => text().withDefault(const Constant('[]'))();
  TextColumn get protocolVersion => text().nullable()();
  TextColumn get resourcesJson => text().withDefault(const Constant('[]'))();
  TextColumn get resourceTemplatesJson =>
      text().withDefault(const Constant('[]'))();
  TextColumn get promptsJson => text().withDefault(const Constant('[]'))();
  TextColumn get capabilitiesJson => text().withDefault(const Constant('{}'))();
  @override
  Set<Column> get primaryKey => {id};
}

/// Skill 当前安装版本，旧版本由运行快照与文件保留规则管理。
@DataClassName('SkillInstallationRow')
class SkillInstallations extends Table {
  TextColumn get id => text()();
  TextColumn get name => text().unique()();
  TextColumn get snapshotJson => text()();
  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
  BoolColumn get deleting => boolean().withDefault(const Constant(false))();
  DateTimeColumn get installedAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('RuntimeEnvironmentRow')
class RuntimeEnvironments extends Table {
  TextColumn get id => text()();
  TextColumn get configurationJson => text()();
  @override
  Set<Column> get primaryKey => {id};
}

/// SSH 远程主机配置；密码/私钥/口令不入库，按 credentialRef 存 SecureKeyStorage。
@DataClassName('SshProfileRow')
class SshProfiles extends Table {
  TextColumn get id => text()();
  TextColumn get name => text().withLength(min: 1, max: 100)();
  TextColumn get host => text().withLength(min: 1, max: 255)();
  IntColumn get port => integer().withDefault(const Constant(22))();
  TextColumn get username => text().withLength(min: 1, max: 128)();
  TextColumn get authKind => text().withDefault(const Constant('privateKey'))();
  TextColumn get credentialRef => text().nullable()();
  TextColumn get defaultRemoteRoot =>
      text().withDefault(const Constant('/root'))();
  TextColumn get hostKeyType => text().nullable()();
  TextColumn get hostKeyFingerprint => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('WorkspaceRow')
class Workspaces extends Table {
  TextColumn get id => text()();
  TextColumn get name => text().withLength(min: 1, max: 100)();
  TextColumn get environmentId => text()();
  TextColumn get kind => textEnum<WorkspaceKind>().withDefault(
    Constant(WorkspaceKind.session.name),
  )();
  TextColumn get sshProfileId => text().nullable().references(
    SshProfiles,
    #id,
    onDelete: KeyAction.setNull,
  )();
  BoolColumn get deleting => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('ProjectRow')
class Projects extends Table {
  TextColumn get id => text()();
  TextColumn get name => text().withLength(min: 1, max: 100)();
  TextColumn get description => text().withDefault(const Constant(''))();
  TextColumn get instructions => text().withDefault(const Constant(''))();
  TextColumn get workspaceId => text().unique().references(
    Workspaces,
    #id,
    onDelete: KeyAction.restrict,
  )();
  DateTimeColumn get createdAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('WorkspaceCopyRow')
class WorkspaceCopies extends Table {
  TextColumn get workspaceId =>
      text().references(Workspaces, #id, onDelete: KeyAction.cascade)();
  TextColumn get relativePath => text()();
  TextColumn get sourceJson => text()();
  @override
  Set<Column> get primaryKey => {workspaceId, relativePath};
}

@DataClassName('CommandTaskRow')
class CommandTasks extends Table {
  TextColumn get id => text()();
  TextColumn get conversationId =>
      text().references(Conversations, #id, onDelete: KeyAction.cascade)();
  TextColumn get workspaceId =>
      text().references(Workspaces, #id, onDelete: KeyAction.cascade)();
  TextColumn get configurationJson => text()();
  BlobColumn get stdoutTail => blob().nullable()();
  BlobColumn get stderrTail => blob().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

/// 派生摘要与独立请求用量，不替代消息树。
@DataClassName('ContextSummaryRow')
class ContextSummaries extends Table {
  TextColumn get id => text()();
  TextColumn get conversationId =>
      text().references(Conversations, #id, onDelete: KeyAction.cascade)();
  TextColumn get runId => text().nullable()();
  TextColumn get branchEndId => text()();
  TextColumn get coveredIdsJson => text()();
  TextColumn get fingerprint => text()();
  TextColumn get sourceModel => text()();
  IntColumn get version => integer()();
  TextColumn get status => text()();
  TextColumn get content => text()();
  TextColumn get checkpointJson => text().withDefault(const Constant('{}'))();
  DateTimeColumn get createdAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

/// API 用量的唯一持久化事实；不引用可被删除的服务商配置。
@DataClassName('ModelRequestRow')
class ModelRequests extends Table {
  TextColumn get id => text()();
  TextColumn get conversationId =>
      text().references(Conversations, #id, onDelete: KeyAction.cascade)();
  TextColumn get runId => text().nullable()();
  IntColumn get logicalTurn => integer()();
  IntColumn get attemptIndex => integer()();
  TextColumn get purpose => text()();
  TextColumn get status => text()();
  TextColumn get profileId => text()();
  TextColumn get protocol => text()();
  TextColumn get requestedModelId => text()();
  TextColumn get responseModelId => text().nullable()();
  TextColumn get assistantMessageId => text().nullable().unique()();
  TextColumn get summaryId => text().nullable().unique()();
  TextColumn get summaryJobId => text().nullable()();
  TextColumn get usageJson => text().nullable()();
  IntColumn get usageRevision => integer().withDefault(const Constant(0))();
  BoolColumn get usageComplete =>
      boolean().withDefault(const Constant(false))();
  TextColumn get timingJson => text().nullable()();
  TextColumn get contextJson => text()();
  TextColumn get originRequestId => text().nullable()();
  BoolColumn get isInherited => boolean().withDefault(const Constant(false))();
  TextColumn get errorCode => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get startedAt => dateTime().nullable()();
  DateTimeColumn get finishedAt => dateTime().nullable()();
  @override
  Set<Column> get primaryKey => {id};
}

/// 本次升级保留的旧用量原始报告，不参与请求统计或上下文基准。
/// sourceId 只记录归档时的来源，不解析旧口径、不伪造请求身份。
@DataClassName('UsageArchiveRow')
class UsageArchives extends Table {
  TextColumn get conversationId =>
      text().references(Conversations, #id, onDelete: KeyAction.cascade)();
  TextColumn get sourceKind => text()();
  TextColumn get sourceId => text()();
  TextColumn get reportJson => text()();
  @override
  Set<Column> get primaryKey => {conversationId, sourceKind, sourceId};
}

@DataClassName('MemoryEntryRow')
class MemoryEntries extends Table {
  TextColumn get id => text()();
  TextColumn get assistantId => text().nullable()();
  TextColumn get scopeType => text().withDefault(const Constant('global'))();
  TextColumn get ownerId => text().nullable()();
  TextColumn get category => text().withDefault(const Constant('fact'))();
  TextColumn get sourceType =>
      text().withDefault(const Constant('userEdited'))();
  TextColumn get sourceMessageId => text().nullable()();
  TextColumn get sourceRunId => text().nullable()();
  TextColumn get sourcesJson => text().withDefault(const Constant('[]'))();
  IntColumn get revision => integer().withDefault(const Constant(1))();
  BoolColumn get pinned => boolean().withDefault(const Constant(false))();
  BoolColumn get locked => boolean().withDefault(const Constant(false))();
  TextColumn get topic => text().withDefault(const Constant(''))();
  TextColumn get legacyProfileField => text().nullable()();
  BoolColumn get legacyConfirmationUnknown =>
      boolean().withDefault(const Constant(false))();
  DateTimeColumn get expiresAt => dateTime().nullable()();
  DateTimeColumn get confirmedAt => dateTime().nullable()();
  TextColumn get embeddingJson => text().nullable()();
  BlobColumn get embeddingBlob => blob().nullable()();
  TextColumn get embeddingModelKey => text().nullable()();
  IntColumn get embeddingDim => integer().nullable()();
  TextColumn get embeddingContentHash => text().nullable()();
  DateTimeColumn get embeddingUpdatedAt => dateTime().nullable()();
  TextColumn get content => text()();
  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

/// 全局个性化配置单行表（加密库内存储用户档案、指令、偏好、预算与整理策略）。
@DataClassName('PersonalizationConfigRow')
class PersonalizationConfigs extends Table {
  TextColumn get id => text()();
  TextColumn get payloadJson => text().withDefault(const Constant('{}'))();
  DateTimeColumn get updatedAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

/// 基于有效长期记忆条目的可重建派生摘要；源条目变更或停用时同步失效。
@DataClassName('MemorySummaryRow')
class MemorySummaries extends Table {
  TextColumn get id => text()();
  TextColumn get scopeType => text()();
  TextColumn get ownerId => text().nullable()();
  TextColumn get scopeKey => text().withDefault(const Constant(''))();
  TextColumn get content => text()();
  TextColumn get structuredItemsJson => text().nullable()();
  TextColumn get sourceEntryIdsJson =>
      text().withDefault(const Constant('[]'))();
  TextColumn get sourceRevisionsJson =>
      text().withDefault(const Constant('{}'))();
  IntColumn get version => integer().withDefault(const Constant(1))();
  BoolColumn get valid => boolean().withDefault(const Constant(true))();
  TextColumn get sourceModel => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

/// 最小化遗忘抑制记录：阻止自动整理从旧聊天来源重新提取已被拒绝的信息。
@DataClassName('MemorySuppressionRow')
class MemorySuppressions extends Table {
  TextColumn get id => text()();
  TextColumn get scopeType => text()();
  TextColumn get ownerId => text().nullable()();
  TextColumn get fingerprint => text()();
  TextColumn get topicLabel => text()();
  TextColumn get keywordsJson => text().withDefault(const Constant('[]'))();
  TextColumn get sourceMessageIdsJson =>
      text().withDefault(const Constant('[]'))();
  DateTimeColumn get createdAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

/// 长期记忆变更审计记录。
@DataClassName('MemoryChangeLogRow')
class MemoryChangeLogs extends Table {
  TextColumn get id => text()();
  TextColumn get memoryId => text()();
  TextColumn get action => text()();
  TextColumn get actor => text()();
  TextColumn get scopeType => text()();
  TextColumn get ownerId => text().nullable()();
  IntColumn get previousRevision => integer().nullable()();
  IntColumn get newRevision => integer().nullable()();
  TextColumn get batchId => text().nullable()();
  TextColumn get operationId => text().nullable()();
  TextColumn get beforeSnapshotJson => text().nullable()();
  TextColumn get afterSnapshotJson => text().nullable()();
  TextColumn get suppressionId => text().nullable()();
  DateTimeColumn get undoExpiresAt => dateTime().nullable()();
  DateTimeColumn get undoneAt => dateTime().nullable()();
  TextColumn get summary => text()();
  DateTimeColumn get createdAt => dateTime()();
  @override
  Set<Column> get primaryKey => {id};
}

/// 异步记忆整理（Dreaming）会话级增量检查点与持久化待整理/重试调度状态。
@DataClassName('MemoryConsolidationCheckpointRow')
class MemoryConsolidationCheckpoints extends Table {
  TextColumn get conversationId =>
      text().references(Conversations, #id, onDelete: KeyAction.cascade)();
  TextColumn get lastMessageId => text().nullable()();
  DateTimeColumn get lastMessageAt => dateTime().nullable()();
  IntColumn get messageCount => integer().withDefault(const Constant(0))();
  TextColumn get versionHash => text().withDefault(const Constant(''))();
  TextColumn get pendingLastMessageId => text().nullable()();
  IntColumn get pendingMessageCount =>
      integer().withDefault(const Constant(0))();
  DateTimeColumn get dueAt => dateTime().nullable()();
  DateTimeColumn get lastActivityAt => dateTime().nullable()();
  TextColumn get failedBatchHash => text().nullable()();
  IntColumn get consecutiveFailures =>
      integer().withDefault(const Constant(0))();
  DateTimeColumn get nextRetryAt => dateTime().nullable()();
  TextColumn get lastFailureReason => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  @override
  Set<Column> get primaryKey => {conversationId};
}

/// 异步记忆整理（Dreaming）持久化任务队列与独立用量/费用统计。
@DataClassName('MemoryConsolidationJobRow')
class MemoryConsolidationJobs extends Table {
  TextColumn get id => text()();
  TextColumn get idempotencyKey => text().unique()();
  TextColumn get conversationId => text()();
  TextColumn get assistantId => text().nullable()();
  TextColumn get projectId => text().nullable()();
  TextColumn get scopeSnapshotJson =>
      text().withDefault(const Constant('{}'))();
  TextColumn get messageIdsJson => text().withDefault(const Constant('[]'))();
  TextColumn get sourceVersionHash => text()();
  TextColumn get status => text()();
  TextColumn get candidateOpsJson => text().withDefault(const Constant('[]'))();
  TextColumn get modelProfileId => text().nullable()();
  TextColumn get modelId => text().nullable()();
  TextColumn get usageJson => text().nullable()();
  IntColumn get latencyMs => integer().nullable()();
  RealColumn get estimatedCostUsd => real().nullable()();
  TextColumn get errorMessage => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get startedAt => dateTime().nullable()();
  DateTimeColumn get finishedAt => dateTime().nullable()();
  @override
  Set<Column> get primaryKey => {id};
}

/// 侧问线程；挂在主会话下，主会话删除时级联清理，不污染主线消息表。
@DataClassName('SideAskThreadRow')
class SideAskThreads extends Table {
  TextColumn get id => text()();
  TextColumn get conversationId =>
      text().references(Conversations, #id, onDelete: KeyAction.cascade)();
  TextColumn get title => text().withLength(min: 0, max: 200)();
  TextColumn get lastPreview => text().withDefault(const Constant(''))();
  BoolColumn get includeMainContext =>
      boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// 侧问消息；所属侧问线程删除时级联清理。
@DataClassName('SideAskMessageRow')
class SideAskMessages extends Table {
  TextColumn get id => text()();
  TextColumn get threadId =>
      text().references(SideAskThreads, #id, onDelete: KeyAction.cascade)();
  TextColumn get role => textEnum<SideAskRole>()();
  TextColumn get content => text().withDefault(const Constant(''))();
  TextColumn get reasoning => text().nullable()();
  TextColumn get status => textEnum<SideAskMessageStatus>().withDefault(
    Constant(SideAskMessageStatus.completed.name),
  )();
  TextColumn get errorMessage => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// 生成式 UI 的独立交互状态；与不可变消息原文分离持久化，按分支隔离。
@DataClassName('GeneratedUiStateRow')
class GeneratedUiStates extends Table {
  TextColumn get id => text()();
  TextColumn get conversationId =>
      text().references(Conversations, #id, onDelete: KeyAction.cascade)();
  TextColumn get messageId =>
      text().references(Messages, #id, onDelete: KeyAction.cascade)();
  TextColumn get branchScopeKey => text().withDefault(const Constant(''))();
  TextColumn get uiId => text()();
  TextColumn get blockId => text()();
  IntColumn get revision => integer().withDefault(const Constant(1))();
  TextColumn get stateJson => text().withDefault(const Constant('{}'))();
  BoolColumn get submitted => boolean().withDefault(const Constant(false))();
  TextColumn get submittedValuesJson => text().nullable()();
  TextColumn get actionStatesJson => text().withDefault(const Constant('{}'))();
  TextColumn get dataSnapshotsJson =>
      text().withDefault(const Constant('{}'))();
  TextColumn get migratedFromBlockId => text().nullable()();
  TextColumn get migrationSummaryJson => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// 持久化会话分支血缘记录；配合 `messages.branch_id` 保证分支身份绝不因兄弟节点增删漂移。
@DataClassName('ConversationBranchRow')
class ConversationBranches extends Table {
  TextColumn get id => text()();
  TextColumn get conversationId =>
      text().references(Conversations, #id, onDelete: KeyAction.cascade)();
  TextColumn get parentBranchId => text().withDefault(const Constant(''))();
  TextColumn get forkAfterMessageId => text().nullable()();
  TextColumn get rootMessageId => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// 原生可编辑文案块（Writing Block）的独立草稿、版本链与并发冲突状态。
///
/// 主键显式包含 conversationId、branchId、messageId、blockId，杜绝跨消息或跨分支覆盖。
@DataClassName('WritingBlockStateRow')
class WritingBlockStates extends Table {
  TextColumn get id => text()();
  TextColumn get conversationId =>
      text().references(Conversations, #id, onDelete: KeyAction.cascade)();
  TextColumn get messageId =>
      text().references(Messages, #id, onDelete: KeyAction.cascade)();
  TextColumn get branchId => text().withDefault(const Constant(''))();
  TextColumn get draftId => text()();
  TextColumn get blockId => text()();
  TextColumn get versionsJson => text().withDefault(const Constant('[]'))();
  TextColumn get activeVersionId => text().withDefault(const Constant('v1'))();
  TextColumn get localDraftText => text().nullable()();
  TextColumn get localDraftBaseVersionId => text().nullable()();
  TextColumn get conflictPendingVersionId => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// 运行中插话（Steer）与排队（Queue）消息的持久化队列，支持重启安全挂起恢复与幂等防重。
@DataClassName('QueuedChatMessageRow')
class QueuedChatMessages extends Table {
  /// 客户端幂等消息 ID（与最终落库消息协调去重）。
  TextColumn get id => text()();
  TextColumn get conversationId =>
      text().references(Conversations, #id, onDelete: KeyAction.cascade)();
  TextColumn get branchId => text().withDefault(const Constant(''))();

  /// `queue` 或 `steering`。
  TextColumn get kind => text()();
  TextColumn get content => text()();
  TextColumn get attachmentIdsJson =>
      text().withDefault(const Constant('[]'))();
  TextColumn get frozenDraftSnapshotJson => text().nullable()();
  TextColumn get uiEventJson => text().nullable()();
  IntColumn get position => integer().withDefault(const Constant(0))();
  BoolColumn get paused => boolean().withDefault(const Constant(false))();
  BoolColumn get wasTemporary => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// 近期会话轻量概览缓存：仅存当前活跃分支可跨会话引用的摘要片段与尾消息快照，读时复核可见性。
@DataClassName('ConversationDigestRow')
class ConversationDigests extends Table {
  TextColumn get conversationId =>
      text().references(Conversations, #id, onDelete: KeyAction.cascade)();
  TextColumn get branchHeadId => text().nullable()();
  TextColumn get lastCompletedMessageId => text().nullable()();
  TextColumn get validSummaryId => text().nullable()();
  TextColumn get summaryCoveredHash => text().nullable()();
  TextColumn get summaryHash => text().nullable()();
  TextColumn get tailHash => text().nullable()();
  TextColumn get titleHash => text().withDefault(const Constant(''))();
  IntColumn get sourceVersion => integer().withDefault(const Constant(0))();
  TextColumn get summaryExcerpt => text().withDefault(const Constant(''))();
  TextColumn get tailVerbatimJson => text().withDefault(const Constant('[]'))();
  TextColumn get coveredUntilLabel => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {conversationId};
}

/// 聊天输入栏未发送文字草稿：按会话槽位隔离并随加密库持久化，支持跨会话切换与重启恢复。
///
/// 槽位键（[scopeKey]）格式：
/// - 普通新会话：`'new'`（临时新会话：`'new:temporary'`）
/// - 项目内新会话：`'project:<projectId>'`
/// - 已有会话：`'conversation:<conversationId>'`
@DataClassName('ComposerDraftRow')
class ComposerDrafts extends Table {
  TextColumn get scopeKey => text()();
  TextColumn get content => text()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {scopeKey};
}

/// 当前初版业务库。
///
/// 数据库从创建时加密；覆盖安装升级保留业务数据，失败回滚。
@DriftDatabase(
  tables: [
    ProviderProfiles,
    Models,
    Assistants,
    Conversations,
    Messages,
    Attachments,
    AgentRuns,
    ToolCalls,
    McpServers,
    SkillInstallations,
    RuntimeEnvironments,
    SshProfiles,
    Workspaces,
    Projects,
    WorkspaceCopies,
    ContextSummaries,
    ModelRequests,
    UsageArchives,
    MemoryEntries,
    PersonalizationConfigs,
    MemorySummaries,
    MemorySuppressions,
    MemoryChangeLogs,
    MemoryConsolidationCheckpoints,
    MemoryConsolidationJobs,
    CommandTasks,
    SideAskThreads,
    SideAskMessages,
    GeneratedUiStates,
    ConversationBranches,
    WritingBlockStates,
    QueuedChatMessages,
    ConversationDigests,
    ComposerDrafts,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.executor);

  /// schema 变更记录：
  /// 1 初版契约；2 附件抽取错误；3 模型温度；4 MCP 配置与工具来源；5 Skills；6 Linux 环境与工作区；7 上下文、计划与记忆；8 请求用量与上下文检查点；9 会话权限模式与独立扩展启用集合；10 会话工作区与文件来源；11 MCP 按服务整体启用；12 Ubuntu 会话工作区结构；13 调用级权限判定与授权审计；14 后台命令任务与有界日志；15 项目与共享资料；16 会话工作目录覆盖；17 移除计划模式与历史计划表；18 侧问线程与消息表；19 网关扩展配置与模型 top_p/extra_body；20 子代理父子运行关联列；21 会话消息 FTS5 全文搜索索引；22 SSH 远程主机配置与工作区绑定、MCP Resources/Prompts/Capabilities 目录列；23 生成式 UI 状态表与助手级开关列；24 个性化配置、助手身份/策略、临时会话、项目指令、扩展记忆与 FTS5 索引、派生摘要、遗忘抑制、变更日志与自动记忆整理队列；25 Chat/Agent 会话模式、助手三槽位行为模板与文案块开关、持久化分支血缘表与消息分支列、可编辑文案块状态表及运行中插话持久化队列表；26 聊天输入栏跨会话持久化草稿表及旧会话模型选择回填；27 模型请求生成计时与速度口径列（model_requests.timing_json）；28 记忆锁定/主题/小端 Float32 向量与指纹、操作级撤销快照日志、唯一作用域结构化摘要、临时消息持久隔离、私有助手可见性边界及近期会话概览缓存表；29 记忆整理检查点持久化待整理水位、到期时间与失败重试冷却列及旧版近期会话条数兼容保留；30 模型原生音频与视频支持列；31 模型自定义推理等级范围列（models.reasoning_efforts_json）；32 助手级独立对话隐私开关列（assistants.conversation_privacy_enabled）。
  @override
  int get schemaVersion => 32;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onUpgrade: (migrator, from, to) async {
      if (from < 10 || from > 31 || to != 32) {
        throw const OperationFailure('此安装的数据结构不支持直接升级，请保留原数据');
      }
      // 重建被引用的表前关闭外键，事务内校验引用，提交后恢复约束。
      await customStatement('PRAGMA foreign_keys = OFF');
      try {
        await transaction(() async {
          if (from < 15) {
            await migrator.createTable(projects);
            if (from == 10) await upgradeMcpServerScope(this);
            if (from < 12) await upgradeWorkspaceSchema(this, migrator);
            if (from < 13) {
              await migrator.addColumn(toolCalls, toolCalls.permissionJson);
            }
            if (from < 14) await migrator.createTable(commandTasks);
            await upgradeProjectSchema(this, migrator);
          }
          if (from < 16) {
            final cols = {
              for (final row in await customSelect(
                'PRAGMA table_info("conversations")',
              ).get())
                row.read<String>('name'),
            };
            if (!cols.contains('working_directory')) {
              await migrator.addColumn(
                conversations,
                conversations.workingDirectory,
              );
            }
          }
          if (from < 17) {
            final cols = {
              for (final row in await customSelect(
                'PRAGMA table_info("conversations")',
              ).get())
                row.read<String>('name'),
            };
            if (cols.contains('last_execution_mode')) {
              await customStatement(
                'UPDATE conversations '
                'SET permission_mode = CASE '
                "WHEN last_execution_mode IN ('basic', 'fullAccess') THEN last_execution_mode "
                "ELSE 'basic' END "
                "WHERE permission_mode NOT IN ('basic', 'fullAccess')",
              );
              await migrator.dropColumn(conversations, 'last_execution_mode');
            } else {
              await customStatement(
                "UPDATE conversations SET permission_mode = 'basic' "
                "WHERE permission_mode NOT IN ('basic', 'fullAccess')",
              );
            }
            // 移除计划模式时一并收口未结束的计划运行，避免重启后恢复失效的规划流程。
            await customStatement(
              'UPDATE tool_calls '
              "SET status = CASE WHEN status = 'executing' THEN 'failed' ELSE 'cancelled' END, "
              "error_code = 'interrupted', "
              "result = COALESCE(result, '计划模式已移除，未执行的调用已停止。'), "
              "finished_at = COALESCE(finished_at, strftime('%s', 'now')) "
              "WHERE status IN ('prepared', 'awaitingConfirmation', 'executing') "
              'AND run_id IN ('
              'SELECT id FROM agent_runs '
              "WHERE status IN ('running', 'awaitingConfirmation', 'awaitingUser') "
              "AND json_extract(configuration_json, '\$.mode') = 'plan'"
              ')',
            );
            await customStatement(
              "UPDATE messages SET status = 'cancelled' "
              "WHERE status = 'streaming' "
              'AND run_id IN ('
              'SELECT id FROM agent_runs '
              "WHERE status IN ('running', 'awaitingConfirmation', 'awaitingUser') "
              "AND json_extract(configuration_json, '\$.mode') = 'plan'"
              ')',
            );
            await customStatement(
              'UPDATE agent_runs '
              "SET status = 'stopped', finish_reason = 'cancelled', active_tool_call_id = NULL, "
              "finished_at = COALESCE(finished_at, strftime('%s', 'now')) "
              "WHERE status IN ('running', 'awaitingConfirmation', 'awaitingUser') "
              "AND json_extract(configuration_json, '\$.mode') = 'plan'",
            );
            await customStatement(
              'DROP INDEX IF EXISTS idx_plans_conversation',
            );
            await customStatement('DROP TABLE IF EXISTS agent_plans');
          }
          if (from < 18) {
            await migrator.createTable(sideAskThreads);
            await migrator.createTable(sideAskMessages);
          }
          if (from < 19) {
            final profileCols = {
              for (final row in await customSelect(
                'PRAGMA table_info("provider_profiles")',
              ).get())
                row.read<String>('name'),
            };
            if (!profileCols.contains('gateway_config_json')) {
              await migrator.addColumn(
                providerProfiles,
                providerProfiles.gatewayConfigJson,
              );
            }
            final modelCols = {
              for (final row in await customSelect(
                'PRAGMA table_info("models")',
              ).get())
                row.read<String>('name'),
            };
            if (!modelCols.contains('top_p')) {
              await migrator.addColumn(models, models.topP);
            }
            if (!modelCols.contains('extra_body_json')) {
              await migrator.addColumn(models, models.extraBodyJson);
            }
          }
          if (from < 20) {
            final runCols = {
              for (final row in await customSelect(
                'PRAGMA table_info("agent_runs")',
              ).get())
                row.read<String>('name'),
            };
            if (!runCols.contains('parent_run_id')) {
              await migrator.addColumn(agentRuns, agentRuns.parentRunId);
            }
            if (!runCols.contains('agent_id')) {
              await migrator.addColumn(agentRuns, agentRuns.agentId);
            }
            if (!runCols.contains('parent_tool_call_id')) {
              await migrator.addColumn(agentRuns, agentRuns.parentToolCallId);
            }
          }
          if (from < 21) {
            await ensureMessageSearchFtsTables(this);
            await backfillMessageSearchFts(this);
          }
          if (from < 22) {
            await migrator.createTable(sshProfiles);
            final workspaceCols = {
              for (final row in await customSelect(
                'PRAGMA table_info("workspaces")',
              ).get())
                row.read<String>('name'),
            };
            if (!workspaceCols.contains('ssh_profile_id')) {
              await migrator.addColumn(workspaces, workspaces.sshProfileId);
            }
            final mcpCols = {
              for (final row in await customSelect(
                'PRAGMA table_info("mcp_servers")',
              ).get())
                row.read<String>('name'),
            };
            if (!mcpCols.contains('resources_json')) {
              await migrator.addColumn(mcpServers, mcpServers.resourcesJson);
            }
            if (!mcpCols.contains('resource_templates_json')) {
              await migrator.addColumn(
                mcpServers,
                mcpServers.resourceTemplatesJson,
              );
            }
            if (!mcpCols.contains('prompts_json')) {
              await migrator.addColumn(mcpServers, mcpServers.promptsJson);
            }
            if (!mcpCols.contains('capabilities_json')) {
              await migrator.addColumn(mcpServers, mcpServers.capabilitiesJson);
            }
          }
          if (from < 23) {
            final existingTables = {
              for (final row in await customSelect(
                "SELECT name FROM sqlite_master WHERE type = 'table'",
              ).get())
                row.read<String>('name'),
            };
            if (!existingTables.contains('generated_ui_states')) {
              await migrator.createTable(generatedUiStates);
            }
            final assistantCols = {
              for (final row in await customSelect(
                'PRAGMA table_info("assistants")',
              ).get())
                row.read<String>('name'),
            };
            if (!assistantCols.contains('generative_ui_enabled')) {
              await migrator.addColumn(
                assistants,
                assistants.generativeUiEnabled,
              );
            }
          }
          if (from < 24) {
            await upgradePersonalizationSchema(this, migrator);
          }
          if (from < 25) {
            await upgradeChatModeSchema(this, migrator);
          }
          if (from < 26) {
            await upgradeComposerDraftSchema(this, migrator);
          }
          if (from < 27) {
            await upgradeRequestTimingSchema(this, migrator);
          }
          if (from < 28) {
            await upgradeMemoryV27Schema(this, migrator);
          }
          if (from < 29) {
            await upgradeMemoryV29Schema(this, migrator);
          }
          if (from < 30) {
            final modelCols = {
              for (final row in await customSelect(
                'PRAGMA table_info("models")',
              ).get())
                row.read<String>('name'),
            };
            if (!modelCols.contains('supports_audio')) {
              await migrator.addColumn(models, models.supportsAudio);
            }
            if (!modelCols.contains('supports_video')) {
              await migrator.addColumn(models, models.supportsVideo);
            }
          }
          if (from < 31) {
            final modelCols = {
              for (final row in await customSelect(
                'PRAGMA table_info("models")',
              ).get())
                row.read<String>('name'),
            };
            if (!modelCols.contains('reasoning_efforts_json')) {
              await migrator.addColumn(models, models.reasoningEffortsJson);
            }
          }
          if (from < 32) {
            final assistantCols = {
              for (final row in await customSelect(
                'PRAGMA table_info("assistants")',
              ).get())
                row.read<String>('name'),
            };
            if (!assistantCols.contains('conversation_privacy_enabled')) {
              await migrator.addColumn(
                assistants,
                assistants.conversationPrivacyEnabled,
              );
            }
          }
        });
      } finally {
        await customStatement('PRAGMA foreign_keys = ON');
      }
      AppLogger.info('数据库 $from → 32 保数据升级已提交');
    },
    beforeOpen: _prepareDatabase,
  );

  /// 每次打开都确保外键与索引就绪（建表、升级后都会执行）。
  Future<void> _prepareDatabase(OpeningDetails details) async {
    await ensureMessageSearchFtsTables(this);
    await ensureMemorySearchFtsTables(this);
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_generated_ui_states_conv '
      'ON generated_ui_states (conversation_id, branch_scope_key, updated_at DESC)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_generated_ui_states_msg '
      'ON generated_ui_states (message_id, block_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_workspaces_ssh_profile '
      'ON workspaces (ssh_profile_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_ssh_profiles_updated '
      'ON ssh_profiles (updated_at DESC)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_side_ask_threads_conversation '
      'ON side_ask_threads (conversation_id, updated_at DESC)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_side_ask_messages_thread '
      'ON side_ask_messages (thread_id, created_at ASC)',
    );
    await customStatement(
      "UPDATE side_ask_messages SET status = 'cancelled' "
      "WHERE status = 'streaming'",
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_conversations_project '
      'ON conversations (project_id, pinned DESC, updated_at DESC)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_attachments_project '
      'ON attachments (project_id, created_at)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_attachments_conversation '
      'ON attachments (conversation_id, created_at)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_command_tasks_conversation '
      'ON command_tasks (conversation_id, created_at DESC)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_model_requests_conversation ON model_requests (conversation_id, created_at DESC)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_model_requests_run ON model_requests (run_id, purpose, status)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_model_requests_summary ON model_requests (summary_job_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_model_requests_assistant_message ON model_requests (assistant_message_id)',
    );
    // 删除人工核验机制时一并收口其挂起状态；在枚举解码前执行，保留消息和动作记录。
    await customStatement(
      "UPDATE tool_calls SET status = 'failed', error_code = 'interrupted', "
      "result = REPLACE(REPLACE(COALESCE(result, '上次调用没有返回完整结果。'), '请核验', '可读取最新状态'), '结果未确认', '响应未完整返回') "
      "WHERE status = 'unknown'",
    );
    await customStatement(
      "UPDATE agent_runs SET status = 'failed', finish_reason = 'executionError', "
      "finished_at = COALESCE(finished_at, strftime('%s', 'now')) WHERE status = 'awaitingResult'",
    );
    // 防御性归一化：已移除的模式取值在枚举解码前回退为审批模式。
    await customStatement(
      "UPDATE conversations SET permission_mode = 'basic' "
      "WHERE permission_mode NOT IN ('basic', 'fullAccess')",
    );
    await customStatement(
      "UPDATE conversations SET conversation_mode = 'agent' "
      "WHERE conversation_mode NOT IN ('chat', 'agent')",
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_conversation_branches_conv '
      'ON conversation_branches (conversation_id, parent_branch_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_messages_branch '
      'ON messages (conversation_id, branch_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_writing_block_states_conv '
      'ON writing_block_states (conversation_id, branch_id, updated_at DESC)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_writing_block_states_msg '
      'ON writing_block_states (message_id, block_id)',
    );
    await customStatement(
      'CREATE UNIQUE INDEX IF NOT EXISTS idx_writing_block_states_unique '
      'ON writing_block_states (conversation_id, branch_id, message_id, block_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_queued_chat_messages_conv '
      'ON queued_chat_messages (conversation_id, kind, position)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_summaries_conversation ON context_summaries (conversation_id, created_at DESC)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_memory_scope ON memory_entries (assistant_id, enabled, updated_at DESC)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_memory_scope_owner ON memory_entries (scope_type, owner_id, enabled, pinned DESC, updated_at DESC)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_memory_summaries_scope ON memory_summaries (scope_type, owner_id, valid)',
    );
    await customStatement(
      'CREATE UNIQUE INDEX IF NOT EXISTS uq_memory_summaries_scope_key ON memory_summaries (scope_key)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_memory_suppressions_scope ON memory_suppressions (scope_type, owner_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_memory_change_logs_memory ON memory_change_logs (memory_id, created_at DESC)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_memory_change_logs_memory_rev ON memory_change_logs (memory_id, new_revision)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_memory_change_logs_operation ON memory_change_logs (operation_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_memory_change_logs_batch ON memory_change_logs (batch_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_memory_consolidation_jobs_status ON memory_consolidation_jobs (status, created_at DESC)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_memory_consolidation_checkpoints_due ON memory_consolidation_checkpoints (due_at)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_messages_was_temporary ON messages (conversation_id, was_temporary)',
    );
    // 引用约束需要显式打开；索引围绕实际查询建立。
    await customStatement('PRAGMA foreign_keys = ON');
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_conversations_pinned_updated '
      'ON conversations (pinned DESC, updated_at DESC)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_messages_conversation '
      'ON messages (conversation_id, created_at)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_messages_parent ON messages (parent_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_messages_run ON messages (run_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_tool_calls_run ON tool_calls (run_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_tool_calls_status '
      'ON tool_calls (status)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_tool_calls_created '
      'ON tool_calls (created_at)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_agent_runs_conversation '
      'ON agent_runs (conversation_id, status)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_agent_runs_parent '
      'ON agent_runs (parent_run_id, created_at DESC)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_agent_runs_parent_call '
      'ON agent_runs (parent_tool_call_id)',
    );
  }

  /// 校验实际链接的 SQLite 支持加密；上游 sqlite3 没有 cipher pragma。
  Future<void> assertEncryptionAvailable() async {
    final rows = await customSelect('PRAGMA cipher;').get();
    if (rows.isEmpty) {
      throw StateError('数据库未启用加密：PRAGMA cipher 无结果');
    }
  }
}

/// 打开设备上的加密数据库；密钥由 [DatabaseKey] 提供。
///
/// [background] 为 true 时在后台 isolate 打开与执行 PRAGMA（生产路径，
/// 不阻塞首帧）；widget 测试的 fake-async 环境无法驱动后台 isolate，
/// 此时传 false 在同 isolate 打开。
AppDatabase openAppDatabase({
  required String path,
  required String hexKey,
  bool background = true,
  bool logStatements = false,
}) {
  final file = File(path);
  // ignore: prefer_function_declarations_over_variables
  final setup = (rawDb) {
    rawDb.execute(sqliteKeyPragma(hexKey));
    rawDb.execute('PRAGMA journal_mode = WAL;');
    rawDb.execute('PRAGMA synchronous = NORMAL;');
  };

  final executor = background
      ? NativeDatabase.createInBackground(
          file,
          setup: setup,
          logStatements: logStatements,
        )
      : NativeDatabase(file, setup: setup, logStatements: logStatements);
  return AppDatabase(executor);
}

// 本地库打开失败需要明确提示和手动重试，自动重试不能修复结构或密钥。
Duration? _databaseRetry(int retryCount, Object error) => null;

@Riverpod(keepAlive: true, retry: _databaseRetry)
Future<AppDatabase> appDatabase(Ref ref) async {
  try {
    final directory = await getApplicationDocumentsDirectory();
    final database = await openDeviceDatabase(
      directory: directory,
      keyStore: const SecureKeyStore(),
    );
    if (!ref.mounted) {
      await database.close();
      throw const StorageFailure('数据库加载已取消');
    }
    ref.onDispose(database.close);
    return database;
  } on Failure {
    rethrow;
  } on Exception catch (e, st) {
    AppLogger.error('打开数据库失败 (${e.runtimeType})', null, st);
    throw StorageFailure('打开数据库失败', cause: e);
  }
}

/// 打开设备上的加密数据库，并保证它确实是加密库。
///
/// 数据库从创建时加密，因此磁盘上的文件必须是密文（SQLite3MultipleCiphers
/// 的头部不是 `SQLite format 3`）。若遇见明文文件——例如未加密的原型库——
/// 它不是本应用的数据格式，连同旧密钥一并清理后重建；否则它会被当成明文
/// 库打开，密钥形同虚设，表结构也对不上。
Future<AppDatabase> openDeviceDatabase({
  required Directory directory,
  required KeyStore keyStore,
  bool background = true,
}) async {
  final path = p.join(directory.path, 'phase.sqlite');
  final key = DatabaseKey(keyStore);
  if (isPlaintextDatabase(path)) {
    AppLogger.warning('检测到非加密数据库文件，清理后重建：$path');
    await key.delete();
    _deleteDatabaseFiles(path);
  }
  final hexKey = await key.readOrCreate();
  final database = openAppDatabase(
    path: path,
    hexKey: hexKey,
    background: background,
  );
  try {
    await database.assertEncryptionAvailable();
    return database;
  } catch (_) {
    await database.close();
    rethrow;
  }
}

/// 文件是否为明文 SQLite 库（SQLite3MultipleCiphers 的密文没有这个文件头）。
bool isPlaintextDatabase(String path) {
  final file = File(path);
  if (!file.existsSync()) return false;
  final RandomAccessFile handle;
  try {
    handle = file.openSync();
  } on FileSystemException {
    return false;
  }
  try {
    if (handle.lengthSync() < 16) return false;
    final header = handle.readSync(16);
    return utf8.decode(header, allowMalformed: true) == 'SQLite format 3\x00';
  } finally {
    handle.closeSync();
  }
}

void _deleteDatabaseFiles(String path) {
  for (final suffix in const ['', '-wal', '-shm', '-journal']) {
    final file = File('$path$suffix');
    try {
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException catch (e, st) {
      AppLogger.error('清理数据库文件失败 (${e.runtimeType})', null, st);
    }
  }
}
