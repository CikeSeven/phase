import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/error/failure.dart';
import '../../data/models/conversation_mode.dart';
import '../../data/models/model_selection.dart' as model;
import '../../data/models/permission_mode.dart';
import '../../data/models/personalization.dart';
import '../settings/default_conversation_mode_controller.dart';
import '../settings/default_permission_mode_controller.dart';
import 'conversation_providers.dart';
part 'active_conversation.g.dart';

/// 当前会话状态：会话 id 与新会话的助手、显式模型选择。
///
/// 单独成状态：会话选择既影响聊天控制器，也影响助手/模型解析，
/// 由它避免「选择依赖会话、会话依赖选择」的循环。
class ActiveConversationState {
  const ActiveConversationState({
    this.conversationId,
    this.projectId,
    this.draftAssistantId,
    this.draftModelSelection,
    this.draftPermissions,
    this.draftConversationMode,
    this.draftWorkingDirectory,
    this.draftTemporary = false,
    this.draftSessionPolicy,
  });

  /// 当前打开的会话；null 表示新会话（尚未落库）。
  final String? conversationId;
  final String? projectId;

  /// 本次会话显式选定的助手，切到其他会话时清空。
  final String? draftAssistantId;

  /// 新会话确认的模型选择；建会话时保存到 modelSelectionOverride。
  final model.ModelSelection? draftModelSelection;

  /// 新会话尚未落库前显式覆盖的权限模式；为 null 时跟随设置中的默认权限。
  final PermissionSelection? draftPermissions;

  /// 新会话尚未落库前显式覆盖的对话模式；为 null 时普通会话跟随默认设置、项目会话默认 Agent。
  final ConversationMode? draftConversationMode;

  /// 新会话尚未落库前手动选择的工作目录（cwd）；为 null 表示默认工作区目录。
  final String? draftWorkingDirectory;

  /// 新会话是否为临时会话（不读写记忆与跨会话历史，不进入自动整理）。
  final bool draftTemporary;

  /// 新会话尚未落库前的临时上下文限制策略。
  final SessionContextPolicy? draftSessionPolicy;
}

@Riverpod(keepAlive: true)
class ActiveConversation extends _$ActiveConversation {
  @override
  ActiveConversationState build() => const ActiveConversationState();

  /// 打开某个已有会话；草稿助手不再需要。
  void open(String conversationId, {String? projectId}) {
    state = ActiveConversationState(
      conversationId: conversationId,
      projectId: projectId,
    );
  }

  /// 回到新会话状态（或开始新的会话 / 临时会话）。
  void clear({String? projectId, bool isTemporary = false}) =>
      state = ActiveConversationState(
        projectId: projectId,
        draftTemporary: isTemporary,
      );

  void restore(ActiveConversationState previous) => state = previous;

  /// 发送后新会话已有 id：记录它，并保留本次会话选定的助手。
  void adopt(String conversationId) {
    state = ActiveConversationState(
      conversationId: conversationId,
      projectId: state.projectId,
      draftAssistantId: state.draftAssistantId,
    );
  }

  /// 本次会话选定的助手（新会话尚未落库、或刚切换时）。
  void draftAssistant(String assistantId) {
    state = ActiveConversationState(
      conversationId: state.conversationId,
      projectId: state.projectId,
      draftAssistantId: assistantId,
      draftModelSelection: state.draftModelSelection,
      draftPermissions: state.draftPermissions,
      draftConversationMode: state.draftConversationMode,
      draftWorkingDirectory: state.draftWorkingDirectory,
      draftTemporary: state.draftTemporary,
      draftSessionPolicy: state.draftSessionPolicy,
    );
  }

  void draftPermissionMode(PermissionMode mode) {
    if (state.conversationId != null) {
      throw StateError('Not a draft conversation');
    }
    state = ActiveConversationState(
      projectId: state.projectId,
      draftAssistantId: state.draftAssistantId,
      draftModelSelection: state.draftModelSelection,
      draftPermissions: PermissionSelection(mode: mode),
      draftConversationMode: state.draftConversationMode,
      draftWorkingDirectory: state.draftWorkingDirectory,
      draftTemporary: state.draftTemporary,
      draftSessionPolicy: state.draftSessionPolicy,
    );
  }

  void draftConversationMode(ConversationMode mode) {
    if (state.conversationId != null) {
      throw StateError('Not a draft conversation');
    }
    state = ActiveConversationState(
      projectId: state.projectId,
      draftAssistantId: state.draftAssistantId,
      draftModelSelection: state.draftModelSelection,
      draftPermissions: state.draftPermissions,
      draftConversationMode: mode,
      draftWorkingDirectory: state.draftWorkingDirectory,
      draftTemporary: state.draftTemporary,
      draftSessionPolicy: state.draftSessionPolicy,
    );
  }

  void draftWorkingDirectory(String? workingDirectory) {
    if (state.conversationId != null) {
      throw StateError('Not a draft conversation');
    }
    state = ActiveConversationState(
      projectId: state.projectId,
      draftAssistantId: state.draftAssistantId,
      draftModelSelection: state.draftModelSelection,
      draftPermissions: state.draftPermissions,
      draftConversationMode: state.draftConversationMode,
      draftWorkingDirectory: workingDirectory,
      draftTemporary: state.draftTemporary,
      draftSessionPolicy: state.draftSessionPolicy,
    );
  }

  void draftTemporary(bool isTemporary) {
    if (state.conversationId != null) {
      throw StateError('Not a draft conversation');
    }
    state = ActiveConversationState(
      projectId: state.projectId,
      draftAssistantId: state.draftAssistantId,
      draftModelSelection: state.draftModelSelection,
      draftPermissions: state.draftPermissions,
      draftConversationMode: state.draftConversationMode,
      draftWorkingDirectory: state.draftWorkingDirectory,
      draftTemporary: isTemporary,
      draftSessionPolicy: state.draftSessionPolicy,
    );
  }

  void draftSessionPolicy(SessionContextPolicy? policy) {
    if (state.conversationId != null) {
      throw StateError('Not a draft conversation');
    }
    state = ActiveConversationState(
      projectId: state.projectId,
      draftAssistantId: state.draftAssistantId,
      draftModelSelection: state.draftModelSelection,
      draftPermissions: state.draftPermissions,
      draftConversationMode: state.draftConversationMode,
      draftWorkingDirectory: state.draftWorkingDirectory,
      draftTemporary: state.draftTemporary,
      draftSessionPolicy: policy,
    );
  }

  void draftModel(model.ModelSelection selection) {
    if (state.conversationId != null) {
      throw StateError('Not a draft conversation');
    }
    state = ActiveConversationState(
      projectId: state.projectId,
      draftAssistantId: state.draftAssistantId,
      draftModelSelection: selection,
      draftPermissions: state.draftPermissions,
      draftConversationMode: state.draftConversationMode,
      draftWorkingDirectory: state.draftWorkingDirectory,
      draftTemporary: state.draftTemporary,
      draftSessionPolicy: state.draftSessionPolicy,
    );
  }
}

/// UI 的单一工作目录来源；null 表示按当前会话或项目默认工作区。
@Riverpod(dependencies: [ActiveConversation, conversationThread])
AsyncValue<String?> conversationWorkingDirectory(Ref ref) {
  final active = ref.watch(activeConversationProvider);
  final id = active.conversationId;
  if (id == null) return AsyncData(active.draftWorkingDirectory);
  return ref.watch(
    conversationThreadProvider(id).select(
      (value) => value.whenData((thread) {
        if (thread == null) throw const OperationFailure('会话已不存在');
        return thread.conversation.workingDirectory;
      }),
    ),
  );
}

/// UI 的单一模式来源；已有会话加载失败时不能伪装为审批模式。
@Riverpod(
  dependencies: [
    ActiveConversation,
    conversationThread,
    DefaultPermissionModeController,
  ],
)
AsyncValue<PermissionSelection> conversationPermissions(Ref ref) {
  final active = ref.watch(activeConversationProvider);
  final id = active.conversationId;
  if (id == null) {
    final defaultMode = ref.watch(defaultPermissionModeControllerProvider);
    return AsyncData(
      active.draftPermissions ?? PermissionSelection(mode: defaultMode),
    );
  }
  return ref.watch(
    conversationThreadProvider(id).select(
      (value) => value.whenData((thread) {
        if (thread == null) throw const OperationFailure('会话已不存在');
        return thread.conversation.permissions;
      }),
    ),
  );
}

/// UI 的单一对话模式来源（Chat / Agent）；与权限模式完全独立。
@Riverpod(
  dependencies: [
    ActiveConversation,
    conversationThread,
    DefaultConversationModeController,
  ],
)
AsyncValue<ConversationMode> conversationMode(Ref ref) {
  final active = ref.watch(activeConversationProvider);
  final id = active.conversationId;
  if (id == null) {
    if (active.draftConversationMode != null) {
      return AsyncData(active.draftConversationMode!);
    }
    if (active.projectId != null) {
      return const AsyncData(ConversationMode.agent);
    }
    return AsyncData(ref.watch(defaultConversationModeControllerProvider));
  }
  return ref.watch(
    conversationThreadProvider(id).select(
      (value) => value.whenData((thread) {
        if (thread == null) throw const OperationFailure('会话已不存在');
        return thread.conversation.conversationMode;
      }),
    ),
  );
}
