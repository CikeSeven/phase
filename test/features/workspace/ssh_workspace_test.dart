import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/ssh_profile.dart';
import 'package:phase/data/models/workspace.dart';
import 'package:phase/data/repositories/ssh_profile_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/workspace/shell_tool.dart';
import 'package:phase/features/workspace/ssh/ssh_connection_manager.dart';
import 'package:phase/features/workspace/ssh/ssh_host_key_dialog.dart';

import '../../support/fake_secure_storage.dart';
import '../../support/test_database.dart';

class _NoopStorage implements ToolStorage {
  @override
  Future<List<Attachment>> attachments(String conversationId) async => const [];

  @override
  String artifactsDirectory(String conversationId) => '/tmp';

  @override
  Future<Attachment> registerArtifact({
    required String conversationId,
    required String path,
    required String name,
    String? sha256,
    String? extractedTextPath,
    String? extractionError,
  }) => throw UnimplementedError();

  @override
  Future<Attachment> registerBytes({
    required String conversationId,
    required String name,
    required String mimeType,
    required List<int> bytes,
  }) => throw UnimplementedError();
}

class _FakeSshConnectionManager extends SshConnectionManager {
  _FakeSshConnectionManager({required this.onExec})
    : super(loadRepository: () => throw UnimplementedError());

  final Future<SshExecResult> Function(
    SshProfile profile,
    String command,
    String? cwd,
    Future<void> Function(bool stderr, Uint8List bytes) onBytes,
  )
  onExec;

  @override
  Future<SshExecResult> execCommand(
    SshProfile profile, {
    required String command,
    String? cwd,
    Duration? timeout,
    int outputLimitBytes = 8 * 1024 * 1024,
    required Future<void> Function(bool stderr, Uint8List bytes) onBytes,
    required RunCancellation cancellation,
    SshHostKeyPrompt? onHostKeyChallenge,
  }) => onExec(profile, command, cwd, onBytes);
}

void main() {
  late AppDatabase db;
  late FakeSecureStorage rawStorage;
  late SshProfileRepository sshRepo;
  late WorkspaceRepository wsRepo;

  setUp(() {
    final fixture = createTestDatabase(name: 'ssh_ws');
    db = fixture.database;
    rawStorage = FakeSecureStorage();
    final secure = SecureKeyStorage(rawStorage);
    sshRepo = SshProfileRepository(db, secure);
    wsRepo = WorkspaceRepository(db, fixture.directory);
    addTearDown(() async {
      await db.close();
      fixture.directory.deleteSync(recursive: true);
    });
  });

  group('SshProfileRepository & Workspace SSH binding', () {
    test('保存凭据至安全存储、留空编辑保留旧密文、改主机/端口自动清空已信任指纹', () async {
      final saved = await sshRepo.save(
        id: 'ssh-1',
        name: '开发机',
        host: '192.168.1.50',
        port: 2222,
        username: 'dev',
        authKind: SshAuthKind.privateKey,
        defaultRemoteRoot: '/home/dev/work',
        credentials: const SshCredentials(
          privateKey: '-----BEGIN OPENSSH PRIVATE KEY-----\nSECRET\n-----END OPENSSH PRIVATE KEY-----',
          passphrase: 'pass-1',
        ),
      );
      expect(saved.credentialRef, isNotNull);

      // 密文只落安全存储，不进 SQLite 行
      final rawRows = await db.select(db.sshProfiles).get();
      expect(rawRows.single.toString(), isNot(contains('SECRET')));
      expect(rawRows.single.toString(), isNot(contains('pass-1')));

      final creds = await sshRepo.readCredentials(saved);
      expect(creds?.privateKey, contains('SECRET'));
      expect(creds?.passphrase, 'pass-1');

      // 信任主机指纹后，留空编辑名称应保留指纹与旧密文
      await sshRepo.updateTrustedHostKey(
        'ssh-1',
        keyType: 'ssh-ed25519',
        fingerprint: 'SHA256:abc123',
      );
      final renamed = await sshRepo.save(
        id: 'ssh-1',
        name: '开发机 B',
        host: '192.168.1.50',
        port: 2222,
        username: 'dev',
        authKind: SshAuthKind.privateKey,
        defaultRemoteRoot: '/home/dev/work',
      );
      expect(renamed.hostKeyFingerprint, 'SHA256:abc123');
      expect(
        (await sshRepo.readCredentials(renamed))?.privateKey,
        contains('SECRET'),
      );

      // 修改主机地址后自动重置指纹，防止旧指纹误放行新主机
      final changedHost = await sshRepo.save(
        id: 'ssh-1',
        name: '开发机 B',
        host: '10.0.0.99',
        port: 2222,
        username: 'dev',
        authKind: SshAuthKind.privateKey,
        defaultRemoteRoot: '/home/dev/work',
      );
      expect(changedHost.hostKeyFingerprint, isNull);
      expect(changedHost.hostKeyType, isNull);

      // 绑定工作区后 WorkspaceSnapshot 正确反映远端 SSH 执行语义
      final ws = await wsRepo.create(
        '远程项目',
        id: 'ws-proj',
        kind: WorkspaceKind.project,
      );
      await wsRepo.bindSshProfile(ws.id, changedHost.id);
      final snap = await wsRepo.snapshot(ws.id);
      expect(snap.isRemote, isTrue);
      expect(snap.executable, isTrue);
      expect(snap.linuxAvailable, isFalse);
      expect(snap.executionRoot, '/home/dev/work');
      expect(snap.sshProfile?.host, '10.0.0.99');

      // 删除 SSH 配置时回收安全存储凭据并自动置空工作区绑定
      await sshRepo.delete(changedHost.id);
      expect(await sshRepo.get(changedHost.id), isNull);
      expect((await wsRepo.get(ws.id))!.sshProfileId, isNull);
    });
  });

  group('ShellTool SSH remote routing', () {
    test('远程 SSH 工作区透明路由 shell 命令，并拒绝不支持的 background=true', () async {
      final now = DateTime.now();
      final profile = SshProfile(
        id: 'ssh-exec',
        name: 'Build Box',
        host: '10.0.0.10',
        port: 22,
        username: 'ci',
        authKind: SshAuthKind.password,
        defaultRemoteRoot: '/srv/repo',
        createdAt: now,
        updatedAt: now,
      );
      final remoteSnapshot = WorkspaceSnapshot(
        id: 'ws-remote',
        name: 'Remote',
        rootPath: '/tmp/ws',
        kind: WorkspaceKind.project,
        environmentRoot: null,
        environmentRevision: null,
        sshProfileId: profile.id,
        sshProfile: profile,
      );
      String? capturedCommand;
      String? capturedCwd;
      final fakeSsh = _FakeSshConnectionManager(
        onExec: (p, cmd, cwd, onBytes) async {
          capturedCommand = cmd;
          capturedCwd = cwd;
          await onBytes(false, Uint8List.fromList(utf8.encode('build ok\n')));
          return const SshExecResult(
            exitCode: 0,
            signal: null,
            cancelled: false,
            timedOut: false,
            outputLimitExceeded: false,
          );
        },
      );
      final tool = ShellTool(workspace: remoteSnapshot, ssh: fakeSsh);
      final ctx = ToolContext(
        conversationId: 'c1',
        runId: 'r1',
        toolCallId: 'tc1',
        storage: _NoopStorage(),
        attachments: const [],
      );

      final okResult = await tool.execute(
        const {'command': 'make test'},
        ctx,
        RunCancellation(),
      );
      expect(okResult.ok, isTrue);
      expect(capturedCommand, 'make test');
      expect(capturedCwd, '/srv/repo');
      final decoded = jsonDecode(okResult.content) as Map<String, dynamic>;
      expect(decoded['exitCode'], 0);
      expect(decoded['stdout'], contains('build ok'));

      // 远程 SSH 不支持本地后台命令任务，返回明确错误
      final bgResult = await tool.execute(
        const {'command': 'sleep 60', 'background': true},
        ctx,
        RunCancellation(),
      );
      expect(bgResult.ok, isFalse);
      expect(bgResult.errorCode, isNotNull);
    });
  });

  group('SshHostKeyDialog TOFU & mismatch UI', () {
    for (final brightness in [Brightness.light, Brightness.dark]) {
      testWidgets('首次连接可点击信任，指纹不匹配时严格禁止信任 ($brightness)', (tester) async {
        bool? tofuResult;
        bool? mismatchResult;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            darkTheme: AppTheme.dark(),
            themeMode: brightness == Brightness.dark
                ? ThemeMode.dark
                : ThemeMode.light,
            home: Builder(
              builder: (context) => Scaffold(
                body: Column(
                  children: [
                    ElevatedButton(
                      onPressed: () async {
                        tofuResult = await showSshHostKeyDialog(
                          context,
                          const SshHostKeyChallenge(
                            host: '10.0.0.8',
                            port: 22,
                            keyType: 'ssh-ed25519',
                            fingerprint: 'SHA256:FIRST_FP',
                          ),
                        );
                      },
                      child: const Text('open-tofu'),
                    ),
                    ElevatedButton(
                      onPressed: () async {
                        mismatchResult = await showSshHostKeyDialog(
                          context,
                          const SshHostKeyChallenge(
                            host: '10.0.0.8',
                            port: 22,
                            keyType: 'ssh-ed25519',
                            fingerprint: 'SHA256:CHANGED_FP',
                            expectedKeyType: 'ssh-ed25519',
                            expectedFingerprint: 'SHA256:FIRST_FP',
                          ),
                        );
                      },
                      child: const Text('open-mismatch'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        // 1. 首次连接展示指纹并允许「信任并继续」
        await tester.tap(find.text('open-tofu'));
        await tester.pumpAndSettle();
        expect(find.text('验证 SSH 主机指纹'), findsOneWidget);
        expect(find.text('SHA256:FIRST_FP'), findsOneWidget);
        await tester.tap(find.text('信任并继续'));
        await tester.pumpAndSettle();
        expect(tofuResult, isTrue);

        // 2. 指纹变化时无「信任并继续」按钮，仅提供「关闭」
        await tester.tap(find.text('open-mismatch'));
        await tester.pumpAndSettle();
        expect(find.text('主机密钥指纹已变化'), findsOneWidget);
        expect(find.text('信任并继续'), findsNothing);
        await tester.tap(find.text('关闭'));
        await tester.pumpAndSettle();
        expect(mismatchResult, isFalse);
      });
    }
  });
}
