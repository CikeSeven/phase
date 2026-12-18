import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/database_key.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/models/mcp_server_profile.dart';
import 'package:phase/data/models/ssh_profile.dart';
import 'package:phase/data/repositories/mcp_server_repository.dart';
import 'package:phase/data/repositories/ssh_profile_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:sqlite3/sqlite3.dart' as raw;

import '../../../support/fake_secure_storage.dart';

const _hexKey =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

void main() {
  for (final background in [false, true]) {
    test(
      'schema 21 → 22 加密迁移保留已有工作区与 MCP 服务，新增 SSH 配置表、外键 SET NULL 与 MCP 能力目录列 ($background)',
      () async {
        final dir = Directory.systemTemp.createTempSync(
          'phase_v22_upgrade_${background ? 'bg' : 'fg'}',
        );
        addTearDown(() => dir.deleteSync(recursive: true));
        final path = '${dir.path}/phase.sqlite';
        final keys = SecureKeyStorage(FakeSecureStorage());

        // 1. 先创建最新库以写入已有业务数据，再降回 schema 21 结构模拟老版本加密库。
        var db = openAppDatabase(
          path: path,
          hexKey: _hexKey,
          background: false,
        );
        final workspaces = WorkspaceRepository(db, dir);
        final existingWorkspace = await workspaces.create(
          '遗留会话工作区',
          id: 'ws-legacy',
        );
        final mcpRepo = McpServerRepository(db, keys);
        final now = DateTime.now();
        await mcpRepo.save(
          McpServerProfile(
            id: 'mcp-legacy',
            name: 'Legacy MCP',
            endpoint: 'https://mcp.example.com/rpc',
            definitionRevision: 'rev-legacy',
            createdAt: now,
            updatedAt: now,
            transport: McpTransport.streamableHttp,
          ),
        );
        await db.close();

        // 2. 用原始 SQLCipher 连接将库改造为真实 v21 结构（无 ssh_profiles、无 ssh_profile_id、无 MCP 目录列）。
        final fixture = raw.sqlite3.open(path)
          ..execute(sqliteKeyPragma(_hexKey));
        try {
          fixture.execute('PRAGMA foreign_keys = OFF');
          fixture.execute('DROP TABLE IF EXISTS ssh_profiles');
          fixture.execute('DROP INDEX IF EXISTS idx_workspaces_ssh_profile');
          fixture.execute(
            'CREATE TABLE workspaces_v21 ('
            'id TEXT NOT NULL PRIMARY KEY, '
            'name TEXT NOT NULL, '
            'environment_id TEXT NOT NULL, '
            'kind TEXT NOT NULL DEFAULT \'session\', '
            'deleting INTEGER NOT NULL DEFAULT 0, '
            'created_at INTEGER NOT NULL)',
          );
          fixture.execute(
            'INSERT INTO workspaces_v21 '
            'SELECT id, name, environment_id, kind, deleting, created_at '
            'FROM workspaces',
          );
          fixture.execute('DROP TABLE workspaces');
          fixture.execute('ALTER TABLE workspaces_v21 RENAME TO workspaces');

          fixture.execute(
            'CREATE TABLE mcp_servers_v21 ('
            'id TEXT NOT NULL PRIMARY KEY, '
            'profile_json TEXT NOT NULL, '
            'tools_json TEXT NOT NULL DEFAULT \'[]\', '
            'protocol_version TEXT NULL)',
          );
          fixture.execute(
            'INSERT INTO mcp_servers_v21 '
            'SELECT id, profile_json, tools_json, protocol_version '
            'FROM mcp_servers',
          );
          fixture.execute('DROP TABLE mcp_servers');
          fixture.execute('ALTER TABLE mcp_servers_v21 RENAME TO mcp_servers');
          fixture.execute('PRAGMA user_version = 21');
          fixture.execute('PRAGMA foreign_keys = ON');
        } finally {
          fixture.close();
        }

        // 3. 连续打开两次验证 v21 → v22 迁移幂等与完整性。
        for (var reopen = 0; reopen < 2; reopen++) {
          db = openAppDatabase(
            path: path,
            hexKey: _hexKey,
            background: background,
          );
          try {
            expect(
              (await db.customSelect('PRAGMA user_version').getSingle())
                  .data
                  .values
                  .single,
              db.schemaVersion,
            );
            final tables = {
              for (final row
                  in await db
                      .customSelect(
                        "SELECT name FROM sqlite_master WHERE type = 'table'",
                      )
                      .get())
                row.read<String>('name'),
            };
            expect(tables, contains('ssh_profiles'));

            final wsCols = {
              for (final row
                  in await db
                      .customSelect('PRAGMA table_info("workspaces")')
                      .get())
                row.read<String>('name'),
            };
            expect(wsCols, contains('ssh_profile_id'));

            final mcpCols = {
              for (final row
                  in await db
                      .customSelect('PRAGMA table_info("mcp_servers")')
                      .get())
                row.read<String>('name'),
            };
            expect(
              mcpCols,
              containsAll([
                'resources_json',
                'resource_templates_json',
                'prompts_json',
                'capabilities_json',
              ]),
            );

            // 验证旧记录保留完整
            final wsRepo = WorkspaceRepository(db, dir);
            final restoredWs = await wsRepo.get(existingWorkspace.id);
            expect(restoredWs, isNotNull);
            expect(restoredWs!.name, '遗留会话工作区');
            expect(restoredWs.sshProfileId, isNull);

            final restoredMcp = await McpServerRepository(
              db,
              keys,
            ).get('mcp-legacy');
            expect(restoredMcp, isNotNull);
            expect(restoredMcp!.profile.name, 'Legacy MCP');
            expect(restoredMcp.resources, isEmpty);
            expect(restoredMcp.prompts, isEmpty);

            // 首次打开测试 SSH profile 绑定与 ON DELETE SET NULL
            if (reopen == 0) {
              final sshRepo = SshProfileRepository(db, keys);
              final savedProfile = await sshRepo.save(
                id: 'ssh-prod',
                name: '生产机',
                host: '10.0.0.8',
                port: 22,
                username: 'deploy',
                authKind: SshAuthKind.privateKey,
                defaultRemoteRoot: '/srv/app',
              );
              await wsRepo.bindSshProfile(
                existingWorkspace.id,
                savedProfile.id,
              );
              expect(
                (await wsRepo.get(existingWorkspace.id))!.sshProfileId,
                'ssh-prod',
              );

              await sshRepo.delete('ssh-prod');
              expect(
                (await wsRepo.get(existingWorkspace.id))!.sshProfileId,
                isNull,
              );
            }

            expect(
              (await db.customSelect('PRAGMA quick_check').getSingle())
                  .data
                  .values
                  .single,
              'ok',
            );
            expect(
              await db.customSelect('PRAGMA foreign_key_check').get(),
              isEmpty,
            );
          } finally {
            await db.close();
          }
        }
      },
    );
  }
}
