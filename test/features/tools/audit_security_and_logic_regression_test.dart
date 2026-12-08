import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' as archive;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/models/command_task.dart';
import 'package:phase/data/models/mcp_server_profile.dart';
import 'package:phase/data/models/ssh_profile.dart';
import 'package:phase/data/models/workspace.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/command_task_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/mcp_server_repository.dart';
import 'package:phase/data/repositories/skill_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/browser/workbench/workbench_controller.dart';
import 'package:phase/features/chat/runtime/chat_tool_runtime.dart';
import 'package:phase/features/mcp/mcp_connections.dart';
import 'package:phase/features/mcp/mcp_management_service.dart';
import 'package:phase/features/mcp/mcp_oauth.dart';
import 'package:phase/features/skills/skill_package.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/workspace/process_api.g.dart';
import 'package:phase/features/workspace/process_driver.dart';
import 'package:phase/features/workspace/terminal/terminal_backend.dart';
import 'package:phase/features/workspace/terminal/terminal_session_controller.dart';
import 'package:phase/features/workspace/workspace_file_access.dart';

import '../providers_config/provider_test_harness.dart';

class _StubProcessDriver implements ProcessDriver {
  @override
  Future<LinuxPlatformInfo> info() async => LinuxPlatformInfo(
    rootDirectory: '/tmp',
    abi: 'arm64-v8a',
    available: true,
    freeBytes: 1 << 30,
    ptyAvailable: true,
  );

  @override
  Future<void> beginTask(String owner, String label) async {}

  @override
  Future<void> endTask(String owner) async {}

  @override
  Future<void> setModes(List<String> paths, List<int> modes) async {}

  @override
  Future<LinuxProcess> start(
    LinuxProcessSpec spec,
    Future<void> Function(bool stderr, Uint8List bytes) onBytes,
  ) => throw UnimplementedError();

  @override
  Stream<String> get stops => const Stream.empty();
}

void main() {
  group('安全与逻辑全量审计回归', () {
    test('C2: 远程 SSH 工作区启用 shell/grep/find，并禁用 install_packages', () {
      final now = DateTime.utc(2026, 1, 1);
      final remote = WorkspaceSnapshot(
        id: 'ws-remote',
        name: 'Remote Dev',
        rootPath: '/srv/app',
        environmentRoot: null,
        environmentRevision: null,
        sshProfileId: 'ssh-1',
        sshProfile: SshProfile(
          id: 'ssh-1',
          name: 'Prod',
          host: '10.0.0.1',
          username: 'dev',
          defaultRemoteRoot: '/srv/app',
          createdAt: now,
          updatedAt: now,
        ),
      );

      expect(remote.isRemote, isTrue);
      expect(remote.executable, isTrue);
      expect(remote.linuxAvailable, isFalse);
      expect(workspaceToolAvailable('shell', remote), isTrue);
      expect(workspaceToolAvailable('grep', remote), isTrue);
      expect(workspaceToolAvailable('find', remote), isTrue);
      expect(workspaceToolAvailable('install_packages', remote), isFalse);
    });

    test('C4: Ubuntu 环境路径访问不透传宿主 /proc 与 /dev', () async {
      final temp = await Directory.systemTemp.createTemp('phase-c4-');
      addTearDown(() async {
        if (await temp.exists()) await temp.delete(recursive: true);
      });
      final rootfs = Directory(p.join(temp.path, 'rootfs'))..createSync();
      final wsDir = Directory(p.join(temp.path, 'ws'))..createSync();
      final staging = Directory(p.join(temp.path, 'staging'))..createSync();

      final binding = WorkspaceSnapshot(
        id: 'ws-local',
        name: 'Local',
        rootPath: wsDir.path,
        environmentRoot: rootfs.path,
        environmentRevision: 'rev-1',
      );
      final access = LocalWorkspaceFileAccess(
        binding,
        staging,
        environmentPaths: true,
      );

      // 宿主 Linux 的 /proc/self/environ 必然存在，但 rootfs 内为空，必须解析到 rootfs 内返回 missing。
      final procEntry = await access.stat(
        '/proc/self/environ',
        RunCancellation(),
      );
      expect(procEntry.type, 'missing');

      final devEntry = await access.stat('/dev/null', RunCancellation());
      expect(devEntry.type, 'missing');
    });

    test(
      'C1: 独立/自定义目录终端不设置 fixOwnerDirectory，托管工作区 Root chroot 正确设置',
      () async {
        final temp = await Directory.systemTemp.createTemp('phase-c1-');
        addTearDown(() async {
          if (await temp.exists()) await temp.delete(recursive: true);
        });
        final wsRoot = Directory(p.join(temp.path, 'workspaces'))..createSync();
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        final repo = WorkspaceRepository(
          db,
          wsRoot,
          readRuntimeContext: () async => (
            sharedExchangeRoot: null,
            sharedStorageRoot: null,
            useRootChroot: true,
          ),
        );
        final rootfs = Directory(repo.filesystem.layout.rootfs)
          ..createSync(recursive: true);
        await repo.saveEnvironment(
          RuntimeEnvironment(
            phase: EnvironmentPhase.ready,
            rootPath: rootfs.path,
            revision: 'rev-1',
          ),
        );

        final container = ProviderContainer(
          overrides: [
            processDriverProvider.overrideWithValue(_StubProcessDriver()),
            workspaceRepositoryProvider.overrideWith((_) async => repo),
          ],
        );
        addTearDown(container.dispose);

        final resolver = container.read(terminalBackendResolverProvider);

        // 1. 独立终端（workspace == null -> ubuntu_home）
        final standalone = await resolver(sessionId: 'term-standalone');
        expect(standalone, isA<LocalLinuxPtyBackend>());
        expect((standalone as LocalLinuxPtyBackend).fixOwnerDirectory, isNull);

        // 2. 自定义目录工作区（id == 'custom'）
        final customSnap = await repo.snapshotOptionalDefault(
          rootfs.path,
          customWorkingDirectory: '/storage/emulated/0/Download',
        );
        final customBackend = await resolver(
          sessionId: 'term-custom',
          workspace: customSnap,
        );
        expect(customBackend, isA<LocalLinuxPtyBackend>());
        expect(
          (customBackend as LocalLinuxPtyBackend).fixOwnerDirectory,
          isNull,
        );

        // 3. 托管工作区 + Root chroot
        final managedDir = Directory(p.join(wsRoot.path, 'ws-managed'))
          ..createSync();
        final managedSnap = WorkspaceSnapshot(
          id: 'ws-managed',
          name: 'Managed',
          rootPath: managedDir.path,
          environmentRoot: rootfs.path,
          environmentRevision: 'rev-1',
          useRootChroot: true,
        );
        final managedBackend = await resolver(
          sessionId: 'term-managed',
          workspace: managedSnap,
        );
        expect(managedBackend, isA<LocalLinuxPtyBackend>());
        expect(
          (managedBackend as LocalLinuxPtyBackend).fixOwnerDirectory,
          managedDir.path,
        );
      },
    );

    test('H1: HTTPS MCP 服务拒绝刷新指向 http://127.0.0.1 的不安全 OAuth 令牌端点', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final keys = SecureKeyStorage(MemoryKeyStorage());
      final repo = McpServerRepository(db, keys);
      final oauth = McpOAuthManager();
      addTearDown(oauth.close);
      final now = DateTime.utc(2026, 1, 1);

      final profile = McpServerProfile(
        id: 'mcp-https-1',
        name: 'Remote MCP',
        transport: McpTransport.streamableHttp,
        endpoint: 'https://mcp.example.com/rpc',
        definitionRevision: 'rev-1',
        createdAt: now,
        updatedAt: now,
        authMode: McpAuthMode.oauth,
      );
      await repo.save(profile);
      await repo.saveOAuthBundle(
        profile.id,
        McpOAuthTokenBundle(
          accessToken: 'expired-token',
          refreshToken: 'refresh-1',
          expiresAt: DateTime.now().toUtc().subtract(
            const Duration(minutes: 10),
          ),
          tokenEndpoint: 'http://127.0.0.1:9999/token',
          clientId: 'cid-1',
        ).toJson(),
      );
      final saved = (await repo.get(profile.id))!.profile;

      await expectLater(
        () => oauth.resolveValidAccessToken(saved, repo),
        throwsA(
          isA<McpFailure>().having((e) => e.code, 'code', 'oauthTokenFailed'),
        ),
      );
    });

    test('H2: MCP 更改远端地址时清除 oauthCredentialRef 与已存 OAuth 令牌', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final keyStore = MemoryKeyStorage();
      final keys = SecureKeyStorage(keyStore);
      final mcpRepo = McpServerRepository(db, keys);
      final assistantRepo = AssistantRepository(db);
      final connections = McpConnections();
      final service = McpManagementService(
        repository: mcpRepo,
        assistants: assistantRepo,
        connections: connections,
      );
      final now = DateTime.utc(2026, 1, 1);

      final initial = McpServerProfile(
        id: 'mcp-oauth-move',
        name: 'OAuth MCP',
        transport: McpTransport.streamableHttp,
        endpoint: 'https://a.example.com/mcp',
        definitionRevision: 'rev-1',
        createdAt: now,
        updatedAt: now,
        authMode: McpAuthMode.oauth,
      );
      await mcpRepo.save(initial);
      await mcpRepo.saveOAuthBundle(
        initial.id,
        const McpOAuthTokenBundle(
          accessToken: 'secret-access-token',
          tokenEndpoint: 'https://a.example.com/token',
          clientId: 'cid-a',
        ).toJson(),
      );
      final before = (await mcpRepo.get(initial.id))!.profile;
      expect(before.oauthCredentialRef, isNotNull);

      final saved = await service.saveServer(
        before.copyWith(endpoint: 'https://b.example.com/mcp'),
        clearSecretsOnDestinationChange: true,
      );
      expect(saved.entry.profile.oauthCredentialRef, isNull);
      expect(await mcpRepo.readOAuthBundle(saved.entry.profile), isNull);
    });

    test('H8: SkillPackageReader 在解压前拦截超大 ZIP 条目（Zip Bomb 防护）', () async {
      final temp = await Directory.systemTemp.createTemp('phase-zipbomb-');
      addTearDown(() async {
        if (await temp.exists()) await temp.delete(recursive: true);
      });
      final reader = SkillPackageReader(Directory(p.join(temp.path, 'stage')));
      addTearDown(reader.close);

      final oversized = Uint8List(SkillLimits.fileBytes + 1024);
      final arc = archive.Archive()
        ..addFile(
          archive.ArchiveFile(
            'demo/SKILL.md',
            32,
            '---\nname: demo\ndescription: x\n---\n'.codeUnits,
          ),
        )
        ..addFile(
          archive.ArchiveFile('demo/huge.bin', oversized.length, oversized),
        );
      final encoded = archive.ZipEncoder().encode(arc);
      final zipFile = File(p.join(temp.path, 'bomb.zip'))
        ..writeAsBytesSync(encoded, flush: true);

      await expectLater(
        () => reader.prepare(
          zipFile.path,
          zip: true,
          cancellation: RunCancellation(),
        ),
        throwsA(
          isA<SkillFailure>().having((e) => e.code, 'code', 'packageTooLarge'),
        ),
      );
    });

    test(
      'H8: SkillRepository.syncFromDisk 正确处理双 Skill 互换 name 且不触发 UNIQUE 冲突',
      () async {
        final temp = await Directory.systemTemp.createTemp('phase-skills-');
        addTearDown(() async {
          if (await temp.exists()) await temp.delete(recursive: true);
        });
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final repo = SkillRepository(db, temp);
        addTearDown(repo.close);

        void writeSkill(String slug, String name) {
          final dir = Directory(p.join(temp.path, slug))
            ..createSync(recursive: true);
          File(p.join(dir.path, 'SKILL.md')).writeAsStringSync(
            '---\nname: $name\ndescription: desc for $name\n---\nbody\n',
          );
        }

        writeSkill('alpha', 'Alpha');
        writeSkill('beta', 'Beta');
        writeSkill('orphan', 'Orphan');
        await repo.syncFromDisk();
        expect((await repo.list()).map((e) => e.snapshot.name).toSet(), {
          'Alpha',
          'Beta',
          'Orphan',
        });

        // 互换 alpha 与 beta 的 name，同时删除磁盘上的 orphan 目录
        writeSkill('alpha', 'Beta');
        writeSkill('beta', 'Alpha');
        Directory(p.join(temp.path, 'orphan')).deleteSync(recursive: true);

        await repo.syncFromDisk();
        final after = await repo.list();
        expect(after.length, 2);
        final byId = {
          for (final item in after) item.snapshot.id: item.snapshot.name,
        };
        expect(byId['alpha'], 'Beta');
        expect(byId['beta'], 'Alpha');
      },
    );

    test('工作台步骤列表封顶 20 条且总步号单调递增，releaseOwner 彻底清理', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final controller = container.read(workbenchControllerProvider.notifier);

      controller.bindWorkspace('conv-cap', workspaceId: 'ws-1');
      for (var i = 0; i < 25; i++) {
        await controller.beforeBrowserAction(
          ownerId: 'conv-cap',
          action: 'click',
          arguments: {'ref': 'e$i'},
          cancellation: RunCancellation(),
        );
        controller.afterBrowserAction(
          ownerId: 'conv-cap',
          action: 'click',
          tabId: 'tab-1',
          ok: true,
        );
      }

      final state = container.read(workbenchControllerProvider)['conv-cap']!;
      expect(state.steps.length, 20);
      expect(state.stepCount, 25);
      expect(state.steps.first.stepNumber, 6);
      expect(state.steps.last.stepNumber, 25);

      controller.releaseOwner('conv-cap');
      expect(container.read(workbenchControllerProvider)['conv-cap'], isNull);
    });

    test('CommandTaskRepository.list 保留全部运行中任务并截断已完成历史数量', () async {
      final temp = await Directory.systemTemp.createTemp('phase-tasks-');
      addTearDown(() async {
        if (await temp.exists()) await temp.delete(recursive: true);
      });
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final wsRepo = WorkspaceRepository(db, temp);
      final convRepo = ConversationRepository(db, workspaces: wsRepo);
      final taskRepo = CommandTaskRepository(db);

      final conv = await convRepo.createConversation(title: 'Tasks');
      final ws = (await wsRepo.get(conv.workspaceId!))!;
      final snap = WorkspaceSnapshot(
        id: ws.id,
        name: ws.name,
        rootPath: ws.rootPath,
        environmentRoot: '/tmp/rootfs',
        environmentRevision: 'rev-1',
      );
      final base = DateTime.utc(2026, 1, 1);

      for (var i = 0; i < 5; i++) {
        await taskRepo.add(
          CommandTask(
            id: 'done-$i',
            conversationId: conv.id,
            workspace: snap,
            title: 'Done $i',
            command: 'echo $i',
            cwd: '/workspace',
            createdAt: base.add(Duration(minutes: i)),
            status: CommandTaskStatus.succeeded,
          ),
        );
      }
      await taskRepo.add(
        CommandTask(
          id: 'active-1',
          conversationId: conv.id,
          workspace: snap,
          title: 'Running',
          command: 'sleep 10',
          cwd: '/workspace',
          createdAt: base.subtract(const Duration(hours: 1)),
          status: CommandTaskStatus.running,
        ),
      );

      final bounded = await taskRepo.list(completedLimit: 2);
      expect(bounded.length, 3);
      expect(bounded.any((t) => t.id == 'active-1'), isTrue);
      expect(bounded.where((t) => !t.status.active).map((t) => t.id).toList(), [
        'done-4',
        'done-3',
      ]);
    });
  });
}
