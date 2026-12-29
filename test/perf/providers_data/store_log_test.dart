import 'dart:async';

import 'package:apexduanju/data/local/resolve_log_queue.dart';
import 'package:apexduanju/data/local/watch_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

WatchSnapshot _item(String id, int time) => WatchSnapshot(
  seriesId: id,
  title: '$id\n"尾部", []\\🎬',
  category: '分类',
  kind: '短剧',
  episodes: 8,
  coverColorsSeed: id,
  progressSeconds: time,
  lastWatchAt: time,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('旧版无序、连写、插入、删除、同步及清空后均与完整 JSON 严格一致', () async {
    SharedPreferences.setMockInitialValues({
      WatchStore.historyKey: WatchStore.encodeEntries([
        for (int i = 0; i <= WatchStore.historyLimit; i++) _item('$i', i),
      ]),
    });
    final prefs = await SharedPreferences.getInstance();
    final store = await WatchStore.load();
    void check() {
      expect(
        prefs.getString(WatchStore.historyKey),
        WatchStore.encodeEntries(store.history()),
      );
    }

    Future<void> save(WatchSnapshot entry) async {
      await store.upsertHistory(entry);
      check();
    }

    await save(_item('0', 1));
    expect(store.history().length, WatchStore.historyLimit);
    expect(store.history().first.seriesId, '100');
    await save(_item('100', 200));
    await save(_item('100', 205));
    await save(_item('100', 208).copyWith(progressSeconds: 0));
    expect(store.history().first.progressSeconds, 205);
    await save(_item('100', 209).copyWith(lastEpisodeNumber: 2, progressSeconds: 0));
    expect(store.history().first.progressSeconds, 0);
    await save(_item('new', 210));
    await save(_item('new', 211));
    await store.removeHistory('100');
    await save(_item('new', 212));
    await store.applySyncedData(
      history: [_item('a', 2), _item('new', 213)],
      favorites: const [],
      deletedHistory: const {},
      deletedFavorites: const {},
    );
    await save(_item('new', 214));
    await save(_item('new', 215));
    await store.clearHistory();
    check();
    await save(_item('new', 216));
    expect(store.deletedHistory(), isNot(contains('new')));
  });

  test('日志阻塞时串行、有界，饱和时保留每类最新关键事件', () async {
    final gate = Completer<void>();
    final batches = <String>[];
    final queue = ResolveLogQueue(append: (text) async {
      batches.add(text);
      await gate.future;
    });
    queue.add('start', ResolveLogKind.ordinary);
    queue.add('recovery', ResolveLogKind.recovery);
    queue.add('retry', ResolveLogKind.retry);
    for (int i = 0; i <= ResolveLogQueue.limit; i++) {
      queue.add('fail-$i', ResolveLogKind.failure);
    }
    queue.add('discard', ResolveLogKind.ordinary);
    expect(batches, ['start\n']);
    gate.complete();
    await queue.idle;
    expect(batches, hasLength(2));
    expect(batches.last, contains('dropped=4\n'));
    expect(batches.last, contains('recovery\nretry\n'));
    expect(batches.last, endsWith('fail-${ResolveLogQueue.limit}\n'));
    expect(batches.last, isNot(contains('discard')));
  });

  test('日志异步追加失败不向外抛，下一批仍可追加', () async {
    int writes = 0;
    final queue = ResolveLogQueue(append: (_) async {
      if (++writes == 1) throw StateError('not writable');
    });
    queue.add('a', ResolveLogKind.failure);
    await queue.idle;
    queue.add('b', ResolveLogKind.recovery);
    await queue.idle;
    expect(writes, 2);
  });
}
