import 'dart:async';

import 'package:apexduanju/data/remote/openhongguo_service.dart';
import 'package:apexduanju/data/repository/repositories.dart';
import 'package:apexduanju/data/repository/sdk_repositories.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openhongguo/openhongguo.dart';

class _Client implements OpenhongguoClient {
  int probes = 0;
  int pools = 0;
  int resolutions = 0;
  final album = Completer<Album>();
  final ids = <String>[];

  @override
  Future<PagedResult<SeriesSummary>> search(
    String query, [
    SearchOptions options = const SearchOptions(),
  ]) async => PagedResult<SeriesSummary>(
    items: [
      for (final id in ['a', 'b', 'b'])
        SeriesSummary(id: id, title: '多季剧', episodeCount: 10),
    ],
    cursor: 'next',
    hasMore: true,
  );

  @override
  Future<List<SeriesDetail>> getSeriesBatch(List<String> seriesIds) async {
    ids.addAll(seriesIds);
    return [
      for (final id in seriesIds)
        SeriesDetail(
          series: Series(id: id, isMultiSeason: true, relatedAlbumId: 'album'),
        ),
    ];
  }

  @override
  Future<Album> seasons(String seriesId) {
    probes++;
    return album.future;
  }

  @override
  Future<Series> getSeries(String seriesId) async => Series(id: seriesId);

  @override
  Future<Recommend> seriesRecommend(String seriesId) async => const Recommend();

  @override
  Future<PagedResult<SeriesSummary>> discover([
    DiscoverOptions options = const DiscoverOptions(),
  ]) async {
    pools++;
    await album.future;
    return PagedResult<SeriesSummary>(items: [], cursor: '', hasMore: false);
  }

  @override
  Future<PlaybackResult> resolvePlayback(String episodeId, {String channel = ''}) async {
    resolutions++;
    return PlaybackResult(
      playback: Playback(
        episodeId: episodeId,
        streams: [
          VideoStream(
            definition: '720p',
            url: 'https://example.invalid/$resolutions',
            height: 720,
            codec: resolutions <= 2 ? 'bytevc2' : 'h264',
          ),
        ],
      ),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Service implements OpenhongguoService {
  _Service(this.stub);
  final _Client stub;

  @override
  Future<OpenhongguoClient> client() async => stub;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Rotation implements DeviceRotation {
  _Rotation(this.client);
  final _Client client;
  final started = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<T?> rotate<T>(Future<T?> Function(OpenhongguoClient) verify) async {
    started.complete();
    await resume.future;
    return verify(client);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

void main() {
  test('首屏先显示多季标记，再补季数；分页和同合集共用在途探测', () async {
    final client = _Client();
    final repo = SdkCatalogRepository(service: _Service(client));
    final c = ProviderContainer.test(
      overrides: [catalogRepositoryProvider.overrideWithValue(repo)],
    );
    final key = searchResultProvider('多季剧');
    final enriched = Completer<SearchPage>();
    final sub = c.listen(key, (_, next) {
      final page = next.value;
      if (page != null && page.items.first.seasonCount > 0 && !enriched.isCompleted) {
        enriched.complete(page);
      }
    });
    final preview = await c.read(key.future);
    expect(preview.items.first.isMultiSeason, isTrue);
    expect(preview.items.first.seasonCount, 0);
    expect(preview.cursor, 'next');
    expect(client.ids, ['a', 'b']);
    final more = repo.searchPage('多季剧', cursor: preview.cursor);
    await Future<void>.delayed(Duration.zero);
    expect(client.ids, ['a', 'b', 'a', 'b']);
    expect(client.probes, 1);
    client.album.complete(Album(seasonCount: 4));
    final result = await enriched.future;
    expect(result.items.map((d) => d.id), ['a', 'b', 'b']);
    expect(result.items.map((d) => d.seasonCount), everyElement(4));
    expect((await more).items.first.seasonCount, 4);
    expect(preview.items.first.seasonCount, 0);
    sub.close();
  });

  test('两个不同剧同时打开只启动一条同类型推荐池翻页链', () async {
    final client = _Client();
    final repo = SdkCatalogRepository(service: _Service(client));
    final a = repo.seriesDetail('a');
    final b = repo.seriesDetail('b');
    await Future<void>.delayed(Duration.zero);
    expect(client.pools, 1);
    client.album.complete(Album());
    expect((await a).drama.id, 'a');
    expect((await b).drama.id, 'b');
  });

  test('设备轮换迟到：旧调用仍收结果，但不得覆盖 invalidate 后的新缓存', () async {
    final client = _Client();
    final rotation = _Rotation(client);
    final repo = SdkPlaybackRepository(service: _Service(client), rotation: rotation);
    final old = repo.resolveForPlayback('ep');
    await rotation.started.future;
    repo.invalidate('ep');
    final fresh = await repo.resolve('ep');
    rotation.resume.complete();
    expect((await old).streams.first.url, endsWith('/4'));
    expect(await repo.resolve('ep'), same(fresh));
    expect(client.resolutions, 4);
  });
}
