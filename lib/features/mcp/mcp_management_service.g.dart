// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'mcp_management_service.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(mcpManagementService)
final mcpManagementServiceProvider = McpManagementServiceProvider._();

final class McpManagementServiceProvider
    extends
        $FunctionalProvider<
          AsyncValue<McpManagementService>,
          McpManagementService,
          FutureOr<McpManagementService>
        >
    with
        $FutureModifier<McpManagementService>,
        $FutureProvider<McpManagementService> {
  McpManagementServiceProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'mcpManagementServiceProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$mcpManagementServiceHash();

  @$internal
  @override
  $FutureProviderElement<McpManagementService> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<McpManagementService> create(Ref ref) {
    return mcpManagementService(ref);
  }
}

String _$mcpManagementServiceHash() =>
    r'19be3ad21a792f30ddb35382f5bbfc4c3e7576e1';
