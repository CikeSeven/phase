// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'writing_block_session.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 文案块会话态与防抖落盘控制器。
///
/// 职责边界：
/// - 维护 160ms 防抖本地草稿写入队列，并在提交/入队/Steer 前提供同步 [flushPendingDrafts]；
/// - 管理「继续润色」目标绑定（点击时不冻结，提交瞬间刷盘后再冻结不可变快照）；
/// - 跟踪并发润色与迟到 AI 新版本的冲突协调。

@ProviderFor(WritingBlockSessionController)
final writingBlockSessionControllerProvider =
    WritingBlockSessionControllerProvider._();

/// 文案块会话态与防抖落盘控制器。
///
/// 职责边界：
/// - 维护 160ms 防抖本地草稿写入队列，并在提交/入队/Steer 前提供同步 [flushPendingDrafts]；
/// - 管理「继续润色」目标绑定（点击时不冻结，提交瞬间刷盘后再冻结不可变快照）；
/// - 跟踪并发润色与迟到 AI 新版本的冲突协调。
final class WritingBlockSessionControllerProvider
    extends
        $NotifierProvider<
          WritingBlockSessionController,
          Map<String, WritingBlockComposerState>
        > {
  /// 文案块会话态与防抖落盘控制器。
  ///
  /// 职责边界：
  /// - 维护 160ms 防抖本地草稿写入队列，并在提交/入队/Steer 前提供同步 [flushPendingDrafts]；
  /// - 管理「继续润色」目标绑定（点击时不冻结，提交瞬间刷盘后再冻结不可变快照）；
  /// - 跟踪并发润色与迟到 AI 新版本的冲突协调。
  WritingBlockSessionControllerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'writingBlockSessionControllerProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$writingBlockSessionControllerHash();

  @$internal
  @override
  WritingBlockSessionController create() => WritingBlockSessionController();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(Map<String, WritingBlockComposerState> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride:
          $SyncValueProvider<Map<String, WritingBlockComposerState>>(value),
    );
  }
}

String _$writingBlockSessionControllerHash() =>
    r'b9e306460134ea2ed100d56a28a45e9bd001fe9c';

/// 文案块会话态与防抖落盘控制器。
///
/// 职责边界：
/// - 维护 160ms 防抖本地草稿写入队列，并在提交/入队/Steer 前提供同步 [flushPendingDrafts]；
/// - 管理「继续润色」目标绑定（点击时不冻结，提交瞬间刷盘后再冻结不可变快照）；
/// - 跟踪并发润色与迟到 AI 新版本的冲突协调。

abstract class _$WritingBlockSessionController
    extends $Notifier<Map<String, WritingBlockComposerState>> {
  Map<String, WritingBlockComposerState> build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref =
        this.ref
            as $Ref<
              Map<String, WritingBlockComposerState>,
              Map<String, WritingBlockComposerState>
            >;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<
                Map<String, WritingBlockComposerState>,
                Map<String, WritingBlockComposerState>
              >,
              Map<String, WritingBlockComposerState>,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
