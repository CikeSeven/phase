// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'chat_jump_target.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 全局一次性跳转目标状态；通过单调递增 [nonce] 确保重复点击同一条搜索结果仍能触发定位。

@ProviderFor(ChatJumpTargetController)
final chatJumpTargetControllerProvider = ChatJumpTargetControllerProvider._();

/// 全局一次性跳转目标状态；通过单调递增 [nonce] 确保重复点击同一条搜索结果仍能触发定位。
final class ChatJumpTargetControllerProvider
    extends $NotifierProvider<ChatJumpTargetController, ChatJumpTarget?> {
  /// 全局一次性跳转目标状态；通过单调递增 [nonce] 确保重复点击同一条搜索结果仍能触发定位。
  ChatJumpTargetControllerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'chatJumpTargetControllerProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$chatJumpTargetControllerHash();

  @$internal
  @override
  ChatJumpTargetController create() => ChatJumpTargetController();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(ChatJumpTarget? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<ChatJumpTarget?>(value),
    );
  }
}

String _$chatJumpTargetControllerHash() =>
    r'8bbb65f6de577811b19c4c9c9eb7a3552fd62cad';

/// 全局一次性跳转目标状态；通过单调递增 [nonce] 确保重复点击同一条搜索结果仍能触发定位。

abstract class _$ChatJumpTargetController extends $Notifier<ChatJumpTarget?> {
  ChatJumpTarget? build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<ChatJumpTarget?, ChatJumpTarget?>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<ChatJumpTarget?, ChatJumpTarget?>,
              ChatJumpTarget?,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
