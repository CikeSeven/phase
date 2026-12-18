import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/reasoning_effort.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('按服务商与模型 ID 独立读写推理等级，同名模型互不干扰', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = SettingsStorage(prefs);

    expect(
      storage.readModelReasoningEffort(profileId: 'daily', model: 'think-1'),
      ReasoningEffort.off,
    );

    await storage.writeModelReasoningEffort(
      profileId: 'daily',
      model: 'think-1',
      effort: ReasoningEffort.high,
    );
    await storage.writeModelReasoningEffort(
      profileId: 'workspace',
      model: 'think-1',
      effort: ReasoningEffort.low,
    );
    await storage.writeModelReasoningEffort(
      profileId: 'daily',
      model: 'think-2',
      effort: ReasoningEffort.max,
    );

    // 重新构造实例验证持久化结果。
    final reloaded = SettingsStorage(prefs);
    expect(
      reloaded.readModelReasoningEffort(profileId: 'daily', model: 'think-1'),
      ReasoningEffort.high,
    );
    expect(
      reloaded.readModelReasoningEffort(
        profileId: 'workspace',
        model: 'think-1',
      ),
      ReasoningEffort.low,
    );
    expect(
      reloaded.readModelReasoningEffort(profileId: 'daily', model: 'think-2'),
      ReasoningEffort.max,
    );
    expect(
      reloaded.readModelReasoningEffort(profileId: 'daily', model: 'unseen'),
      ReasoningEffort.off,
    );
  });

  test('旧版全局 last_reasoning_effort 仅迁移归属至旧模型，切换新模型不会错误继承', () async {
    SharedPreferences.setMockInitialValues({
      'last_profile_id': 'daily',
      'last_model': 'think-old',
      'last_reasoning_effort': 'high',
    });
    final prefs = await SharedPreferences.getInstance();
    final storage = SettingsStorage(prefs);

    // 旧模型继承旧推理等级，其他模型默认关闭。
    expect(
      storage.readModelReasoningEffort(profileId: 'daily', model: 'think-old'),
      ReasoningEffort.high,
    );
    expect(
      storage.readModelReasoningEffort(
        profileId: 'workspace',
        model: 'think-new',
      ),
      ReasoningEffort.off,
    );

    // 切换最近模型后，即使不修改推理等级也会先固化迁移并清除旧键，重启不串值。
    await storage.writeLastModelSelection(
      profileId: 'workspace',
      model: 'think-new',
    );
    expect(prefs.getString('last_reasoning_effort'), isNull);

    final restarted = SettingsStorage(prefs);
    expect(
      restarted.readModelReasoningEffort(
        profileId: 'daily',
        model: 'think-old',
      ),
      ReasoningEffort.high,
    );
    expect(
      restarted.readModelReasoningEffort(
        profileId: 'workspace',
        model: 'think-new',
      ),
      ReasoningEffort.off,
    );
  });

  test('旧版仅存 last_reasoning_effort 无模型信息时在首次写入前兼容，写入后按新表生效', () async {
    SharedPreferences.setMockInitialValues({'last_reasoning_effort': 'medium'});
    final prefs = await SharedPreferences.getInstance();
    final storage = SettingsStorage(prefs);

    expect(
      storage.readModelReasoningEffort(profileId: 'p1', model: 'm1'),
      ReasoningEffort.medium,
    );

    await storage.writeModelReasoningEffort(
      profileId: 'p1',
      model: 'm1',
      effort: ReasoningEffort.low,
    );
    expect(prefs.getString('last_reasoning_effort'), isNull);
    expect(
      storage.readModelReasoningEffort(profileId: 'p1', model: 'm1'),
      ReasoningEffort.low,
    );
    expect(
      storage.readModelReasoningEffort(profileId: 'p1', model: 'm2'),
      ReasoningEffort.off,
    );
  });

  test('损坏的持久化映射 JSON 安全回退为默认关闭且允许后续覆盖写入', () async {
    SharedPreferences.setMockInitialValues({
      'model_reasoning_efforts_v1': '{invalid-json',
    });
    final prefs = await SharedPreferences.getInstance();
    final storage = SettingsStorage(prefs);

    expect(
      storage.readModelReasoningEffort(profileId: 'p1', model: 'm1'),
      ReasoningEffort.off,
    );
    await storage.writeModelReasoningEffort(
      profileId: 'p1',
      model: 'm1',
      effort: ReasoningEffort.xhigh,
    );
    final decoded = jsonDecode(
      prefs.getString('model_reasoning_efforts_v1')!,
    ) as Map<String, dynamic>;
    expect((decoded['p1'] as Map<String, dynamic>)['m1'], 'xhigh');
  });

  test('持久化失败时不污染内存缓存并抛出 StorageFailure', () async {
    SharedPreferences.setMockInitialValues({});
    final backing = await SharedPreferences.getInstance();
    final flaky = _FailingSetStringPrefs(backing);
    final storage = SettingsStorage(flaky);

    await storage.writeModelReasoningEffort(
      profileId: 'p1',
      model: 'm1',
      effort: ReasoningEffort.low,
    );
    flaky.failWrites = true;

    await expectLater(
      () => storage.writeModelReasoningEffort(
        profileId: 'p1',
        model: 'm1',
        effort: ReasoningEffort.max,
      ),
      throwsA(isA<StorageFailure>()),
    );
    expect(
      storage.readModelReasoningEffort(profileId: 'p1', model: 'm1'),
      ReasoningEffort.low,
    );
  });
}

class _FailingSetStringPrefs implements SharedPreferences {
  _FailingSetStringPrefs(this._inner);

  final SharedPreferences _inner;
  bool failWrites = false;

  @override
  Future<bool> setString(String key, String value) async {
    if (failWrites) return false;
    return _inner.setString(key, value);
  }

  @override
  String? getString(String key) => _inner.getString(key);

  @override
  Future<bool> remove(String key) => _inner.remove(key);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
