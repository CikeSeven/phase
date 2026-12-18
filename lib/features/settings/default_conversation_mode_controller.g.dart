// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'default_conversation_mode_controller.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 普通新会话的默认对话模式：默认 Agent，修改后持久化到 shared_preferences。
///
/// 项目内新建会话独立默认 Agent；已有会话保留各自持久化的模式。

@ProviderFor(DefaultConversationModeController)
final defaultConversationModeControllerProvider =
    DefaultConversationModeControllerProvider._();

/// 普通新会话的默认对话模式：默认 Agent，修改后持久化到 shared_preferences。
///
/// 项目内新建会话独立默认 Agent；已有会话保留各自持久化的模式。
final class DefaultConversationModeControllerProvider
    extends
        $NotifierProvider<DefaultConversationModeController, ConversationMode> {
  /// 普通新会话的默认对话模式：默认 Agent，修改后持久化到 shared_preferences。
  ///
  /// 项目内新建会话独立默认 Agent；已有会话保留各自持久化的模式。
  DefaultConversationModeControllerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'defaultConversationModeControllerProvider',
        isAutoDispose: false,
        dependencies: <ProviderOrFamily>[settingsStorageProvider],
        $allTransitiveDependencies: <ProviderOrFamily>[
          DefaultConversationModeControllerProvider.$allTransitiveDependencies0,
          DefaultConversationModeControllerProvider.$allTransitiveDependencies1,
        ],
      );

  static final $allTransitiveDependencies0 = settingsStorageProvider;
  static final $allTransitiveDependencies1 =
      SettingsStorageProvider.$allTransitiveDependencies0;

  @override
  String debugGetCreateSourceHash() =>
      _$defaultConversationModeControllerHash();

  @$internal
  @override
  DefaultConversationModeController create() =>
      DefaultConversationModeController();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(ConversationMode value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<ConversationMode>(value),
    );
  }
}

String _$defaultConversationModeControllerHash() =>
    r'4122d66e07bea6125f9da68553d759a344f0bcb4';

/// 普通新会话的默认对话模式：默认 Agent，修改后持久化到 shared_preferences。
///
/// 项目内新建会话独立默认 Agent；已有会话保留各自持久化的模式。

abstract class _$DefaultConversationModeController
    extends $Notifier<ConversationMode> {
  ConversationMode build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<ConversationMode, ConversationMode>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<ConversationMode, ConversationMode>,
              ConversationMode,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
