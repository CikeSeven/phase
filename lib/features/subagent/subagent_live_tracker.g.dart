// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'subagent_live_tracker.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 节流（80ms）缓存子代理运行期实时轨迹，供 `ToolSubagentPanel` 在执行态渲染进度，
/// 终态立即发布并按 LRU 上限回收，避免长会话内存增长。

@ProviderFor(SubAgentLiveTracker)
final subAgentLiveTrackerProvider = SubAgentLiveTrackerProvider._();

/// 节流（80ms）缓存子代理运行期实时轨迹，供 `ToolSubagentPanel` 在执行态渲染进度，
/// 终态立即发布并按 LRU 上限回收，避免长会话内存增长。
final class SubAgentLiveTrackerProvider
    extends
        $NotifierProvider<
          SubAgentLiveTracker,
          Map<String, SubAgentLiveSnapshot>
        > {
  /// 节流（80ms）缓存子代理运行期实时轨迹，供 `ToolSubagentPanel` 在执行态渲染进度，
  /// 终态立即发布并按 LRU 上限回收，避免长会话内存增长。
  SubAgentLiveTrackerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'subAgentLiveTrackerProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$subAgentLiveTrackerHash();

  @$internal
  @override
  SubAgentLiveTracker create() => SubAgentLiveTracker();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(Map<String, SubAgentLiveSnapshot> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<Map<String, SubAgentLiveSnapshot>>(
        value,
      ),
    );
  }
}

String _$subAgentLiveTrackerHash() =>
    r'eb8eecace767c692c3781306e7af5f424ece992f';

/// 节流（80ms）缓存子代理运行期实时轨迹，供 `ToolSubagentPanel` 在执行态渲染进度，
/// 终态立即发布并按 LRU 上限回收，避免长会话内存增长。

abstract class _$SubAgentLiveTracker
    extends $Notifier<Map<String, SubAgentLiveSnapshot>> {
  Map<String, SubAgentLiveSnapshot> build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref =
        this.ref
            as $Ref<
              Map<String, SubAgentLiveSnapshot>,
              Map<String, SubAgentLiveSnapshot>
            >;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<
                Map<String, SubAgentLiveSnapshot>,
                Map<String, SubAgentLiveSnapshot>
              >,
              Map<String, SubAgentLiveSnapshot>,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
