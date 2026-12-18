// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'queued_message_repository.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(queuedMessageRepository)
final queuedMessageRepositoryProvider = QueuedMessageRepositoryProvider._();

final class QueuedMessageRepositoryProvider
    extends
        $FunctionalProvider<
          AsyncValue<QueuedMessageRepository>,
          QueuedMessageRepository,
          FutureOr<QueuedMessageRepository>
        >
    with
        $FutureModifier<QueuedMessageRepository>,
        $FutureProvider<QueuedMessageRepository> {
  QueuedMessageRepositoryProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'queuedMessageRepositoryProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$queuedMessageRepositoryHash();

  @$internal
  @override
  $FutureProviderElement<QueuedMessageRepository> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<QueuedMessageRepository> create(Ref ref) {
    return queuedMessageRepository(ref);
  }
}

String _$queuedMessageRepositoryHash() =>
    r'26058cec2a90c3144c8fb5401f7d9b5a41e239b0';
