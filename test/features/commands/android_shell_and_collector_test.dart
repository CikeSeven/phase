import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/command_channel.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/features/commands/android_shell_tool.dart';
import 'package:phase/features/commands/command_api.g.dart';
import 'package:phase/features/commands/command_channel_driver.dart';
import 'package:phase/features/commands/command_output_collector.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/tools/tool_output_limits.dart';

class _FakeCommandDriver implements CommandChannelDriver {
  _FakeCommandDriver(this.handler);

  final Future<ShellExecutionResult> Function(ShellExecutionRequest req)
  handler;
  final List<String> cancelledIds = [];

  @override
  Future<ShellExecutionResult> executeShell(ShellExecutionRequest request) =>
      handler(request);

  @override
  Future<void> cancelShell(String id) async {
    cancelledIds.add(id);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MemoryToolStorage implements ToolStorage {
  _MemoryToolStorage(this.dir);

  final Directory dir;
  final List<Attachment> registered = [];

  @override
  Future<List<Attachment>> attachments(String conversationId) async =>
      registered;

  @override
  String artifactsDirectory(String conversationId) => dir.path;

  @override
  Future<Attachment> registerArtifact({
    required String conversationId,
    required String path,
    required String name,
    String? sha256,
    String? extractedTextPath,
    String? extractionError,
  }) async {
    final item = Attachment(
      id: 'art-${registered.length + 1}',
      conversationId: conversationId,
      kind: AttachmentKind.artifact,
      name: name,
      mimeType: 'text/plain',
      size: File(path).lengthSync(),
      localPath: path,
      createdAt: DateTime.now(),
    );
    registered.add(item);
    return item;
  }

  @override
  Future<Attachment> registerBytes({
    required String conversationId,
    required String name,
    required String mimeType,
    required List<int> bytes,
  }) => throw UnimplementedError();
}

void main() {
  group('AndroidShellTool', () {
    late Directory tempDir;
    late ToolContext ctx;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('phase_android_shell');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      ctx = ToolContext(
        conversationId: 'c1',
        runId: 'r1',
        toolCallId: 'tc1',
        storage: _MemoryToolStorage(tempDir),
        attachments: const [],
      );
    });

    test('校验非法参数（空命令、相对 cwd、越界超时）与通道关闭状态', () async {
      final driver = _FakeCommandDriver(
        (_) async => ShellExecutionResult(
          status: 'exited',
          exitCode: 0,
          stdout: '',
          stderr: '',
          truncated: false,
        ),
      );
      final enabledTool = AndroidShellTool(
        const CommandChannelSnapshot(
          channel: ExecutionChannel.shizuku,
          uid: 2000,
          revision: 'shizuku_v1',
        ),
        () => driver,
        () => true,
      );

      expect(
        enabledTool.validateArguments(const {'command': '   '}),
        isNotNull,
      );
      expect(
        enabledTool.validateArguments(const {
          'command': 'ls',
          'cwd': 'relative',
        }),
        isNotNull,
      );
      expect(
        enabledTool.validateArguments(const {'command': 'ls', 'timeout': 500}),
        isNotNull,
      );

      final disabledTool = AndroidShellTool(
        CommandChannelSnapshot.appShell,
        () => driver,
        () => false,
      );
      final disabledRes = await disabledTool.execute(
        const {'command': 'id'},
        ctx,
        RunCancellation(),
      );
      expect(disabledRes.ok, isFalse);
      expect(disabledRes.errorCode, 'channelDisabled');
    });

    test('成功、非零退出与超时均返回结构化 JSON 回执', () async {
      ShellExecutionRequest? lastRequest;
      var mode = 'ok';
      final driver = _FakeCommandDriver((req) async {
        lastRequest = req;
        return switch (mode) {
          'ok' => ShellExecutionResult(
            status: 'exited',
            exitCode: 0,
            stdout: 'uid=2000(shell)\n',
            stderr: '',
            truncated: false,
          ),
          'nonzero' => ShellExecutionResult(
            status: 'exited',
            exitCode: 2,
            stdout: '',
            stderr: 'not found\n',
            truncated: false,
          ),
          _ => ShellExecutionResult(
            status: 'timedOut',
            exitCode: -1,
            stdout: '',
            stderr: '',
            truncated: false,
          ),
        };
      });

      final tool = AndroidShellTool(
        const CommandChannelSnapshot(
          channel: ExecutionChannel.shizuku,
          uid: 2000,
          revision: 'shizuku_v1',
        ),
        () => driver,
        () => true,
        defaultCwd: '/sdcard',
      );

      final ok = await tool.execute(
        const {'command': 'id'},
        ctx,
        RunCancellation(),
      );
      expect(ok.ok, isTrue);
      expect(lastRequest!.cwd, '/sdcard');
      final okJson = jsonDecode(ok.content) as Map<String, dynamic>;
      expect(okJson['identity'], 'Shizuku · UID 2000');
      expect(okJson['stdout'], 'uid=2000(shell)');

      mode = 'nonzero';
      final fail = await tool.execute(
        const {'command': 'ls /nope'},
        ctx,
        RunCancellation(),
      );
      expect(fail.ok, isFalse);
      expect(fail.errorCode, 'executionFailed');

      mode = 'timeout';
      final timedOut = await tool.execute(
        const {'command': 'sleep 99', 'timeout': 1},
        ctx,
        RunCancellation(),
      );
      expect(timedOut.ok, isFalse);
      expect(timedOut.errorCode, 'timeout');
    });
  });

  group('CommandOutputCollector', () {
    test('常规输出不产生日志附件；超出阈值自动落盘并登记为独立产物', () async {
      final dir = Directory.systemTemp.createTempSync('phase_collector');
      addTearDown(() => dir.deleteSync(recursive: true));
      final storage = _MemoryToolStorage(dir);
      final ctx = ToolContext(
        conversationId: 'c1',
        runId: 'r1',
        toolCallId: 'tc-small',
        storage: storage,
        attachments: const [],
      );

      final small = CommandOutputCollector(ctx);
      await small.add(false, Uint8List.fromList(utf8.encode('hello\n')));
      await small.add(true, Uint8List.fromList(utf8.encode('warn\n')));
      await small.finish();
      expect(small.result['stdout'], 'hello\n');
      expect(small.result['stderr'], 'warn\n');
      expect(small.result['previewTruncated'], isFalse);
      expect(storage.registered, isEmpty);

      final bigCtx = ToolContext(
        conversationId: 'c1',
        runId: 'r1',
        toolCallId: 'tc-big',
        storage: storage,
        attachments: const [],
      );
      final big = CommandOutputCollector(bigCtx);
      final chunk = Uint8List.fromList(
        List.filled(ToolOutputLimits.maxBytes + 1024, 65),
      );
      await big.add(false, chunk);
      await big.finish();
      expect(big.result['previewTruncated'], isTrue);
      expect(big.result['stdoutArtifactId'], isNotNull);
      expect(storage.registered.length, 1);
      expect(
        File(storage.registered.single.localPath).lengthSync(),
        chunk.length,
      );
    });
  });
}
