import 'dart:convert';
import 'dart:math';

import 'package:apexduanju/app_state/playback_prefs.dart';
import 'package:apexduanju/app_state/sync_settings.dart';
import 'package:apexduanju/data/local/watch_store.dart';
import 'package:apexduanju/providers/sync_providers.dart';
import 'package:apexduanju/providers/watch_providers.dart';
import 'package:apexduanju/services/watch_sync_document.dart';
import 'package:apexduanju/services/watch_sync_service.dart';
import 'package:apexduanju/services/webdav_client.dart';
import 'package:apexduanju/services/webdav_sync_settings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

WatchSnapshot _item(int id, int at, {int position = 3}) => WatchSnapshot(
  seriesId: '$id',
  title: '剧$id\n"🌙',
  category: '剧情',
  kind: '短剧',
  episodes: 30,
  coverUrl: 'cover$id',
  coverColorsSeed: 'seed$id',
  lastEpisodeTitle: '开篇',
  progressSeconds: position,
  durationSeconds: 90,
  lastWatchAt: at,
);

SyncDocument _doc(
  List<WatchSnapshot> history, {
  List<WatchSnapshot> favorites = const [],
  Map<String, int> deleted = const {},
  Map<String, int> unfavorites = const {},
  SyncableSettings? settings,
  int updatedAt = 0,
}) => SyncDocument(
  history: history,
  favorites: favorites,
  deletedHistory: deleted,
  deletedFavorites: unfavorites,
  settings: settings,
  updatedAt: updatedAt,
);

class _Client extends WebDavClient {
  _Client(this.remote)
    : super(
        config: const WebDavConfig(serverUrl: '', username: '', password: ''),
      );
  SyncDocument remote;
  Future<void> Function()? duringUpload;

  @override
  Future<WebDavFile> downloadFile() async =>
      (content: remote.toJsonString(), etag: null);

  @override
  Future<void> upload(String content, {WebDavFile? basedOn}) async {
    await duringUpload?.call();
    remote = SyncDocument.fromJsonString(content);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('旧快照不受表头更新、跨集、重排、删除、清空或同步影响', () async {
    final store = await WatchStore.load();
    await store.upsertHistory(_item(1, 1));
    await store.upsertHistory(_item(2, 2));
    final initial = store.history();
    final watching = store.continueWatching();
    expect(store.history(), same(initial));
    expect(() => initial[0] = _item(3, 3), throwsUnsupportedError);
    expect(() => watching.removeLast(), throwsUnsupportedError);
    expect(() => watching.cast<Object>().clear(), throwsUnsupportedError);
    expect(() => initial[-1], throwsRangeError);
    expect(() => watching[2], throwsRangeError);
    await store.upsertHistory(_item(2, 3, position: 90));
    expect(store.continueWatching().single.seriesId, '1');
    final pending = store.upsertHistory(
      _item(2, 4).copyWith(lastEpisodeNumber: 2),
    );
    expect(store.continueWatching().first.lastEpisodeNumber, 2);
    await pending;
    await store.upsertHistory(_item(1, 6, position: 80));
    expect(store.continueWatching().first.seriesId, '1');
    await store.removeHistory('2');
    expect(store.history(), hasLength(1));
    await store.clearHistory();
    expect(store.continueWatching(), isEmpty);
    await store.applySyncedData(
      history: [_item(4, 7)],
      favorites: [],
      deletedHistory: {},
      deletedFavorites: {},
    );
    expect(store.continueWatching().single.seriesId, '4');
    expect(initial.map((i) => i.seriesId), ['2', '1']);
    expect(WatchStore.continuingFrom(initial), same(watching));
    expect(watching.map((i) => i.progressSeconds), [3, 3]);
    expect(
      WatchStore.continuingFrom([_item(1, 1, position: 90), _item(2, 2)])
          .single
          .seriesId,
      '2',
    );
  });

  test('快照的每个持久化字段单独变化时都不能视为相同', () {
    final entry = _item(1, 1);
    final original = entry.toJson();
    for (final field in original.entries) {
      final value = field.value;
      final changed = WatchSnapshot.fromJson({
        ...original,
        field.key: value is int ? value + 1 : '$value!',
      });
      expect(entry.sameContentAs(changed), isFalse, reason: field.key);
      expect(_doc([entry]).sameContentAs(_doc([changed])), isFalse);
      expect(
        _doc(
          [],
          favorites: [entry],
        ).sameContentAs(_doc([], favorites: [changed])),
        isFalse,
      );
    }
  });

  test('乱序、重复 ID、墓碑、设置、时间戳与旧版内容判等一致', () {
    final rng = Random(217);
    for (int i = 0; i < 500; i++) {
      final records = List.generate(
        rng.nextInt(42),
        (n) => _item(i.isEven ? n : rng.nextInt(5), n),
      );
      final other = records.toList()..shuffle(rng);
      if (i % 7 == 0 && other.isNotEmpty) {
        other[0] = other[0].copyWith(progressSeconds: 7);
      }
      final a = _doc(
        records,
        favorites: other,
        deleted: {'1': 1, '2': 2},
        unfavorites: {'3': 3},
        settings: const SyncableSettings(
          playbackRate: 1,
          nickname: '用户',
          updatedAt: 1,
        ),
      );
      final b = _doc(
        other,
        favorites: records,
        deleted: {'2': 2, '1': i % 11 == 0 ? 0 : 1},
        unfavorites: i % 17 == 0 ? {} : {'3': 3},
        updatedAt: i,
        settings: i % 13 == 0
            ? null
            : SyncableSettings(
                playbackRate: i % 19 == 0 ? 2 : 1,
                nickname: i % 23 == 0 ? '新' : '用户',
                updatedAt: i,
              ),
      );
      final legacy = a.contentSignature() == b.contentSignature();
      expect(a.sameContentAs(b), legacy, reason: 'round $i');
      expect(b.sameContentAs(a), legacy, reason: 'reverse $i');
    }
  });

  test('同步上传尚未返回时本地更新、删除、收藏仍胜出并能重载', () async {
    final store = await WatchStore.load();
    await store.upsertHistory(_item(1, 1));
    await store.upsertHistory(_item(2, 2));
    await store.toggleFavorite(_item(3, 1));
    final client = _Client(
      _doc([_item(4, 4), _item(2, 2)], favorites: [_item(3, 1)]),
    );
    client.duringUpload = () async {
      await store.upsertHistory(_item(1, 10, position: 50));
      await store.removeHistory('2');
      await store.removeFavorite('3');
      await store.toggleFavorite(_item(5, 5));
    };
    final sync = WatchSyncService(config: client.config, client: client);
    final result = await sync.sync(store);
    expect(result.historyChanged, isTrue);
    expect(result.favoritesChanged, isFalse);
    expect(result.pulledRecords, 1);
    final restored = await WatchStore.load();
    expect(restored.history().map((e) => e.seriesId), ['1', '4']);
    expect(restored.history().first.progressSeconds, 50);
    expect(restored.favorites().single.seriesId, '5');
    expect(restored.deletedHistory(), contains('2'));
    expect(restored.deletedFavorites(), contains('3'));
    client.duringUpload = null;
    expect((await sync.sync(restored)).uploaded, isTrue);
    expect((await sync.sync(restored)).uploaded, isFalse);
  });

  test('只拉取不上传时，应用云端倍速期间的新进度也参与最终合并', () async {
    final store = await WatchStore.load();
    await store.upsertHistory(_item(1, 1));
    final initial = await readSyncableSettings();
    final remote = SyncableSettings(
      playbackRate: initial.playbackRate == 1.5 ? 2 : 1.5,
      nickname: initial.nickname,
      updatedAt: initial.updatedAt + 1,
    );
    final client = _Client(
      _doc([_item(2, 6), _item(1, 5, position: 10)], settings: remote),
    );
    final sync = WatchSyncService(config: client.config, client: client);
    Future<void>? localSave;
    void saveOnRateChange() {
      localSave = store.upsertHistory(_item(1, 10, position: 67));
    }

    playbackRateNotifier.addListener(saveOnRateChange);
    addTearDown(() {
      playbackRateNotifier.removeListener(saveOnRateChange);
      playbackRateNotifier.value = initial.playbackRate;
    });
    final result = await sync.sync(store);
    expect(localSave, isNotNull);
    await localSave;
    expect(result.uploaded, isFalse);
    expect(result.pulledRecords, 1);
    expect((await readSyncableSettings()).updatedAt, remote.updatedAt);
    final restored = await WatchStore.load();
    expect(restored.history().map((e) => e.seriesId), ['1', '2']);
    expect(restored.continueWatching().first.progressSeconds, 67);
    expect((await sync.sync(restored)).uploaded, isTrue);
    expect(client.remote.history.first.progressSeconds, 67);
    expect((await sync.sync(restored)).uploaded, isFalse);
  });

  test('只改收藏、只改墓碑和清空列表不会误写其他集合或回环通知', () async {
    final store = await WatchStore.load();
    await store.upsertHistory(_item(1, 3));
    final old = store.history();
    final settings = await readSyncableSettings();
    final now = DateTime.now().millisecondsSinceEpoch;
    final client = _Client(
      _doc(old, favorites: [_item(2, 2)], settings: settings),
    );
    final sync = WatchSyncService(config: client.config, client: client);
    int changes = 0;
    final subscription = store.changes.listen((_) => changes++);
    addTearDown(subscription.cancel);
    final added = await sync.sync(store);
    expect(added.historyChanged, isFalse);
    expect(added.favoritesChanged, isTrue);
    expect(store.history(), same(old));
    client.remote = _doc(
      old,
      favorites: store.favorites(),
      deleted: {'9': now},
      settings: settings,
    );
    final tombstone = await sync.sync(store);
    expect(tombstone.historyChanged || tombstone.favoritesChanged, isFalse);
    expect((await WatchStore.load()).deletedHistory()['9'], now);
    client.remote = _doc(
      [],
      deleted: {'1': now, '9': now},
      unfavorites: {'2': now},
      settings: settings,
    );
    final cleared = await sync.sync(store);
    expect(cleared.historyChanged && cleared.favoritesChanged, isTrue);
    final reload = await WatchStore.load();
    expect(reload.history(), isEmpty);
    expect(reload.favorites(), isEmpty);
    expect(reload.deletedFavorites()['2'], now);
    expect(changes, 0);
  });

  test('更新现有历史只刷新历史，更新收藏只刷新收藏，重复同步均不刷新', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final store = await WatchStore.load();
    await store.upsertHistory(_item(1, 1));
    await store.toggleFavorite(_item(2, 2));
    await const WebDavSyncSettings(
      config: WebDavConfig(
        serverUrl: 'https://mock.invalid/',
        username: 'test',
        password: 'test',
      ),
    ).save();
    final settings = await readSyncableSettings();
    final c = ProviderContainer.test(
      overrides: [watchStoreProvider.overrideWith((ref) async => store)],
    );
    await c.read(webDavSyncProvider.future);
    final controller = c.read(webDavSyncProvider.notifier);
    final initial = await c.read(historyProvider.future);
    final oldFavorites = await c.read(favoritesProvider.future);
    Future<void> pull(SyncDocument doc) async {
      final result = await http.runWithClient(
        () => controller.syncNow(),
        () => MockClient((request) async {
          expect(request.method, 'GET');
          return http.Response.bytes(utf8.encode(doc.toJsonString()), 200);
        }),
      );
      expect(result, startsWith('同步完成'));
    }

    await pull(
      _doc(
        [_item(1, 5, position: 67)],
        favorites: oldFavorites,
        settings: settings,
      ),
    );
    final updated = await c.read(historyProvider.future);
    expect(updated, isNot(same(initial)));
    expect(updated.single.progressSeconds, 67);
    expect(c.read(continueWatchingProvider).single.progressSeconds, 67);
    expect(await c.read(favoritesProvider.future), same(oldFavorites));
    final doc = _doc(
      updated,
      favorites: [_item(3, 7), ...oldFavorites],
      settings: settings,
    );
    await pull(doc);
    final favorites = await c.read(favoritesProvider.future);
    expect(favorites.first.seriesId, '3');
    expect(await c.read(historyProvider.future), same(updated));
    await pull(doc);
    expect(await c.read(favoritesProvider.future), same(favorites));
    expect(await c.read(historyProvider.future), same(updated));
  });

  test('删除一条历史仍会一起持久化另一侧过期墓碑的清理', () async {
    SharedPreferences.setMockInitialValues({
      WatchStore.deletedFavoritesKey: '{"stale":1}',
    });
    final store = await WatchStore.load();
    expect(store.deletedFavorites(), contains('stale'));
    await store.upsertHistory(_item(1, 2));
    await store.removeHistory('1');
    final reload = await WatchStore.load();
    expect(reload.deletedFavorites(), isEmpty);
    expect(reload.deletedHistory(), contains('1'));
  });

  test('只写失败状态不回滚期间保存的新配置、策略和模式', () async {
    const old = WebDavSyncSettings(
      config: WebDavConfig(serverUrl: '', username: '', password: ''),
    );
    final changed = old.copyWith(
      mode: SyncMode.daily,
      strategy: SyncStrategy.localOverwrite,
      config: const WebDavConfig(
        serverUrl: 'https://mock.invalid/',
        username: 'test',
        password: 'test',
      ),
    );
    await changed.save();
    await old.copyWith(lastSyncOk: false).save(statusOnly: true);
    final reload = await WebDavSyncSettings.load();
    expect(reload.isConfigured, isTrue);
    expect(reload.strategy, SyncStrategy.localOverwrite);
    expect(reload.mode, SyncMode.daily);
    expect(reload.lastSyncOk, isFalse);
  });
}
