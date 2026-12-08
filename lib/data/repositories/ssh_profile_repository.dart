import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/error/failure.dart';
import '../../core/utils/id.dart';
import '../datasources/local/app_database.dart';
import '../datasources/local/secure_key_storage.dart';
import '../models/ssh_profile.dart';

part 'ssh_profile_repository.g.dart';

/// SSH 远程主机配置与安全凭据仓储。
///
/// 元数据存加密数据库 `ssh_profiles`，密码/私钥/口令仅存 `SecureKeyStorage`。
class SshProfileRepository {
  const SshProfileRepository(this.db, this.keys);

  final AppDatabase db;
  final SecureKeyStorage keys;

  SshProfile _mapRow(SshProfileRow row) => SshProfile(
    id: row.id,
    name: row.name,
    host: row.host,
    port: row.port,
    username: row.username,
    authKind: SshAuthKind.values.byName(
      SshAuthKind.values.any((e) => e.name == row.authKind)
          ? row.authKind
          : SshAuthKind.privateKey.name,
    ),
    credentialRef: row.credentialRef,
    defaultRemoteRoot: row.defaultRemoteRoot,
    hostKeyType: row.hostKeyType,
    hostKeyFingerprint: row.hostKeyFingerprint,
    createdAt: row.createdAt,
    updatedAt: row.updatedAt,
  );

  Future<T> _guard<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on Failure {
      rethrow;
    } catch (error) {
      throw StorageFailure('SSH 主机配置读写失败', cause: error);
    }
  }

  Stream<List<SshProfile>> watchAll() =>
      (db.select(db.sshProfiles)
            ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]))
          .watch()
          .map((rows) => rows.map(_mapRow).toList());

  Future<List<SshProfile>> listAll() => _guard(() async {
    final rows = await (db.select(
      db.sshProfiles,
    )..orderBy([(t) => OrderingTerm.desc(t.updatedAt)])).get();
    return rows.map(_mapRow).toList();
  });

  Future<SshProfile?> get(String id) => _guard(() async {
    final row = await (db.select(
      db.sshProfiles,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    return row == null ? null : _mapRow(row);
  });

  Future<SshCredentials?> readCredentials(SshProfile profile) async {
    final ref = profile.credentialRef;
    if (ref == null || ref.isEmpty) return null;
    final raw = await keys.readSsh(ref);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      return SshCredentials.fromJson(decoded);
    } on FormatException {
      return null;
    }
  }

  /// 保存或更新 SSH 配置；[credentials] 为 null 时保留已有安全凭据。
  /// 当主机或端口变化时自动清除旧主机指纹，要求重新 TOFU 校验。
  Future<SshProfile> save({
    String? id,
    required String name,
    required String host,
    required int port,
    required String username,
    required SshAuthKind authKind,
    required String defaultRemoteRoot,
    SshCredentials? credentials,
    bool clearCredentials = false,
  }) => _guard(() async {
    final cleanName = name.trim();
    final cleanHost = host.trim();
    final cleanUser = username.trim();
    final cleanRoot = defaultRemoteRoot.trim().isEmpty
        ? '/root'
        : defaultRemoteRoot.trim();
    if (cleanName.isEmpty || cleanName.length > 100) {
      throw const OperationFailure('主机名称需为 1–100 个字符');
    }
    if (cleanHost.isEmpty ||
        cleanHost.length > 255 ||
        cleanHost.contains(RegExp(r'\s'))) {
      throw const OperationFailure('主机地址格式无效');
    }
    if (port < 1 || port > 65535) {
      throw const OperationFailure('SSH 端口需在 1–65535 之间');
    }
    if (cleanUser.isEmpty || cleanUser.length > 128) {
      throw const OperationFailure('用户名需为 1–128 个字符');
    }
    if (!cleanRoot.startsWith('/') || cleanRoot.contains('\u0000')) {
      throw const OperationFailure('默认远端目录必须是绝对路径');
    }

    final existing = id == null ? null : await get(id);
    final now = DateTime.now();
    final profileId = existing?.id ?? id ?? generateId();
    final endpointChanged =
        existing != null &&
        (existing.host != cleanHost || existing.port != port);

    String? credRef = existing?.credentialRef;
    if (clearCredentials && credRef != null) {
      await keys.deleteSsh(credRef);
      credRef = null;
    } else if (credentials != null && !credentials.isEmpty) {
      final previous = existing == null
          ? null
          : await readCredentials(existing);
      final merged = SshCredentials(
        password: credentials.password ?? previous?.password,
        privateKey: credentials.privateKey ?? previous?.privateKey,
        passphrase: credentials.passphrase ?? previous?.passphrase,
      );
      credRef ??= generateId();
      await keys.writeSsh(credRef, jsonEncode(merged.toJson()));
    }

    final hostKeyType = endpointChanged ? null : existing?.hostKeyType;
    final hostKeyFingerprint = endpointChanged
        ? null
        : existing?.hostKeyFingerprint;

    final companion = SshProfilesCompanion.insert(
      id: profileId,
      name: cleanName,
      host: cleanHost,
      port: Value(port),
      username: cleanUser,
      authKind: Value(authKind.name),
      credentialRef: Value(credRef),
      defaultRemoteRoot: Value(cleanRoot),
      hostKeyType: Value(hostKeyType),
      hostKeyFingerprint: Value(hostKeyFingerprint),
      createdAt: existing?.createdAt ?? now,
      updatedAt: now,
    );
    await db.into(db.sshProfiles).insertOnConflictUpdate(companion);
    return (await get(profileId))!;
  });

  Future<SshProfile> updateTrustedHostKey(
    String id, {
    required String keyType,
    required String fingerprint,
  }) => _guard(() async {
    await (db.update(db.sshProfiles)..where((t) => t.id.equals(id))).write(
      SshProfilesCompanion(
        hostKeyType: Value(keyType),
        hostKeyFingerprint: Value(fingerprint),
        updatedAt: Value(DateTime.now()),
      ),
    );
    final updated = await get(id);
    if (updated == null) throw const OperationFailure('SSH 配置不存在');
    return updated;
  });

  Future<void> clearTrustedHostKey(String id) => _guard(() async {
    await (db.update(db.sshProfiles)..where((t) => t.id.equals(id))).write(
      SshProfilesCompanion(
        hostKeyType: const Value(null),
        hostKeyFingerprint: const Value(null),
        updatedAt: Value(DateTime.now()),
      ),
    );
  });

  Future<void> delete(String id) => _guard(() async {
    final existing = await get(id);
    if (existing == null) return;
    await (db.delete(db.sshProfiles)..where((t) => t.id.equals(id))).go();
    if (existing.credentialRef case final ref?) {
      await keys.deleteSsh(ref);
    }
  });
}

@Riverpod(keepAlive: true)
Future<SshProfileRepository> sshProfileRepository(Ref ref) async {
  final db = await ref.watch(appDatabaseProvider.future);
  final keys = ref.watch(secureKeyStorageProvider);
  return SshProfileRepository(db, keys);
}

@riverpod
Stream<List<SshProfile>> sshProfilesStream(Ref ref) async* {
  final repo = await ref.watch(sshProfileRepositoryProvider.future);
  yield* repo.watchAll();
}
