// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'active_conversation.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(ActiveConversation)
final activeConversationProvider = ActiveConversationProvider._();

final class ActiveConversationProvider
    extends $NotifierProvider<ActiveConversation, ActiveConversationState> {
  ActiveConversationProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'activeConversationProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$activeConversationHash();

  @$internal
  @override
  ActiveConversation create() => ActiveConversation();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(ActiveConversationState value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<ActiveConversationState>(value),
    );
  }
}

String _$activeConversationHash() =>
    r'170719a7de7860d72949d24869ca520fa542a2bd';

abstract class _$ActiveConversation extends $Notifier<ActiveConversationState> {
  ActiveConversationState build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref =
        this.ref as $Ref<ActiveConversationState, ActiveConversationState>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<ActiveConversationState, ActiveConversationState>,
              ActiveConversationState,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}

/// UI 的单一工作目录来源；null 表示按当前会话或项目默认工作区。

@ProviderFor(conversationWorkingDirectory)
final conversationWorkingDirectoryProvider =
    ConversationWorkingDirectoryProvider._();

/// UI 的单一工作目录来源；null 表示按当前会话或项目默认工作区。

final class ConversationWorkingDirectoryProvider
    extends
        $FunctionalProvider<
          AsyncValue<String?>,
          AsyncValue<String?>,
          AsyncValue<String?>
        >
    with $Provider<AsyncValue<String?>> {
  /// UI 的单一工作目录来源；null 表示按当前会话或项目默认工作区。
  ConversationWorkingDirectoryProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'conversationWorkingDirectoryProvider',
        isAutoDispose: true,
        dependencies: <ProviderOrFamily>[
          activeConversationProvider,
          conversationThreadProvider,
        ],
        $allTransitiveDependencies: <ProviderOrFamily>[
          ConversationWorkingDirectoryProvider.$allTransitiveDependencies0,
          ConversationWorkingDirectoryProvider.$allTransitiveDependencies1,
        ],
      );

  static final $allTransitiveDependencies0 = activeConversationProvider;
  static final $allTransitiveDependencies1 = conversationThreadProvider;

  @override
  String debugGetCreateSourceHash() => _$conversationWorkingDirectoryHash();

  @$internal
  @override
  $ProviderElement<AsyncValue<String?>> $createElement(
    $ProviderPointer pointer,
  ) => $ProviderElement(pointer);

  @override
  AsyncValue<String?> create(Ref ref) {
    return conversationWorkingDirectory(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(AsyncValue<String?> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<AsyncValue<String?>>(value),
    );
  }
}

String _$conversationWorkingDirectoryHash() =>
    r'1377512718fb4fdb4a943fd2ddedb02ee232c180';

/// UI 的单一模式来源；已有会话加载失败时不能伪装为审批模式。

@ProviderFor(conversationPermissions)
final conversationPermissionsProvider = ConversationPermissionsProvider._();

/// UI 的单一模式来源；已有会话加载失败时不能伪装为审批模式。

final class ConversationPermissionsProvider
    extends
        $FunctionalProvider<
          AsyncValue<PermissionSelection>,
          AsyncValue<PermissionSelection>,
          AsyncValue<PermissionSelection>
        >
    with $Provider<AsyncValue<PermissionSelection>> {
  /// UI 的单一模式来源；已有会话加载失败时不能伪装为审批模式。
  ConversationPermissionsProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'conversationPermissionsProvider',
        isAutoDispose: true,
        dependencies: <ProviderOrFamily>[
          activeConversationProvider,
          conversationThreadProvider,
          defaultPermissionModeControllerProvider,
        ],
        $allTransitiveDependencies: <ProviderOrFamily>{
          ConversationPermissionsProvider.$allTransitiveDependencies0,
          ConversationPermissionsProvider.$allTransitiveDependencies1,
          ConversationPermissionsProvider.$allTransitiveDependencies2,
          ConversationPermissionsProvider.$allTransitiveDependencies3,
          ConversationPermissionsProvider.$allTransitiveDependencies4,
        },
      );

  static final $allTransitiveDependencies0 = activeConversationProvider;
  static final $allTransitiveDependencies1 = conversationThreadProvider;
  static final $allTransitiveDependencies2 =
      defaultPermissionModeControllerProvider;
  static final $allTransitiveDependencies3 =
      DefaultPermissionModeControllerProvider.$allTransitiveDependencies0;
  static final $allTransitiveDependencies4 =
      DefaultPermissionModeControllerProvider.$allTransitiveDependencies1;

  @override
  String debugGetCreateSourceHash() => _$conversationPermissionsHash();

  @$internal
  @override
  $ProviderElement<AsyncValue<PermissionSelection>> $createElement(
    $ProviderPointer pointer,
  ) => $ProviderElement(pointer);

  @override
  AsyncValue<PermissionSelection> create(Ref ref) {
    return conversationPermissions(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(AsyncValue<PermissionSelection> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<AsyncValue<PermissionSelection>>(
        value,
      ),
    );
  }
}

String _$conversationPermissionsHash() =>
    r'74e6e0647ae983a5834869ec6aee9991b339b713';

/// UI 的单一对话模式来源（Chat / Agent）；与权限模式完全独立。

@ProviderFor(conversationMode)
final conversationModeProvider = ConversationModeProvider._();

/// UI 的单一对话模式来源（Chat / Agent）；与权限模式完全独立。

final class ConversationModeProvider
    extends
        $FunctionalProvider<
          AsyncValue<ConversationMode>,
          AsyncValue<ConversationMode>,
          AsyncValue<ConversationMode>
        >
    with $Provider<AsyncValue<ConversationMode>> {
  /// UI 的单一对话模式来源（Chat / Agent）；与权限模式完全独立。
  ConversationModeProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'conversationModeProvider',
        isAutoDispose: true,
        dependencies: <ProviderOrFamily>[
          activeConversationProvider,
          conversationThreadProvider,
          defaultConversationModeControllerProvider,
        ],
        $allTransitiveDependencies: <ProviderOrFamily>{
          ConversationModeProvider.$allTransitiveDependencies0,
          ConversationModeProvider.$allTransitiveDependencies1,
          ConversationModeProvider.$allTransitiveDependencies2,
          ConversationModeProvider.$allTransitiveDependencies3,
          ConversationModeProvider.$allTransitiveDependencies4,
        },
      );

  static final $allTransitiveDependencies0 = activeConversationProvider;
  static final $allTransitiveDependencies1 = conversationThreadProvider;
  static final $allTransitiveDependencies2 =
      defaultConversationModeControllerProvider;
  static final $allTransitiveDependencies3 =
      DefaultConversationModeControllerProvider.$allTransitiveDependencies0;
  static final $allTransitiveDependencies4 =
      DefaultConversationModeControllerProvider.$allTransitiveDependencies1;

  @override
  String debugGetCreateSourceHash() => _$conversationModeHash();

  @$internal
  @override
  $ProviderElement<AsyncValue<ConversationMode>> $createElement(
    $ProviderPointer pointer,
  ) => $ProviderElement(pointer);

  @override
  AsyncValue<ConversationMode> create(Ref ref) {
    return conversationMode(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(AsyncValue<ConversationMode> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<AsyncValue<ConversationMode>>(value),
    );
  }
}

String _$conversationModeHash() => r'91f716a62473a2feceed8af410df68e3fec4db9c';
