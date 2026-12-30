import 'dart:async';

import 'package:apexduanju/data/remote/openhongguo_service.dart';
import 'package:apexduanju/data/repository/sdk_repositories.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openhongguo/openhongguo.dart';

class _Client implements OpenhongguoClient {
  int pools = 0;
  final page = Completer<void>();

  @override
  Future<Series> getSeries(String seriesId) async => Series(id: seriesId);

  @override
  Future<Album> seasons(String seriesId) async => Album();

  @override
  Future<Recommend> seriesRecommend(String seriesId) async => const Recommend();

  @override
  Future<PagedResult<SeriesSummary>> discover([
    DiscoverOptions options = const DiscoverOptions(),
  ]) async {
    pools++;
    await page.future;
    return PagedResult<SeriesSummary>(items: [], cursor: '', hasMore: false);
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

void main() {
  test('两个不同剧同时打开只启动一条同类型推荐池翻页链', () async {
    final client = _Client();
    final repo = SdkCatalogRepository(service: _Service(client));
    final a = repo.seriesDetail('a');
    final b = repo.seriesDetail('b');
    await Future<void>.delayed(Duration.zero);
    expect(client.pools, 1);
    client.page.complete();
    expect((await a).drama.id, 'a');
    expect((await b).drama.id, 'b');
    expect(client.pools, 1);

    // 空结果不会缓存；请求结束后，下一部剧应能重新加载推荐。
    await repo.seriesDetail('c');
    expect(client.pools, 2);
  });
}
