import '../models/memory_entry.dart';
import '../models/permission_mode.dart';
import '../models/personalization.dart';
import '../models/tool_permission.dart';

import 'dart:convert';

import 'package:drift/drift.dart';

import '../datasources/local/app_database.dart';
import '../models/agent_run.dart';
import '../models/api_protocol.dart';
import '../models/assistant.dart';
import '../models/attachment.dart';
import '../models/behavior_template_config.dart';
import '../models/chat_message.dart';
import '../models/conversation.dart';
import '../models/message_part.dart';
import '../models/model_selection.dart';
import '../models/openai_compat.dart';
import '../models/profile_model.dart';
import '../models/provider_gateway.dart';
import '../models/provider_profile.dart';
import '../models/reasoning_effort.dart';
import '../models/token_usage.dart';
import '../models/tool_call_record.dart';
import '../models/tool_arguments_json.dart';
import '../models/tool_source.dart';

/// drift 行与业务模型之间的映射；JSON 列在此处集中编解码。
///
/// 解码失败抛出 [FormatException]（数据损坏），由 repository 转成 Failure。

Conversation conversationFromRow(ConversationRow row) => Conversation(
  workspaceId: row.workspaceId,
  workingDirectory: row.workingDirectory,
  projectId: row.projectId,
  id: row.id,
  title: row.title,
  assistantId: row.assistantId,
  currentMessageId: row.currentMessageId,
  modelSelectionOverride: _decodeSelection(row.selectionJson),
  pinned: row.pinned,
  isTemporary: row.isTemporary,
  assistantVisibilityRestricted: row.assistantVisibilityRestricted,
  digestSourceVersion: row.digestSourceVersion,
  sessionContextPolicy: _decodeSessionContextPolicy(
    row.sessionContextPolicyJson,
  ),
  permissions: PermissionSelection(mode: row.permissionMode),
  conversationMode: row.conversationMode,
  createdAt: row.createdAt,
  updatedAt: row.updatedAt,
);

ChatMessage messageFromRow(MessageRow row, [ModelRequestRow? request]) =>
    messageFromRowWithUsage(
      row,
      requestId: request?.id,
      usageJson: request?.usageJson,
    );

ChatMessage messageFromRowWithUsage(
  MessageRow row, {
  String? requestId,
  String? usageJson,
}) => ChatMessage(
  id: row.id,
  conversationId: row.conversationId,
  parentId: row.parentId,
  branchId: row.branchId,
  runId: row.runId,
  role: row.role,
  status: row.status,
  parts: decodeMessageParts(jsonDecode(row.partsJson)),
  modelLabel: row.modelLabel,
  requestId: requestId,
  usage: usageJson == null ? null : TokenUsage.fromJson(_decodeMap(usageJson)),
  thinkingDurationMs: row.thinkingDurationMs,
  wasTemporary: row.wasTemporary,
  createdAt: row.createdAt,
);

Assistant assistantFromRow(AssistantRow row) => Assistant(
  id: row.id,
  name: row.name,
  avatar: row.avatar,
  bio: row.bio,
  identity: row.identity,
  persona: row.persona,
  styleOverride: row.styleOverride,
  systemPrompt: row.systemPrompt,
  defaultModelSelection: _decodeSelection(row.defaultSelectionJson),
  mcpServerIds: _decodeStringList(row.mcpServerIdsJson).toSet(),
  memoryScope: MemoryScope.values.byName(row.memoryScope),
  contextPolicy: _decodeAssistantContextPolicy(row.contextPolicyJson),
  skillIds: (jsonDecode(row.skillIdsJson) as List).cast<String>().toSet(),
  generativeUiEnabled: row.generativeUiEnabled,
  behaviorTemplateConfig: AssistantBehaviorTemplateConfig.decodeNullable(
    row.behaviorTemplateConfigJson,
  ),
  writingBlockEnabled: row.writingBlockEnabled,
  conversationPrivacyEnabled: row.conversationPrivacyEnabled,
  createdAt: row.createdAt,
);

Attachment attachmentFromRow(AttachmentRow row) => Attachment(
  id: row.id,
  conversationId: row.conversationId,
  projectId: row.projectId,
  kind: attachmentKindFromName(row.kind),
  name: row.name,
  mimeType: row.mimeType,
  size: row.size,
  localPath: row.localPath,
  sha256: row.sha256,
  extractedTextPath: row.extractedTextPath,
  extractionError: row.extractionError,
  width: row.width,
  height: row.height,
  createdAt: row.createdAt,
);

ToolCallRecord toolCallFromRow(ToolCallRow row) => ToolCallRecord(
  id: row.id,
  runId: row.runId,
  assistantMessageId: row.assistantMessageId,
  resultMessageId: row.resultMessageId,
  providerCallId: row.providerCallId,
  toolName: row.toolName,
  source: row.sourceJson == null
      ? null
      : ToolSource.fromJson(_decodeMap(row.sourceJson!)),
  permission: row.permissionJson == null
      ? null
      : ToolPermissionDecision.fromJson(_decodeMap(row.permissionJson!)),
  arguments: freezeJson(_decodeMap(row.argumentsJson)),
  originalArgumentsJson:
      row.providerDataJson != null && row.argumentsJson.length <= 65536
      ? row.argumentsJson
      : null,
  providerData: row.providerDataJson == null
      ? null
      : _decodeMap(row.providerDataJson!),
  target: row.target,
  channel: row.channel,
  defaultPolicy: row.defaultPolicy,
  status: row.status,
  decision: row.decision,
  confirmationRequestedAt: row.confirmationRequestedAt,
  confirmationExpiresAt: row.confirmationExpiresAt,
  decidedAt: row.decidedAt,
  result: row.result,
  artifacts: _decodeStringList(row.artifactsJson),
  errorCode: row.errorCode,
  createdAt: row.createdAt,
  startedAt: row.startedAt,
  finishedAt: row.finishedAt,
);

AgentRun agentRunFromRow(AgentRunRow row) => AgentRun(
  id: row.id,
  conversationId: row.conversationId,
  assistantId: row.assistantId,
  parentRunId: row.parentRunId,
  agentId: row.agentId,
  parentToolCallId: row.parentToolCallId,
  inputMessageId: row.inputMessageId,
  currentMessageId: row.currentMessageId,
  activeToolCallId: row.activeToolCallId,
  configuration: RunConfiguration.fromJson(
    jsonDecode(row.configurationJson) as Map<String, dynamic>,
  ),
  status: row.status,
  finishReason: row.finishReason,
  turnCount: row.turnCount,
  modelAttemptCount: row.modelAttemptCount,
  maxTurns: row.maxTurns,
  createdAt: row.createdAt,
  finishedAt: row.finishedAt,
);

ProviderProfile providerProfileFromRow(
  ProviderProfileRow row,
  List<ProfileModel> models,
) => ProviderProfile(
  id: row.id,
  name: row.name,
  protocol: apiProtocolFromName(row.protocol),
  baseUrl: row.baseUrl,
  requiresKey: row.requiresKey,
  presetId: row.presetId,
  models: models,
  defaultModel: row.defaultModel,
  compatOverrides: row.compatJson == null
      ? null
      : OpenAiCompat.fromJson(_decodeMap(row.compatJson!)),
  gatewayConfig: ProviderGatewayConfig.decode(row.gatewayConfigJson),
  createdAt: row.createdAt,
);

ProfileModel profileModelFromRow(ModelRow row) => ProfileModel(
  id: row.modelId,
  displayName: row.displayName,
  enabled: row.enabled,
  supportsReasoning: row.supportsReasoning,
  reasoningEfforts: _decodeReasoningEfforts(row.reasoningEffortsJson),
  supportsTools: row.supportsTools,
  supportsImages: row.supportsImages,
  supportsAudio: row.supportsAudio,
  supportsVideo: row.supportsVideo,
  contextWindow: row.contextWindow,
  maxOutputTokens: row.maxOutputTokens,
  temperature: row.temperature,
  topP: row.topP,
  extraBody: _decodeExtraBody(row.extraBodyJson),
);

List<ReasoningEffort>? _decodeReasoningEfforts(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  try {
    return parseReasoningEffortsJson(jsonDecode(raw));
  } on FormatException {
    return null;
  }
}

Map<String, dynamic>? _decodeExtraBody(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  try {
    return sanitizeExtraBody(jsonDecode(raw));
  } on FormatException {
    return null;
  }
}

// --- companion 构造 ---

ModelsCompanion modelCompanion(String profileId, ProfileModel model) {
  final encodedEfforts = encodeReasoningEffortsJson(model.reasoningEfforts);
  return ModelsCompanion(
    profileId: Value(profileId),
    modelId: Value(model.id),
    displayName: Value(model.displayName),
    enabled: Value(model.enabled),
    supportsReasoning: Value(model.supportsReasoning),
    reasoningEffortsJson: Value(
      encodedEfforts == null ? null : jsonEncode(encodedEfforts),
    ),
    supportsTools: Value(model.supportsTools),
    supportsImages: Value(model.supportsImages),
    supportsAudio: Value(model.supportsAudio),
    supportsVideo: Value(model.supportsVideo),
    contextWindow: Value(model.contextWindow),
    maxOutputTokens: Value(model.maxOutputTokens),
    temperature: Value(model.temperature),
    topP: Value(model.topP),
    extraBodyJson: Value(
      model.extraBody == null || model.extraBody!.isEmpty
          ? null
          : jsonEncode(model.extraBody),
    ),
  );
}

ConversationsCompanion conversationCompanion(Conversation conversation) =>
    ConversationsCompanion(
      id: Value(conversation.id),
      assistantId: Value(conversation.assistantId),
      workspaceId: Value(conversation.workspaceId),
      workingDirectory: Value(conversation.workingDirectory),
      projectId: Value(conversation.projectId),
      title: Value(conversation.title),
      currentMessageId: Value(conversation.currentMessageId),
      selectionJson: Value(
        _encodeSelection(conversation.modelSelectionOverride),
      ),
      pinned: Value(conversation.pinned),
      isTemporary: Value(conversation.isTemporary),
      assistantVisibilityRestricted: Value(
        conversation.assistantVisibilityRestricted,
      ),
      digestSourceVersion: Value(conversation.digestSourceVersion),
      sessionContextPolicyJson: Value(
        conversation.sessionContextPolicy == null ||
                conversation.sessionContextPolicy!.isDefault
            ? null
            : jsonEncode(conversation.sessionContextPolicy!.toJson()),
      ),
      permissionMode: Value(conversation.permissions.mode),
      conversationMode: Value(conversation.conversationMode),
      createdAt: Value(conversation.createdAt),
      updatedAt: Value(conversation.updatedAt),
    );

MessagesCompanion messageCompanion(ChatMessage message) => MessagesCompanion(
  id: Value(message.id),
  conversationId: Value(message.conversationId),
  parentId: Value(message.parentId),
  branchId: Value(message.branchId),
  runId: Value(message.runId),
  role: Value(message.role),
  status: Value(message.status),
  partsJson: Value(encodeMessageParts(message.parts)),
  modelLabel: Value(message.modelLabel),
  thinkingDurationMs: Value(message.thinkingDurationMs),
  wasTemporary: Value(message.wasTemporary),
  createdAt: Value(message.createdAt),
);

AssistantsCompanion assistantCompanion(Assistant assistant) =>
    AssistantsCompanion(
      id: Value(assistant.id),
      name: Value(assistant.name),
      avatar: Value(assistant.avatar),
      bio: Value(assistant.bio),
      identity: Value(assistant.identity),
      persona: Value(assistant.persona),
      styleOverride: Value(assistant.styleOverride),
      systemPrompt: Value(assistant.systemPrompt),
      defaultSelectionJson: Value(
        _encodeSelection(assistant.defaultModelSelection),
      ),
      mcpServerIdsJson: Value(jsonEncode(assistant.mcpServerIds.toList())),
      memoryScope: Value(assistant.memoryScope.name),
      contextPolicyJson: Value(
        assistant.contextPolicy == null
            ? null
            : jsonEncode(assistant.contextPolicy!.toJson()),
      ),
      skillIdsJson: Value(jsonEncode(assistant.skillIds.toList())),
      generativeUiEnabled: Value(assistant.generativeUiEnabled),
      behaviorTemplateConfigJson: Value(
        AssistantBehaviorTemplateConfig.encodeNullable(
          assistant.behaviorTemplateConfig,
        ),
      ),
      writingBlockEnabled: Value(assistant.writingBlockEnabled),
      conversationPrivacyEnabled: Value(assistant.conversationPrivacyEnabled),
      createdAt: Value(assistant.createdAt),
    );

AgentRunsCompanion agentRunCompanion(AgentRun run) => AgentRunsCompanion(
  id: Value(run.id),
  conversationId: Value(run.conversationId),
  assistantId: Value(run.assistantId),
  parentRunId: Value(run.parentRunId),
  agentId: Value(run.agentId),
  parentToolCallId: Value(run.parentToolCallId),
  inputMessageId: Value(run.inputMessageId),
  currentMessageId: Value(run.currentMessageId),
  activeToolCallId: Value(run.activeToolCallId),
  configurationJson: Value(jsonEncode(run.configuration.toJson())),
  status: Value(run.status),
  finishReason: Value(run.finishReason),
  turnCount: Value(run.turnCount),
  modelAttemptCount: Value(run.modelAttemptCount),
  maxTurns: Value(run.maxTurns),
  createdAt: Value(run.createdAt),
  finishedAt: Value(run.finishedAt),
);

ToolCallsCompanion toolCallCompanion(ToolCallRecord record) =>
    ToolCallsCompanion(
      id: Value(record.id),
      runId: Value(record.runId),
      assistantMessageId: Value(record.assistantMessageId),
      resultMessageId: Value(record.resultMessageId),
      providerCallId: Value(record.providerCallId),
      toolName: Value(record.toolName),
      sourceJson: Value(
        record.source == null ? null : jsonEncode(record.source!.toJson()),
      ),
      permissionJson: Value(
        record.permission == null
            ? null
            : jsonEncode(record.permission!.toJson()),
      ),
      argumentsJson: Value(
        encodeToolArguments(record.arguments, record.originalArgumentsJson),
      ),
      providerDataJson: Value(
        record.providerData == null ? null : jsonEncode(record.providerData),
      ),
      target: Value(record.target),
      channel: Value(record.channel),
      defaultPolicy: Value(record.defaultPolicy),
      status: Value(record.status),
      decision: Value(record.decision),
      confirmationRequestedAt: Value(record.confirmationRequestedAt),
      confirmationExpiresAt: Value(record.confirmationExpiresAt),
      decidedAt: Value(record.decidedAt),
      result: Value(record.result),
      artifactsJson: Value(jsonEncode(record.artifacts)),
      errorCode: Value(record.errorCode),
      createdAt: Value(record.createdAt),
      startedAt: Value(record.startedAt),
      finishedAt: Value(record.finishedAt),
    );

AttachmentsCompanion attachmentCompanion(Attachment attachment) =>
    AttachmentsCompanion(
      id: Value(attachment.id),
      conversationId: Value(attachment.conversationId),
      projectId: Value(attachment.projectId),
      kind: Value(attachment.kind.name),
      name: Value(attachment.name),
      mimeType: Value(attachment.mimeType),
      size: Value(attachment.size),
      localPath: Value(attachment.localPath),
      sha256: Value(attachment.sha256),
      extractedTextPath: Value(attachment.extractedTextPath),
      extractionError: Value(attachment.extractionError),
      width: Value(attachment.width),
      height: Value(attachment.height),
      createdAt: Value(attachment.createdAt),
    );

// --- JSON 列 ---

String? _encodeSelection(ModelSelection? selection) =>
    selection == null ? null : jsonEncode(selection.toJson());

ModelSelection? _decodeSelection(String? json) {
  if (json == null || json.isEmpty) return null;
  return ModelSelection.fromJson(_decodeMap(json));
}

AssistantContextPolicy? _decodeAssistantContextPolicy(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  try {
    return AssistantContextPolicy.fromJson(_decodeMap(raw));
  } on FormatException {
    return null;
  }
}

SessionContextPolicy _decodeSessionContextPolicy(String? raw) {
  if (raw == null || raw.isEmpty) return const SessionContextPolicy();
  try {
    return SessionContextPolicy.fromJson(_decodeMap(raw));
  } on FormatException {
    return const SessionContextPolicy();
  }
}

Map<String, dynamic> _decodeMap(String json) =>
    jsonDecode(json) as Map<String, dynamic>;

List<String> _decodeStringList(String json) => [
  for (final item in jsonDecode(json) as List) item as String,
];
