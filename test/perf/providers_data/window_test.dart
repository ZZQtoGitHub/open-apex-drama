import 'dart:async';

import 'package:apexduanju/data/mock_data.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/data/repository/repositories.dart';
import 'package:apexduanju/models/catalog.dart';
import 'package:apexduanju/models/series_detail.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Rank implements RankRepository {
  int calls = 0;

  @override
  Future<RankPage> rankPage({String? contentId, String? boardId}) async {
    calls++;
    return RankPage(
      tabs: const <RankTab>[],
      entries: const <RankEntry>[],
      contentId: contentId ?? '',
      boardId: boardId ?? '',
    );
  }
}

class _RecoveringFeed implements CatalogRepository {
  int calls = 0;

  @override
  Future<DramaPage> discoverFeed(String channelLabel, {String cursor = ''}) async {
    if (++calls == 1) throw UnsupportedError('not ready');
    return DramaPage(items: mockDramas);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Catalog extends MockCatalogRepository {
  final detail = Completer<SeriesDetailData>();
  int details = 0;
  int feeds = 0;
  bool fail = false;

  @override
  Future<SeriesDetailData> seriesDetail(String seriesId) {
    details++;
    return detail.future;
  }

  @override
  Future<DramaPage> discoverFeed(String channelLabel, {String cursor = ''}) async {
    feeds++;
    return DramaPage(items: mockDramas);
  }

  @override
  Future<List<String>> suggest(String prefix) async {
    if (fail) throw StateError('temporary');
    return <String>[prefix];
  }
}

void main() {
  test('rank A → B → A 按两个值复用；显式失效仍能重取', () async {
    final rank = _Rank();
    final c = ProviderContainer.test(
      overrides: [rankRepositoryProvider.overrideWithValue(rank)],
    );
    Future<RankPage> load(String id) => c.read(
      rankPageProvider((contentId: id, boardId: 'hot')).future,
    );
    final first = await load('A');
    await load('B');
    await c.pump();
    expect(await load('A'), same(first));
    expect(rank.calls, 2);
    c.invalidate(rankPageProvider((contentId: 'A', boardId: 'hot')));
    await load('A');
    expect(rank.calls, 3);
  });

  test('联想 FIFO 只保留最近 16 个成功键，手动刷新不重复占位', () async {
    final c = ProviderContainer.test(
      overrides: [catalogRepositoryProvider.overrideWithValue(_Catalog())],
    );
    for (int i = 0; i < 17; i++) {
      await c.read(suggestProvider('$i').future);
    }
    c.invalidate(suggestProvider('4'));
    await c.read(suggestProvider('4').future);
    await c.pump();
    expect(c.read(suggestProvider('0').exists), isFalse);
    for (int i = 1; i < 17; i++) {
      expect(c.read(suggestProvider('$i').exists), isTrue);
    }
  });

  testWidgets('联想失败可重取；TTL 不刷新仍有监听的键', (tester) async {
    final repo = _Catalog()..fail = true;
    final c = ProviderContainer(
      overrides: [catalogRepositoryProvider.overrideWithValue(repo)],
    );
    try {
      final key = suggestProvider('A');
      final sub = c.listen(key, (_, _) {});
      await tester.pump(Duration.zero);
      repo.fail = false;
      c.invalidate(key);
      await tester.pump(Duration.zero);
      expect(c.read(key).value, ['A']);
      await tester.pump(const Duration(seconds: 31));
      expect(c.read(key).value, ['A']);
      sub.close();
      await tester.pump(Duration.zero);
      expect(c.read(key.exists), isFalse);
    } finally {
      c.dispose();
    }
  });

  test('播放页只读详情 future：保在途，成功后短期重进复用', () async {
    final repo = _Catalog();
    final c = ProviderContainer.test(
      overrides: [catalogRepositoryProvider.overrideWithValue(repo)],
    );
    final detail = seriesDetailProvider('s');
    final first = c.read(detail.future);
    await c.pump();
    final second = c.read(detail.future);
    expect(repo.details, 1);
    repo.detail.complete(SeriesDetailData(drama: mockDramas.first));
    final result = await first;
    expect(await second, same(result));
    await c.pump();
    expect(c.read(detail).value, same(result));
  });

  test('推荐首页和翻页分开保活：翻页超过 8 键也不淘汰首页', () async {
    final repo = _Catalog();
    final c = ProviderContainer.test(
      overrides: [catalogRepositoryProvider.overrideWithValue(repo)],
    );
    final home = homeFeedProvider(const HomeFeedKey('推荐'));
    final first = await c.read(home.future);
    for (int i = 0; i < 9; i++) {
      await c.read(homeFeedProvider(HomeFeedKey('推荐', '$i')).future);
    }
    await c.pump();
    expect(c.read(homeFeedProvider(const HomeFeedKey('推荐', '0')).exists), isFalse);
    expect(await c.read(home.future), same(first));
    expect(repo.feeds, 10);
  });

  test('翻页降级不入复用窗口，同一游标可立即重新请求并保留成功结果', () async {
    final repo = _RecoveringFeed();
    final c = ProviderContainer.test(
      overrides: [catalogRepositoryProvider.overrideWithValue(repo)],
    );
    final page = homeFeedProvider(const HomeFeedKey('推荐', 'next'));
    expect((await c.read(page.future)).isFallback, isTrue);
    await c.pump();
    expect(c.read(page.exists), isFalse);
    final recovered = await c.read(page.future);
    expect(recovered.isFallback, isFalse);
    await c.pump();
    expect(await c.read(page.future), same(recovered));
    expect(repo.calls, 2);
  });
}
