// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'turn_choreography_providers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 批量订阅单轮助手消息关联的全部工具记录（以逗号拼接的有序去重 ID 作为稳定键）。

@ProviderFor(turnToolCalls)
final turnToolCallsProvider = TurnToolCallsFamily._();

/// 批量订阅单轮助手消息关联的全部工具记录（以逗号拼接的有序去重 ID 作为稳定键）。

final class TurnToolCallsProvider
    extends
        $FunctionalProvider<
          AsyncValue<Map<String, ToolCallRecord>>,
          Map<String, ToolCallRecord>,
          Stream<Map<String, ToolCallRecord>>
        >
    with
        $FutureModifier<Map<String, ToolCallRecord>>,
        $StreamProvider<Map<String, ToolCallRecord>> {
  /// 批量订阅单轮助手消息关联的全部工具记录（以逗号拼接的有序去重 ID 作为稳定键）。
  TurnToolCallsProvider._({
    required TurnToolCallsFamily super.from,
    required String super.argument,
  }) : super(
         retry: null,
         name: r'turnToolCallsProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$turnToolCallsHash();

  @override
  String toString() {
    return r'turnToolCallsProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  $StreamProviderElement<Map<String, ToolCallRecord>> $createElement(
    $ProviderPointer pointer,
  ) => $StreamProviderElement(pointer);

  @override
  Stream<Map<String, ToolCallRecord>> create(Ref ref) {
    final argument = this.argument as String;
    return turnToolCalls(ref, argument);
  }

  @override
  bool operator ==(Object other) {
    return other is TurnToolCallsProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$turnToolCallsHash() => r'9377e0dfe65073a470c88c22ed529ee21819518e';

/// 批量订阅单轮助手消息关联的全部工具记录（以逗号拼接的有序去重 ID 作为稳定键）。

final class TurnToolCallsFamily extends $Family
    with
        $FunctionalFamilyOverride<Stream<Map<String, ToolCallRecord>>, String> {
  TurnToolCallsFamily._()
    : super(
        retry: null,
        name: r'turnToolCallsProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// 批量订阅单轮助手消息关联的全部工具记录（以逗号拼接的有序去重 ID 作为稳定键）。

  TurnToolCallsProvider call(String idsKey) =>
      TurnToolCallsProvider._(argument: idsKey, from: this);

  @override
  String toString() => r'turnToolCallsProvider';
}

/// 订阅单次运行的起止时间戳与终态，屏蔽无关字段刷新。

@ProviderFor(turnRunTiming)
final turnRunTimingProvider = TurnRunTimingFamily._();

/// 订阅单次运行的起止时间戳与终态，屏蔽无关字段刷新。

final class TurnRunTimingProvider
    extends
        $FunctionalProvider<
          AsyncValue<TurnRunTiming?>,
          TurnRunTiming?,
          Stream<TurnRunTiming?>
        >
    with $FutureModifier<TurnRunTiming?>, $StreamProvider<TurnRunTiming?> {
  /// 订阅单次运行的起止时间戳与终态，屏蔽无关字段刷新。
  TurnRunTimingProvider._({
    required TurnRunTimingFamily super.from,
    required String super.argument,
  }) : super(
         retry: null,
         name: r'turnRunTimingProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$turnRunTimingHash();

  @override
  String toString() {
    return r'turnRunTimingProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  $StreamProviderElement<TurnRunTiming?> $createElement(
    $ProviderPointer pointer,
  ) => $StreamProviderElement(pointer);

  @override
  Stream<TurnRunTiming?> create(Ref ref) {
    final argument = this.argument as String;
    return turnRunTiming(ref, argument);
  }

  @override
  bool operator ==(Object other) {
    return other is TurnRunTimingProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$turnRunTimingHash() => r'48ca48e8faa967a8d27f1841fcb4de757cce63a8';

/// 订阅单次运行的起止时间戳与终态，屏蔽无关字段刷新。

final class TurnRunTimingFamily extends $Family
    with $FunctionalFamilyOverride<Stream<TurnRunTiming?>, String> {
  TurnRunTimingFamily._()
    : super(
        retry: null,
        name: r'turnRunTimingProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// 订阅单次运行的起止时间戳与终态，屏蔽无关字段刷新。

  TurnRunTimingProvider call(String runId) =>
      TurnRunTimingProvider._(argument: runId, from: this);

  @override
  String toString() => r'turnRunTimingProvider';
}
