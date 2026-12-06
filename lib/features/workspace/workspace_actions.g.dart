// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'workspace_actions.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(workspace)
final workspaceProvider = WorkspaceFamily._();

final class WorkspaceProvider
    extends
        $FunctionalProvider<
          AsyncValue<Workspace?>,
          Workspace?,
          FutureOr<Workspace?>
        >
    with $FutureModifier<Workspace?>, $FutureProvider<Workspace?> {
  WorkspaceProvider._({
    required WorkspaceFamily super.from,
    required String super.argument,
  }) : super(
         retry: null,
         name: r'workspaceProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$workspaceHash();

  @override
  String toString() {
    return r'workspaceProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  $FutureProviderElement<Workspace?> $createElement($ProviderPointer pointer) =>
      $FutureProviderElement(pointer);

  @override
  FutureOr<Workspace?> create(Ref ref) {
    final argument = this.argument as String;
    return workspace(ref, argument);
  }

  @override
  bool operator ==(Object other) {
    return other is WorkspaceProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$workspaceHash() => r'3a79944ef5d30cd6af4cb5fc8fbf4155a0fa6a40';

final class WorkspaceFamily extends $Family
    with $FunctionalFamilyOverride<FutureOr<Workspace?>, String> {
  WorkspaceFamily._()
    : super(
        retry: null,
        name: r'workspaceProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  WorkspaceProvider call(String id) =>
      WorkspaceProvider._(argument: id, from: this);

  @override
  String toString() => r'workspaceProvider';
}

@ProviderFor(workspaceEntries)
final workspaceEntriesProvider = WorkspaceEntriesFamily._();

final class WorkspaceEntriesProvider
    extends
        $FunctionalProvider<
          AsyncValue<List<(String, int)>>,
          List<(String, int)>,
          Stream<List<(String, int)>>
        >
    with
        $FutureModifier<List<(String, int)>>,
        $StreamProvider<List<(String, int)>> {
  WorkspaceEntriesProvider._({
    required WorkspaceEntriesFamily super.from,
    required (String, String, {String? workingDirectory}) super.argument,
  }) : super(
         retry: null,
         name: r'workspaceEntriesProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$workspaceEntriesHash();

  @override
  String toString() {
    return r'workspaceEntriesProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  $StreamProviderElement<List<(String, int)>> $createElement(
    $ProviderPointer pointer,
  ) => $StreamProviderElement(pointer);

  @override
  Stream<List<(String, int)>> create(Ref ref) {
    final argument =
        this.argument as (String, String, {String? workingDirectory});
    return workspaceEntries(
      ref,
      argument.$1,
      argument.$2,
      workingDirectory: argument.workingDirectory,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is WorkspaceEntriesProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$workspaceEntriesHash() => r'42213beda905d4c3e5091b413f5c422d89f55d66';

final class WorkspaceEntriesFamily extends $Family
    with
        $FunctionalFamilyOverride<
          Stream<List<(String, int)>>,
          (String, String, {String? workingDirectory})
        > {
  WorkspaceEntriesFamily._()
    : super(
        retry: null,
        name: r'workspaceEntriesProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  WorkspaceEntriesProvider call(
    String id,
    String path, {
    String? workingDirectory,
  }) => WorkspaceEntriesProvider._(
    argument: (id, path, workingDirectory: workingDirectory),
    from: this,
  );

  @override
  String toString() => r'workspaceEntriesProvider';
}

@ProviderFor(WorkspaceActions)
final workspaceActionsProvider = WorkspaceActionsProvider._();

final class WorkspaceActionsProvider
    extends $NotifierProvider<WorkspaceActions, AsyncValue<void>> {
  WorkspaceActionsProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'workspaceActionsProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$workspaceActionsHash();

  @$internal
  @override
  WorkspaceActions create() => WorkspaceActions();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(AsyncValue<void> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<AsyncValue<void>>(value),
    );
  }
}

String _$workspaceActionsHash() => r'269ec355c5c0e6e7580a2adaacf605aa5f8a4ad1';

abstract class _$WorkspaceActions extends $Notifier<AsyncValue<void>> {
  AsyncValue<void> build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<AsyncValue<void>, AsyncValue<void>>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<AsyncValue<void>, AsyncValue<void>>,
              AsyncValue<void>,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
