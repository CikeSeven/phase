// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'context_orchestrator.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 按会话缓存最近一次请求的脱敏上下文装配诊断（供「上下文调试」面板展示，不落日志，带容量上限）。

@ProviderFor(ContextDiagnosticsStore)
final contextDiagnosticsStoreProvider = ContextDiagnosticsStoreProvider._();

/// 按会话缓存最近一次请求的脱敏上下文装配诊断（供「上下文调试」面板展示，不落日志，带容量上限）。
final class ContextDiagnosticsStoreProvider
    extends
        $NotifierProvider<
          ContextDiagnosticsStore,
          Map<String, ContextAssemblyDiagnostics>
        > {
  /// 按会话缓存最近一次请求的脱敏上下文装配诊断（供「上下文调试」面板展示，不落日志，带容量上限）。
  ContextDiagnosticsStoreProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'contextDiagnosticsStoreProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$contextDiagnosticsStoreHash();

  @$internal
  @override
  ContextDiagnosticsStore create() => ContextDiagnosticsStore();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(Map<String, ContextAssemblyDiagnostics> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride:
          $SyncValueProvider<Map<String, ContextAssemblyDiagnostics>>(value),
    );
  }
}

String _$contextDiagnosticsStoreHash() =>
    r'd095be39570c2eaac2f896a97dab77f41d066640';

/// 按会话缓存最近一次请求的脱敏上下文装配诊断（供「上下文调试」面板展示，不落日志，带容量上限）。

abstract class _$ContextDiagnosticsStore
    extends $Notifier<Map<String, ContextAssemblyDiagnostics>> {
  Map<String, ContextAssemblyDiagnostics> build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref =
        this.ref
            as $Ref<
              Map<String, ContextAssemblyDiagnostics>,
              Map<String, ContextAssemblyDiagnostics>
            >;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<
                Map<String, ContextAssemblyDiagnostics>,
                Map<String, ContextAssemblyDiagnostics>
              >,
              Map<String, ContextAssemblyDiagnostics>,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
