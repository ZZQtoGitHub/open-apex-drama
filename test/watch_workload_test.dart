import 'dart:convert';

import 'package:apexduanju/app_state/sync_settings.dart';
import 'package:apexduanju/data/local/watch_store.dart';
import 'package:apexduanju/providers/sync_providers.dart';
import 'package:apexduanju/providers/watch_providers.dart';
import 'package:apexduanju/services/watch_sync_document.dart';
import 'package:apexduanju/services/watch_sync_service.dart';
import 'package:apexduanju/services/webdav_client.dart';
import 'package:apexduanju/services/webdav_sync_settings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

// 只计测试创建的本地对象；云端 JSON 解出的普通快照不计入 toJson。
class _Record extends WatchSnapshot {
  const _Record(int i, {int seconds = 1})
    : super(
        seriesId: 'drama-$i',
        title: '剧$i「测试」🎬',
        kind: '短剧',
        category: '都市',
        episodes: 60,
        coverColorsSeed: 'seed-$i',
        lastWatchAt: 10000 - i + seconds,
        progressSeconds: seconds,
        durationSeconds: 2000,
      );

  static int eligibilityChecks = 0;
  static int encodes = 0;

  @override
  bool get isInProgress {
    eligibilityChecks++;
    return super.isInProgress;
  }

  @override
  Map<String, Object> toJson() {
    encodes++;
    return super.toJson();
  }
}

class _Remote extends WebDavClient {
  _Remote(this.data)
    : super(
        config: const WebDavConfig(serverUrl: '', username: '', password: ''),
      );

  String data;
  int gets = 0;

  @override
  Future<WebDavFile> downloadFile() async {
    gets++;
    return (content: data, etag: null);
  }

  @override
  Future<void> upload(String content, {WebDavFile? basedOn}) async =>
      fail('两端一致或只拉取时不应上传');
}

// 跨版本对照时只解除工作量上限，正确性、请求和持久化断言一直生效。
void _metric(String key, int value, {int? maximum}) {
  debugPrintSynchronously('METRIC $key=$value');
  if (maximum != null && !const bool.fromEnvironment('WATCH_COMPARE_ONLY')) {
    expect(value, lessThanOrEqualTo(maximum), reason: key);
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/shared_preferences');
  final values = <String, Object>{};
  final writes = <String>[];
  int bytes = 0;

  setUp(() {
    SharedPreferences.resetStatic();
    values.clear();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'getAll') return values;
      final key = call.arguments['key'] as String;
      writes.add(key);
      if (call.method == 'remove') {
        values.remove(key);
        return true;
      }
      expect(call.method, isIn(['setString', 'setInt', 'setBool']));
      final value = call.arguments['value'] as Object;
      values[key] = value;
      if (value is String) bytes += utf8.encode(value).length;
      return true;
    });
  });

  Future<WatchStore> seed() async {
    final store = await WatchStore.load();
    expect(store.isPersistent, isTrue);
    await store.applySyncedData(
      history: List.generate(100, (i) => _Record(i)),
      favorites: List.generate(100, (i) => _Record(i + 100)),
      deletedHistory: const {},
      deletedFavorites: const {},
    );
    writes.clear();
    bytes = 0;
    return store;
  }

  test('工作量对照：半小时 360 次进度保存，每次核对全量 v1 和继续观看', () async {
    final store = await seed();
    final container = ProviderContainer.test(
      overrides: [watchStoreProvider.overrideWith((ref) async => store)],
    );
    await container.read(historyProvider.future);
    final history = container.read(historyProvider.notifier);
    final first = container.read(continueWatchingProvider);
    expect(first, hasLength(100));
    _Record.eligibilityChecks = 0;
    for (int n = 1; n <= 360; n++) {
      await history.upsertWatchProgress(_Record(0, seconds: n * 5));
      final entries = container.read(continueWatchingProvider);
      expect(entries.first.progressSeconds, n * 5);
      expect(entries.last, same(first.last));
      expect(entries, hasLength(100));
      expect(
        values['flutter.${WatchStore.historyKey}'],
        WatchStore.encodeEntries(store.history()),
      );
    }
    _metric('eligibility_checks', _Record.eligibilityChecks, maximum: 360);
    _metric('progress_writes', writes.length);
    expect(writes, hasLength(360));
    expect(first.first.progressSeconds, 1);
    SharedPreferences.resetStatic();
    expect((await WatchStore.load()).history().first.progressSeconds, 1800);
  });

  test('工作量对照：双端一致时同步十次，再仅拉取一条历史变动', () async {
    final store = await seed();
    final settings = await readSyncableSettings();
    final remote = _Remote(
      SyncDocument.fromStore(store, settings: settings).toJsonString(),
    );
    final sync = WatchSyncService(client: remote, config: remote.config);
    _Record.encodes = 0;
    for (int n = 0; n < 10; n++) {
      final result = await sync.sync(store);
      expect(result.uploaded, isFalse);
      expect(result.pulledRecords, 0);
    }
    _metric('unchanged_sync_local_to_json', _Record.encodes, maximum: 0);
    _metric('unchanged_sync_gets', remote.gets);
    expect(writes, isEmpty);
    expect(remote.gets, 10);
    remote.data = SyncDocument(
      history: [const _Record(0, seconds: 90), ...store.history().skip(1)],
      favorites: store.favorites(),
      deletedHistory: const {},
      deletedFavorites: const {},
      settings: settings,
    ).toJsonString();
    final result = await sync.sync(store);
    expect(result.uploaded, isFalse);
    _metric('history_pull_writes', writes.length, maximum: 1);
    _metric('history_pull_utf8_value_bytes', bytes);
    expect(writes, contains('flutter.${WatchStore.historyKey}'));
    SharedPreferences.resetStatic();
    final loaded = await WatchStore.load();
    expect(loaded.history().first.progressSeconds, 90);
    expect(loaded.history(), hasLength(100));
    expect(loaded.favorites(), hasLength(100));
    expect(loaded.favorites().first.seriesId, 'drama-100');
  });

  test('工作量对照：控制器连续十次无差异同步，统计设置写入和列表刷新', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final store = await seed();
    const config = WebDavConfig(
      serverUrl: 'https://mock.invalid/',
      username: 'test',
      password: 'test',
    );
    await const WebDavSyncSettings(config: config).save();
    final remote = SyncDocument.fromStore(
      store,
      settings: await readSyncableSettings(),
    ).toJsonString();
    final container = ProviderContainer.test(
      overrides: [watchStoreProvider.overrideWith((ref) async => store)],
    );
    await container.read(webDavSyncProvider.future);
    final controller = container.read(webDavSyncProvider.notifier);
    var history = await container.read(historyProvider.future);
    var favorites = await container.read(favoritesProvider.future);
    int replacements = 0;
    int gets = 0;
    writes.clear();
    for (int i = 0; i < 10; i++) {
      final message = await http.runWithClient(
        () => controller.syncNow(),
        () => MockClient((request) async {
          expect(request.method, 'GET');
          gets++;
          return http.Response.bytes(utf8.encode(remote), 200);
        }),
      );
      expect(message, startsWith('同步完成'));
      final nextHistory = await container.read(historyProvider.future);
      final nextFavorites = await container.read(favoritesProvider.future);
      if (!identical(history, nextHistory)) replacements++;
      if (!identical(favorites, nextFavorites)) replacements++;
      history = nextHistory;
      favorites = nextFavorites;
    }
    expect(gets, 10);
    _metric('unchanged_sync_settings_writes', writes.length, maximum: 20);
    _metric('unchanged_sync_replaced_lists', replacements, maximum: 0);
    SharedPreferences.resetStatic();
    final restored = await WebDavSyncSettings.load();
    expect(restored.isConfigured, isTrue);
    expect(restored.lastSyncOk, isTrue);
    expect(restored.lastSyncAt, isNotNull);
  });
}
