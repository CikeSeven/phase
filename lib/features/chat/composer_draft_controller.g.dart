// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'composer_draft_controller.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 跨会话与重启持久化的聊天输入栏未发送文字草稿管理。
///
/// 职责边界：
/// - 输入：按槽位键的实时草稿更新、发送受理后的条件清空、切会话/退后台时的立即落库；
/// - 输出：同步可读的内存草稿快照 [draftFor] 与冷启动恢复版本信号；
/// - 副作用：防抖并按槽位串行写入加密 SQLite，销毁时取消全部未触发定时器。

@ProviderFor(ComposerDraftController)
final composerDraftControllerProvider = ComposerDraftControllerProvider._();

/// 跨会话与重启持久化的聊天输入栏未发送文字草稿管理。
///
/// 职责边界：
/// - 输入：按槽位键的实时草稿更新、发送受理后的条件清空、切会话/退后台时的立即落库；
/// - 输出：同步可读的内存草稿快照 [draftFor] 与冷启动恢复版本信号；
/// - 副作用：防抖并按槽位串行写入加密 SQLite，销毁时取消全部未触发定时器。
final class ComposerDraftControllerProvider
    extends $NotifierProvider<ComposerDraftController, ComposerDraftState> {
  /// 跨会话与重启持久化的聊天输入栏未发送文字草稿管理。
  ///
  /// 职责边界：
  /// - 输入：按槽位键的实时草稿更新、发送受理后的条件清空、切会话/退后台时的立即落库；
  /// - 输出：同步可读的内存草稿快照 [draftFor] 与冷启动恢复版本信号；
  /// - 副作用：防抖并按槽位串行写入加密 SQLite，销毁时取消全部未触发定时器。
  ComposerDraftControllerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'composerDraftControllerProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$composerDraftControllerHash();

  @$internal
  @override
  ComposerDraftController create() => ComposerDraftController();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(ComposerDraftState value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<ComposerDraftState>(value),
    );
  }
}

String _$composerDraftControllerHash() =>
    r'b0f7002c11ce22abe577172b1ebef00a14137d4c';

/// 跨会话与重启持久化的聊天输入栏未发送文字草稿管理。
///
/// 职责边界：
/// - 输入：按槽位键的实时草稿更新、发送受理后的条件清空、切会话/退后台时的立即落库；
/// - 输出：同步可读的内存草稿快照 [draftFor] 与冷启动恢复版本信号；
/// - 副作用：防抖并按槽位串行写入加密 SQLite，销毁时取消全部未触发定时器。

abstract class _$ComposerDraftController extends $Notifier<ComposerDraftState> {
  ComposerDraftState build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<ComposerDraftState, ComposerDraftState>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<ComposerDraftState, ComposerDraftState>,
              ComposerDraftState,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
