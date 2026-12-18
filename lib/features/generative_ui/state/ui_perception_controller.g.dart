// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'ui_perception_controller.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 会话级输入栏界面状态感知控制器（Riverpod 3 Notifier）。
///
/// 职责边界：
/// - 输入：输入框草稿文本、用户点按「引用此界面」/ 浮层勾选 / 删字段 / 全部不带 / 撤销
/// - 输出：[UiPerceptionDraftState]，配合 [UiStatePerceptionEngine] 实时计算芯片与浮层数据
/// - 副作用：无持久化副作用；仅在内存维持本次待发送草稿的手动覆盖，发送后重置

@ProviderFor(UiPerceptionController)
final uiPerceptionControllerProvider = UiPerceptionControllerFamily._();

/// 会话级输入栏界面状态感知控制器（Riverpod 3 Notifier）。
///
/// 职责边界：
/// - 输入：输入框草稿文本、用户点按「引用此界面」/ 浮层勾选 / 删字段 / 全部不带 / 撤销
/// - 输出：[UiPerceptionDraftState]，配合 [UiStatePerceptionEngine] 实时计算芯片与浮层数据
/// - 副作用：无持久化副作用；仅在内存维持本次待发送草稿的手动覆盖，发送后重置
final class UiPerceptionControllerProvider
    extends $NotifierProvider<UiPerceptionController, UiPerceptionDraftState> {
  /// 会话级输入栏界面状态感知控制器（Riverpod 3 Notifier）。
  ///
  /// 职责边界：
  /// - 输入：输入框草稿文本、用户点按「引用此界面」/ 浮层勾选 / 删字段 / 全部不带 / 撤销
  /// - 输出：[UiPerceptionDraftState]，配合 [UiStatePerceptionEngine] 实时计算芯片与浮层数据
  /// - 副作用：无持久化副作用；仅在内存维持本次待发送草稿的手动覆盖，发送后重置
  UiPerceptionControllerProvider._({
    required UiPerceptionControllerFamily super.from,
    required String super.argument,
  }) : super(
         retry: null,
         name: r'uiPerceptionControllerProvider',
         isAutoDispose: false,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$uiPerceptionControllerHash();

  @override
  String toString() {
    return r'uiPerceptionControllerProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  UiPerceptionController create() => UiPerceptionController();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(UiPerceptionDraftState value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<UiPerceptionDraftState>(value),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is UiPerceptionControllerProvider &&
        other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$uiPerceptionControllerHash() =>
    r'9f92d396dd4a4053a974b592cf65ee0a80981cf0';

/// 会话级输入栏界面状态感知控制器（Riverpod 3 Notifier）。
///
/// 职责边界：
/// - 输入：输入框草稿文本、用户点按「引用此界面」/ 浮层勾选 / 删字段 / 全部不带 / 撤销
/// - 输出：[UiPerceptionDraftState]，配合 [UiStatePerceptionEngine] 实时计算芯片与浮层数据
/// - 副作用：无持久化副作用；仅在内存维持本次待发送草稿的手动覆盖，发送后重置

final class UiPerceptionControllerFamily extends $Family
    with
        $ClassFamilyOverride<
          UiPerceptionController,
          UiPerceptionDraftState,
          UiPerceptionDraftState,
          UiPerceptionDraftState,
          String
        > {
  UiPerceptionControllerFamily._()
    : super(
        retry: null,
        name: r'uiPerceptionControllerProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: false,
      );

  /// 会话级输入栏界面状态感知控制器（Riverpod 3 Notifier）。
  ///
  /// 职责边界：
  /// - 输入：输入框草稿文本、用户点按「引用此界面」/ 浮层勾选 / 删字段 / 全部不带 / 撤销
  /// - 输出：[UiPerceptionDraftState]，配合 [UiStatePerceptionEngine] 实时计算芯片与浮层数据
  /// - 副作用：无持久化副作用；仅在内存维持本次待发送草稿的手动覆盖，发送后重置

  UiPerceptionControllerProvider call(String conversationId) =>
      UiPerceptionControllerProvider._(argument: conversationId, from: this);

  @override
  String toString() => r'uiPerceptionControllerProvider';
}

/// 会话级输入栏界面状态感知控制器（Riverpod 3 Notifier）。
///
/// 职责边界：
/// - 输入：输入框草稿文本、用户点按「引用此界面」/ 浮层勾选 / 删字段 / 全部不带 / 撤销
/// - 输出：[UiPerceptionDraftState]，配合 [UiStatePerceptionEngine] 实时计算芯片与浮层数据
/// - 副作用：无持久化副作用；仅在内存维持本次待发送草稿的手动覆盖，发送后重置

abstract class _$UiPerceptionController
    extends $Notifier<UiPerceptionDraftState> {
  late final _$args = ref.$arg as String;
  String get conversationId => _$args;

  UiPerceptionDraftState build(String conversationId);
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref =
        this.ref as $Ref<UiPerceptionDraftState, UiPerceptionDraftState>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<UiPerceptionDraftState, UiPerceptionDraftState>,
              UiPerceptionDraftState,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, () => build(_$args));
  }
}
