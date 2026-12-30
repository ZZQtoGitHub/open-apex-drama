import 'package:apexduanju/data/local/watch_store.dart';
import 'package:apexduanju/data/mock_data.dart';
import 'package:apexduanju/models/playback.dart';
import 'package:apexduanju/models/series_detail.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/providers/watch_providers.dart';
import 'package:apexduanju/screens/drama_detail_screen.dart';
import 'package:apexduanju/screens/following_screen.dart';
import 'package:apexduanju/screens/profile_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:apexduanju/widgets/ambient_glow.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

WatchSnapshot _entry(int i) => WatchSnapshot(
  seriesId: 'show-$i',
  title: '记录-$i',
  category: '古装',
  kind: '短剧',
  episodes: 80,
  coverColorsSeed: 'seed$i',
  lastWatchAt: 100 - i,
  progressSeconds: 1,
  durationSeconds: 180,
);

Future<ProviderContainer> _open(
  WidgetTester tester,
  Widget screen, {
  int count = 0,
  double width = 390,
  SeriesDetailData? detail,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 844);
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({
    WatchStore.historyKey: WatchStore.encodeEntries(
      List.generate(count, _entry),
    ),
  });
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        if (detail != null) ...[
          seriesDetailProvider(mockHero.id).overrideWith((_) async => detail),
          for (final season in detail.seasons)
            episodesProvider(season.seriesId).overrideWith(
              (_) async => List.generate(
                season.episodeCount,
                (i) => EpisodeInfo(
                  id: '${season.seriesId}-$i',
                  seriesId: season.seriesId,
                  number: i + 1,
                  title: '分集',
                  playable: true,
                ),
              ),
            ),
        ],
      ],
      child: MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(body: screen),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(
    tester.element(find.byWidget(screen)),
    listen: false,
  );
}

void main() {
  for (final tab in [FollowingTab.continueWatching, FollowingTab.history]) {
    testWidgets('${tab.name}：100 条记录仅更新变更卡，换序后操作仍指向正确记录', (tester) async {
      final container = await _open(
        tester,
        FollowingScreen(selectedTab: tab, onTabChanged: (_) {}),
        count: 100,
      );
      final history = container.read(historyProvider.notifier);
      final list = tester.widget<ListView>(find.byType(ListView));
      expect(list.childrenDelegate, isA<SliverChildBuilderDelegate>());
      expect(find.text('记录-99'), findsNothing);
      final neighbor = tester.widget(find.text('记录-1'));
      for (int n = 1; n <= 24; n++) {
        await history.upsertWatchProgress(
          _entry(0).copyWith(progressSeconds: n * 5, lastWatchAt: 100 + n),
        );
        await tester.pumpAndSettle();
        expect(tester.widget(find.byType(ListView)), same(list));
        expect(tester.widget(find.text('记录-1')), same(neighbor));
        expect(
          tester
              .widget<LinearProgressIndicator>(
                find.byType(LinearProgressIndicator).first,
              )
              .value,
          n * 5 / 180,
        );
      }
      expect(find.textContaining('67%'), findsOneWidget);
      await history.upsertWatchProgress(_entry(99).copyWith(lastWatchAt: 200));
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text('记录-99')).dy,
        lessThan(tester.getTopLeft(find.text('记录-0')).dy),
      );
      if (tab == FollowingTab.history) {
        await tester.tap(find.byTooltip('删除记录').first);
        await tester.pumpAndSettle();
        expect(find.text('共 99 条观看记录'), findsOneWidget);
        expect(
          container.read(historyProvider).requireValue.first.seriesId,
          'show-0',
        );
        await tester.tap(find.text('清空'));
      } else {
        await history.upsertWatchProgress(
          _entry(99).copyWith(lastWatchAt: 201, progressSeconds: 180),
        );
        await tester.pumpAndSettle();
        expect(
          container.read(historyProvider).requireValue.first.isFinished,
          isTrue,
        );
        expect(find.text('记录-99'), findsNothing);
        expect(find.text('记录-0'), findsOneWidget);
        await history.clearHistory();
      }
      await tester.pumpAndSettle();
      expect(
        find.text(tab == FollowingTab.history ? '还没有观看记录' : '还没有正在追的剧'),
        findsOneWidget,
      );
    });
  }

  testWidgets('继续观看：跨列重排、末行补空和收藏区互不占位', (tester) async {
    FollowingTab? opened;
    final container = await _open(
      tester,
      FollowingScreen(
        selectedTab: FollowingTab.continueWatching,
        onTabChanged: (tab) => opened = tab,
      ),
      count: 4,
      width: 1200,
    );
    Offset pos(int i) => tester.getTopLeft(find.text('记录-$i'));
    expect(pos(2).dy, pos(0).dy);
    expect(pos(2).dx, greaterThan(pos(1).dx));
    expect(pos(3).dx, pos(0).dx);
    expect(pos(3).dy, greaterThan(pos(0).dy));
    tester.view.physicalSize = const Size(800, 844);
    await tester.pumpAndSettle();
    expect(pos(2).dy, greaterThan(pos(0).dy));
    expect(pos(2).dx, pos(0).dx);
    expect(pos(3).dx, pos(1).dx);
    await container.read(historyProvider.notifier).removeHistory('show-1');
    await container.read(favoritesProvider.notifier).toggleFavorite(_entry(7));
    await tester.pumpAndSettle();
    expect(pos(2).dy, pos(0).dy);
    expect(pos(3).dx, pos(0).dx);
    await tester.ensureVisible(find.text('查看更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('查看更多'));
    expect(opened, FollowingTab.favorites);
  });

  testWidgets('我的：秒数不替换页面，播完、收藏和清空都会刷新统计', (tester) async {
    final container = await _open(
      tester,
      ProfileScreen(onOpenFollowing: (_) {}, onOpenCategory: () {}),
      count: 2,
    );
    final history = container.read(historyProvider.notifier);
    final page = tester.widget(find.byType(AmbientGlow));
    expect(find.text('2'), findsNWidgets(2));
    await history.upsertWatchProgress(_entry(0).copyWith(progressSeconds: 50));
    await tester.pumpAndSettle();
    expect(tester.widget(find.byType(AmbientGlow)), same(page));
    await history.upsertWatchProgress(_entry(0).copyWith(progressSeconds: 180));
    await tester.pumpAndSettle();
    expect(find.text('2'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
    await container.read(favoritesProvider.notifier).toggleFavorite(_entry(5));
    await tester.pumpAndSettle();
    expect(find.text('1'), findsNWidgets(2));
    await history.clearHistory();
    await tester.pumpAndSettle();
    expect(find.text('0'), findsNWidgets(2));
    expect(find.text('1'), findsOneWidget);
  });

  testWidgets('详情：跟随最近的季与集，手动选季后忽略其他季的进度', (tester) async {
    final detail = SeriesDetailData(
      drama: mockHero,
      isMultiSeason: true,
      seasons: const [
        SeasonInfo(seriesId: 'show-0', title: '第一季', index: 1, episodeCount: 3),
        SeasonInfo(seriesId: 'show-1', title: '第二季', index: 2, episodeCount: 6),
      ],
    );
    final container = await _open(
      tester,
      DramaDetailScreen(drama: mockHero),
      detail: detail,
    );
    final history = container.read(historyProvider.notifier);
    void selected(int n) => expect(
      tester.widget<Text>(find.text('$n')).style?.fontWeight,
      FontWeight.w700,
    );
    Future<void> watch(int season, int episode, int time) async {
      await history.upsertWatchProgress(
        _entry(season).copyWith(
          lastEpisodeNumber: episode,
          progressSeconds: time,
          lastWatchAt: 100 + time,
        ),
      );
      await tester.pumpAndSettle();
    }

    selected(1);
    await watch(1, 4, 1);
    selected(4);
    final first = tester.widget(find.text('第二季'));
    await watch(1, 4, 6);
    await watch(7, 1, 7);
    expect(tester.widget(find.text('第二季')), same(first));
    await watch(1, 5, 8);
    selected(5);
    await tester.tap(find.text('第一季'));
    await tester.pumpAndSettle();
    await watch(1, 6, 9);
    expect(find.text('6'), findsNothing);
    await watch(0, 3, 10);
    selected(3);
    await history.clearHistory();
    await tester.pumpAndSettle();
    selected(1);
  });
}
