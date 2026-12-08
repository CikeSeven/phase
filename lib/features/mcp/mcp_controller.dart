import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/error/failure.dart';
import '../../../data/models/mcp_server_profile.dart';
import '../../../data/repositories/mcp_server_repository.dart';
import '../tools/tool.dart';
import 'mcp_management_service.dart';

part 'mcp_controller.g.dart';

@riverpod
class McpController extends _$McpController {
  RunCancellation? _cancellation;
  bool _working = false;

  @override
  Future<McpServerEntry?> build(String id) async {
    ref.onDispose(() => _cancellation?.cancel());
    return (await ref.watch(mcpServerRepositoryProvider.future)).get(id);
  }

  Future<void> save(
    McpServerProfile profile, {
    String? bearer,
    Map<String, String>? headers,
    Map<String, String>? environmentSecrets,
  }) => _operate(() async {
    final service = await ref.read(mcpManagementServiceProvider.future);
    final result = await service.saveServer(
      profile,
      bearer: bearer,
      headers: headers,
      environmentSecrets: environmentSecrets,
    );
    if (ref.mounted) state = AsyncData(result.entry);
  });

  Future<McpTestResult> check() async {
    late McpTestResult result;
    await _operate(() async {
      final service = await ref.read(mcpManagementServiceProvider.future);
      final cancellation = RunCancellation();
      _cancellation = cancellation;
      try {
        result = await service.testServer(id, cancellation);
        if (!result.ok) {
          final detail = [
            result.errorMessage ?? '连接测试失败',
            if (result.stderrTail != null && result.stderrTail!.isNotEmpty)
              result.stderrTail!,
          ].join('\n');
          throw McpFailure(result.errorCode ?? 'testFailed', detail);
        }
        final repository = await ref.read(mcpServerRepositoryProvider.future);
        final current = await repository.get(id);
        if (ref.mounted) state = AsyncData(current);
      } finally {
        _cancellation = null;
      }
    });
    return result;
  }

  void cancelCheck() => _cancellation?.cancel();

  Future<void> authorizeOAuth() => _operate(() async {
    final service = await ref.read(mcpManagementServiceProvider.future);
    final cancellation = RunCancellation();
    _cancellation = cancellation;
    try {
      await service.authorizeOAuth(id, cancellation);
      final repository = await ref.read(mcpServerRepositoryProvider.future);
      final current = await repository.get(id);
      if (ref.mounted) state = AsyncData(current);
    } finally {
      _cancellation = null;
    }
  });

  Future<void> clearOAuth() => _operate(() async {
    final service = await ref.read(mcpManagementServiceProvider.future);
    await service.clearOAuth(id);
    final repository = await ref.read(mcpServerRepositoryProvider.future);
    final current = await repository.get(id);
    if (ref.mounted) state = AsyncData(current);
  });

  Future<void> delete() => _operate(() async {
    final service = await ref.read(mcpManagementServiceProvider.future);
    try {
      await service.deleteServer(id);
      if (ref.mounted) state = const AsyncData(null);
    } catch (_) {
      final repository = await ref.read(mcpServerRepositoryProvider.future);
      final pending = await repository.get(id);
      if (ref.mounted) state = AsyncData(pending);
      rethrow;
    }
  });

  Future<void> _operate(Future<void> Function() action) async {
    if (_working) throw const OperationFailure('请等待当前操作完成');
    _working = true;
    try {
      await action();
    } finally {
      _working = false;
    }
  }
}
