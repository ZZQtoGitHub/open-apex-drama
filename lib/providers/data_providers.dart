import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/local/watch_store.dart';
import '../data/mappers.dart' show kDiscoverChannels;
import '../data/repository/mock_repositories.dart';
import '../data/repository/repositories.dart';
import '../data/repository/sdk_repositories.dart';
import '../data/remote/openhongguo_service.dart';
import '../models/catalog.dart';
import '../models/drama.dart';
import '../models/playback.dart';
import '../models/series_detail.dart';
import '../services/net_diagnostics.dart';
import 'watch_providers.dart';

/// 数据源模式：SDK 直连 / mock 演示。
enum DataMode { sdk, mock }

class DataModeNotifier extends Notifier<DataMode> {
  DataModeNotifier({this.initialMode = DataMode.sdk, this.sdkAvailable = true});

  final DataMode initialMode;
  final bool sdkAvailable;

  @override
  DataMode build() => sdkAvailable ? initialMode : DataMode.mock;

  void set(DataMode mode) {
    if (mode == DataMode.sdk && !sdkAvailable) return;
    state = mode;
  }

  void toggle() => set(state == DataMode.sdk ? DataMode.mock : DataMode.sdk);
}

final NotifierProvider<DataModeNotifier, DataMode> dataModeProvider =
    NotifierProvider<DataModeNotifier, DataMode>(DataModeNotifier.new);

final Provider<CatalogRepository> catalogRepositoryProvider =
    Provider<CatalogRepository>((Ref ref) {
  switch (ref.watch(dataModeProvider)) {
    case DataMode.sdk:
      return SdkCatalogRepository(
        watchedSeriesIds: () => _watchedSeriesIds(ref),
      );
    case DataMode.mock:
      return MockCatalogRepository();
  }
});

/// 观看历史里的剧 id：详情页推荐据此把看过的排到后面。
/// 数据层不直接依赖 Riverpod，这里把读取方式注入给仓库。
Set<String> _watchedSeriesIds(Ref ref) {
  final WatchStore? store = ref.read(watchStoreProvider).value;
  if (store == null) {
    return const <String>{};
  }
  return <String>{for (final WatchSnapshot item in store.history()) item.seriesId};
}

final Provider<PlaybackRepository> playbackRepositoryProvider =
    Provider<PlaybackRepository>((Ref ref) {
  switch (ref.watch(dataModeProvider)) {
    case DataMode.sdk:
      return SdkPlaybackRepository();
    case DataMode.mock:
      return MockPlaybackRepository();
  }
});

final Provider<RankRepository> rankRepositoryProvider =
    Provider<RankRepository>((Ref ref) {
  switch (ref.watch(dataModeProvider)) {
    case DataMode.sdk:
      return SdkRankRepository();
    case DataMode.mock:
      return MockRankRepository();
  }
});

/// 限制 family 无人监听时额外保留的状态；详情、分集与 SDK 缓存同量级。
/// 关闭 link 不会刷新仍有监听的页面，也不会主动发出请求。
enum _Window {
  suggest(16, Duration(seconds: 30)),
  search(8, Duration(minutes: 5)),
  rank(16, Duration(minutes: 5)),
  detail(40, Duration(minutes: 10)),
  episodes(20, Duration(minutes: 10)),
  feedPage(8, Duration(minutes: 5));

  const _Window(this.limit, this.ttl);
  final int limit;
  final Duration ttl;
}

// 按 ProviderContainer 隔离，FIFO 只存释放回调，不另存一份结果。
final _windows = Provider.family<Set<VoidCallback>, _Window>(
  (Ref ref, _Window window) => <VoidCallback>{},
);

void _retain(Ref ref, _Window window) {
  final Set<VoidCallback> entries = ref.read(_windows(window));
  final link = ref.keepAlive();
  late final Timer timer;
  void release() {
    timer.cancel();
    entries.remove(release);
    link.close();
  }

  timer = Timer(window.ttl, release);
  entries.add(release);
  ref.onDispose(() {
    timer.cancel();
    entries.remove(release);
  });
  if (entries.length > window.limit) {
    final VoidCallback oldest = entries.first;
    oldest.call();
  }
}

/// 单次 read(...future) 也要等请求结束；仅成功的结果进入复用窗口。
Future<T> _request<T>(
  Ref ref,
  _Window window,
  Future<T> pending, {
  bool Function(T)? keepIf,
}) async {
  final inFlight = ref.keepAlive();
  try {
    final T value = await pending;
    if (ref.mounted && (keepIf == null || keepIf(value))) {
      _retain(ref, window);
    }
    return value;
  } finally {
    if (ref.mounted) inFlight.close();
  }
}

/// 记录按两个字段的值比较；重复切回同一榜时能命中原来的 family 实例。
typedef RankPageKey = ({String contentId, String boardId});

/// 榜单页（按 contentId/boardId 缓存不同 Tab）。
final rankPageProvider = FutureProvider.autoDispose.family<RankPage, RankPageKey>(
  (Ref ref, RankPageKey ids) {
    return _request(
      ref,
      _Window.rank,
      ref.watch(rankRepositoryProvider).rankPage(
        contentId: ids.contentId,
        boardId: ids.boardId,
      ),
      // 回退到别的榜不应污染目标键；离开后再点仍可重试。
      keepIf: (RankPage page) =>
          (ids.contentId.isEmpty || page.contentId == ids.contentId) &&
          (ids.boardId.isEmpty || page.boardId == ids.boardId),
    );
  },
);

/// 搜索首页（热搜 + 猜你想搜）。
final searchHomeProvider = FutureProvider<SearchHome>((Ref ref) {
  return ref.watch(catalogRepositoryProvider).searchHome();
});

/// 搜索联想词（输入变化时 debounce 后调用）。
final suggestProvider = FutureProvider.autoDispose.family<List<String>, String>((
  Ref ref,
  String prefix,
) {
  return _request(
    ref,
    _Window.suggest,
    ref.watch(catalogRepositoryProvider).suggest(prefix),
  );
});

/// 搜索首屏。每次构建独立发出预览和最终页，旧词或旧数据源不能覆盖新结果。
final searchResultProvider =
    StreamProvider.autoDispose.family<SearchPage, String>((Ref ref, String query) {
  final CatalogRepository repo = ref.watch(catalogRepositoryProvider);
  if (repo is! SdkCatalogRepository) {
    return _request(ref, _Window.search, repo.searchPage(query)).asStream();
  }
  final pages = StreamController<SearchPage>();
  final Future<SearchPage> result = _request(
    ref,
    _Window.search,
    repo.searchPage(query, onPreview: pages.add),
  );
  unawaited(
    result
        .then<void>(pages.add, onError: pages.addError)
        .whenComplete(pages.close),
  );
  return pages.stream.distinct();
});

/// Riverpod 3 默认对失败的 provider 指数退避自动重试。目录类接口已有手动
/// 重试与降级路径，自动重试只会把错误态拖成长时间骨架屏、反复打上游
/// （issue #111 的「38 分钟 30 多条请求」），这里显式关掉。
Duration? _noAutoRetry(int retryCount, Object error) => null;

/// 分类筛选面板。[scene] 为体裁 scene（空 / `short_play` / `comic_series`
/// / `ai_series`）：各 scene 的选项 id 互不通用，按 scene 分别缓存。
final filterPanelProvider =
    FutureProvider.family<List<FilterGroupData>, String>(
  (Ref ref, String scene) {
    return ref.watch(catalogRepositoryProvider).filterPanel(genre: scene);
  },
  retry: _noAutoRetry,
);

/// 把筛选缓存键还原成 selections：`key=v1,v2;key2=v3`（键与值均按字典序
/// 排列，由 CategoryScreen._selectionsKey 生成），加载更多时复用同一解析。
Map<String, List<String>> filterSelectionsFromKey(String selectionsKey) {
  final Map<String, List<String>> selections = <String, List<String>>{};
  for (final String pair in selectionsKey.split(';')) {
    if (pair.isEmpty) {
      continue;
    }
    final int split = pair.indexOf('=');
    if (split <= 0) {
      continue;
    }
    selections[pair.substring(0, split)] = pair.substring(split + 1).split(',');
  }
  return selections;
}

/// 分类筛选结果（ selections 的 key 按字典序拼接作为缓存键 ）：只含第一页，
/// 下一页由 CategoryScreen 持 cursor 追加加载。
final filterResultProvider = FutureProvider.family<DramaPage, String>(
  (Ref ref, String selectionsKey) {
    return ref
        .watch(catalogRepositoryProvider)
        .filter(selections: filterSelectionsFromKey(selectionsKey));
  },
  retry: _noAutoRetry,
);

/// 分集失败时的重试：只给两次机会就交回调用方。
///
/// 详情页没有单独的分集错误位，失败只会表现为「刚要播放」；而播放前会
/// 等这个 provider 落地（见 `DramaDetailScreen` 的播放入口），默认的
/// 长退避重试会让按钮一直停在「正在准备播放…」。两次足够应付抖动，
/// 真失败则尽快把错误交给用户手动重试。
Duration? _shortEpisodeRetry(int retryCount, Object error) =>
    retryCount < 2 ? const Duration(milliseconds: 600) : null;

/// 某部短剧的分集列表（mock id 由 mock 仓库处理，真实 id 走 SDK）。
final episodesProvider = FutureProvider.autoDispose.family<List<EpisodeInfo>, String>(
  (Ref ref, String seriesId) => _request(
    ref,
    _Window.episodes,
    ref.watch(playbackRepositoryProvider).episodes(seriesId),
    keepIf: (List<EpisodeInfo> items) => items.isNotEmpty,
  ),
  retry: _shortEpisodeRetry,
);

/// 详情页聚合（完整数据 + 多季 + 相关推荐）。
final seriesDetailProvider = FutureProvider.autoDispose.family<SeriesDetailData, String>(
  (Ref ref, String seriesId) => _request(
    ref,
    _Window.detail,
    ref.watch(catalogRepositoryProvider).seriesDetail(seriesId),
  ),
);

/// 上新日历（date 为 YYYYMMDD，空取今日）。
final newReleasesProvider = FutureProvider.family<List<Drama>, String>(
  (Ref ref, String date) {
    return ref
        .watch(catalogRepositoryProvider)
        .newReleases(date: date.isEmpty ? null : date);
  },
);

/// 首页推荐流的缓存键：频道 + 分页游标。
///
/// 「换一换」改变游标即可让 [homeFeedProvider] 重新取下一页；family 需要
/// 值相等语义，因此用不可变类而不是拼接字符串。
@immutable
class HomeFeedKey {
  const HomeFeedKey(this.channelLabel, [this.cursor = '']);

  final String channelLabel;

  /// 空串表示第一页。
  final String cursor;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HomeFeedKey &&
          other.channelLabel == channelLabel &&
          other.cursor == cursor;

  @override
  int get hashCode => Object.hash(channelLabel, cursor);

  @override
  String toString() => 'HomeFeedKey($channelLabel, "$cursor")';
}

/// 首页频道数据；SDK 失败或频道未接入时降级 mock 并标记。
@immutable
class HomeFeed {
  const HomeFeed({
    required this.items,
    this.cursor = '',
    this.hasMore = false,
    this.isFallback = false,
    this.fallbackReason = '',
  });

  final List<Drama> items;

  /// 下一页游标；空串表示没有下一页（真实数据或降级数据都一样）。
  final String cursor;
  final bool hasMore;
  final bool isFallback;
  final String fallbackReason;
}

final homeFeedProvider = FutureProvider.autoDispose.family<HomeFeed, HomeFeedKey>(
  (Ref ref, HomeFeedKey key) {
    final CatalogRepository repo = ref.watch(catalogRepositoryProvider);
    // 四个固定频道的首页保活；「推荐」还与刷剧页共享，不能切 Tab 就重载。
    if (key.cursor.isEmpty && kDiscoverChannels.containsKey(key.channelLabel)) {
      ref.keepAlive();
      return _loadFeed(repo, key);
    }
    return _request(
      ref,
      _Window.feedPage,
      _loadFeed(repo, key),
      // 刷剧页拒收降级翻页；不能让下次同游标重试继续命中演示页。
      keepIf: (HomeFeed feed) => !feed.isFallback,
    );
  },
);

Future<HomeFeed> _loadFeed(CatalogRepository repo, HomeFeedKey key) async {
  if (repo is MockCatalogRepository) {
    return _toFeed(
      await repo.discoverFeed(key.channelLabel, cursor: key.cursor),
    );
  }
  try {
    final DramaPage page = await repo.discoverFeed(
      key.channelLabel,
      cursor: key.cursor,
    );
    if (page.items.isNotEmpty) {
      return _toFeed(page);
    }
    // 服务端应答正常但列表为空也可能与门禁有关，一并留痕。
    return await _fallback(
      key.channelLabel,
      '该频道暂时没有内容',
      kind: NetErrorKind.empty,
    );
  } on ApiException catch (error) {
    return await _fallback(
      key.channelLabel,
      error.userMessage,
      kind: netErrorKindFromApiCode(error.code),
    );
  } on UnsupportedError {
    // 频道未接入是配置问题而非网络错误，不进日志。
    return await _fallback(key.channelLabel, '该频道暂未接入真实数据');
  }
}

HomeFeed _toFeed(DramaPage page) => HomeFeed(
  items: page.items,
  cursor: page.cursor,
  hasMore: page.hasMore,
);

/// 降级到演示数据。只给第一页且标记无下一页：游标属于真实数据源，
/// 拿它去请求演示数据没有意义；此时「换一换」退回本地轮转。
/// kind 非空时同步记进诊断日志（issue #89：此前 feed 失败完全无痕）。
Future<HomeFeed> _fallback(
  String channelLabel,
  String reason, {
  NetErrorKind? kind,
}) async {
  if (kind != null) {
    recordFeedFallback(kind: kind);
  }
  final DramaPage page = await MockCatalogRepository().discoverFeed(
    channelLabel,
  );
  return HomeFeed(
    items: page.items,
    isFallback: true,
    fallbackReason: reason,
  );
}
