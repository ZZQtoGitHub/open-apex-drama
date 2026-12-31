import 'package:apexduanju/data/local/watch_store.dart';
import 'package:apexduanju/data/mock_data.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/player/player_environment.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/player_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show debugOnProfilePaint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_clock.dart';
import 'support/fake_platform_player.dart';

class _TimelinePlayer extends FakePlatformPlayer {
  void emitDuration(Duration duration) {
    state = state.copyWith(duration: duration);
    durationController.add(duration);
  }
}

/// issue #142：主进度条拖动不得连发 seek。
///
/// 旧实现 `onHorizontalDragUpdate` 每事件 seek 一次，快速拖动时
/// 每秒几十上百个 seek 连发，画面卡顿并可致整进程崩溃。
/// 修复后：拖动中只本地预览 Thumb，松手才提交一次 seek；单击同样一次。
void main() {
  late List<_TimelinePlayer> created;

  setUp(() {
    created = <_TimelinePlayer>[];
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.pumpAndSettle();
  }

  Future<void> pumpPlayer(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(
            MockPlaybackRepository(),
          ),
          rankRepositoryProvider.overrideWithValue(MockRankRepository()),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          home: PlayerScreen(
            drama: mockHero,
            environment: PlayerEnvironment(
              now: FakeClock().now,
              platformPlayerFactory: () {
                final player = _TimelinePlayer();
                created.add(player);
                return player;
              },
            ),
          ),
        ),
      ),
    );
    await settle(tester);
  }

  List<String> seekCalls() => created.single.calls
      .where((String call) => call.startsWith('seek:'))
      .toList();

  Finder progressBar() => find.byKey(const Key('player-progress-bar'));

  testWidgets('暂停和离开播放页强制保存节流窗口内的最新秒数', (tester) async {
    await pumpPlayer(tester);
    final player = created.single;
    player.tickPosition(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    player.tickPosition(const Duration(seconds: 13));
    await player.pause();
    await tester.pumpAndSettle();
    expect((await WatchStore.load()).history().first.progressSeconds, 13);
    await player.play();
    player.tickPosition(const Duration(seconds: 17));
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    final stored = (await WatchStore.load()).history().single;
    expect(stored.seriesId, mockHero.id);
    expect(stored.progressSeconds, 17);
    expect(stored.durationSeconds, 120);
  });

  void expectThumb(WidgetTester tester, double fraction) {
    final canvas = find.descendant(
      of: progressBar(),
      matching: find.byType(CustomPaint),
    );
    final size = tester.getSize(canvas);
    final x = (size.width * fraction).clamp(4.0, size.width);
    expect(size.height, 22);
    expect(
      canvas,
      paints
        ..circle(x: x, y: 11, radius: 4)
        ..circle(x: x, y: 11, radius: 3.5, style: PaintingStyle.stroke),
    );
  }

  testWidgets('控制栏隐藏时进度事件不重建时间行，显示时同步到最新位置', (tester) async {
    await pumpPlayer(tester);
    final player = created.single;
    await player.play();
    player.tickPosition(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    double opacity() => tester
        .widget<AnimatedOpacity>(find.byKey(const Key('player-controls')))
        .opacity;
    expect(opacity(), 0);
    final timeline = find
        .ancestor(of: progressBar(), matching: find.byType(Row))
        .first;
    final frozen = tester.widget(timeline);
    for (int i = 1; i <= 120; i++) {
      player.tickPosition(Duration(milliseconds: 1000 + i * 250));
      await tester.pump();
      await tester.pump();
      expect(tester.widget(timeline), same(frozen));
    }
    await tester.tapAt(tester.getCenter(find.byType(PlayerScreen)));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(opacity(), 1);
    expect(find.text('00:31'), findsOneWidget);
    expect(player.state.playing, isTrue);
  });

  for (final bool portrait in <bool>[true, false]) {
    testWidgets('${portrait ? '竖屏选集' : '横屏下一集'}不随进度重建，时间与百分比跟随位置和时长', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = portrait
          ? const Size(400, 800)
          : const Size(800, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final player = _TimelinePlayer();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            catalogRepositoryProvider.overrideWithValue(
              MockCatalogRepository(),
            ),
            playbackRepositoryProvider.overrideWithValue(
              MockPlaybackRepository(),
            ),
            rankRepositoryProvider.overrideWithValue(MockRankRepository()),
          ],
          child: MaterialApp(
            theme: AppTheme.light,
            home: PlayerScreen(
              drama: mockHero,
              environment: PlayerEnvironment(
                now: FakeClock().now,
                platformPlayerFactory: () => player,
              ),
            ),
          ),
        ),
      );
      await settle(tester);
      // 先结算第一次正进度触发的历史写入，后面只观察同一节流窗口内的 UI 刷新。
      player.tickPosition(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      // 只比对非 const 的 Widget 配置，不能拿 Element/State 做证据：
      // 即便整个底栏都在重建，Flutter 仍可能沿用同一个 Element/State。
      final Finder control = portrait
          ? find.textContaining('第 1 集 · 共 ')
          : find.byIcon(Icons.skip_next_rounded);
      final Widget original = tester.widget(control);
      Finder progressLabel(String label) => find.ancestor(
        of: progressBar(),
        matching: find.byWidgetPredicate(
          (Widget w) => w is Semantics && w.properties.label == label,
        ),
      );

      // 先交付异步流事件，再渲染监听器标脏的帧；不推进自动隐藏计时。
      Future<void> flushStream() async {
        await tester.pump();
        await tester.pump();
      }

      player.emitDuration(const Duration(minutes: 2));
      await flushStream();
      expect(tester.widget(control), same(original));
      final Text total = tester.widget<Text>(find.text('02:00'));
      player.tickPosition(const Duration(seconds: 30));
      await flushStream();
      expect(find.text('00:30'), findsOneWidget);
      expect(progressLabel('播放进度 25%'), findsOneWidget);
      expect(tester.widget(find.text('02:00')), same(total));
      expect(tester.widget(control), same(original));

      // 同一秒内指针不能停；相同的读数不重建。跨过半个百分点时只换读屏值。
      final row = find
          .ancestor(of: progressBar(), matching: find.byType(Row))
          .first;
      final timeline = tester.widget(row);
      final gesture = tester.widget(progressBar());
      final time = tester.widget(find.text('00:30'));
      final percent = tester.widget(progressLabel('播放进度 25%'));
      final rowObject = tester.renderObject(row);
      final barObject = tester.renderObject(
        find.descendant(of: progressBar(), matching: find.byType(CustomPaint)),
      );
      // 观察真实帧中的 paintChild，而非仅调用 painter 检查绘制参数。
      final previous = debugOnProfilePaint;
      var rowPaints = 0;
      var barPaints = 0;
      const ticks = [30001, 30250, 30599, 30601, 30750, 30999];
      for (final ms in ticks) {
        player.tickPosition(Duration(milliseconds: ms));
        debugOnProfilePaint = (child) {
          if (identical(child, rowObject)) rowPaints++;
          if (identical(child, barObject)) barPaints++;
          previous?.call(child);
        };
        try {
          await flushStream();
        } finally {
          debugOnProfilePaint = previous;
        }
        expectThumb(tester, ms / 120000);
        expect(tester.widget(row), same(timeline));
        expect(tester.widget(progressBar()), same(gesture));
        expect(tester.widget(find.text('00:30')), same(time));
        if (ms < 30600) {
          expect(tester.widget(progressLabel('播放进度 25%')), same(percent));
        } else {
          expect(progressLabel('播放进度 26%'), findsOneWidget);
        }
      }
      expect(rowPaints, 0);
      expect(barPaints, ticks.length);
      player.tickPosition(const Duration(seconds: 30));
      await flushStream();

      player.emitDuration(const Duration(minutes: 1));
      await flushStream();
      expect(find.text('01:00'), findsOneWidget);
      expect(progressLabel('播放进度 50%'), findsOneWidget);
      expect(tester.widget(control), same(original));
      expectThumb(tester, 0.5);
      player.emitDuration(Duration.zero);
      await flushStream();
      expectThumb(tester, 0);
      expect(progressLabel('播放进度 0%'), findsOneWidget);
      player.emitDuration(const Duration(seconds: 29));
      await flushStream();
      expectThumb(tester, 1);
      expect(progressLabel('播放进度 100%'), findsOneWidget);
    });
  }

  testWidgets('系统中断已开始的拖动：撤销预览，不误跳，随后仍能点按', (tester) async {
    await pumpPlayer(tester);
    final player = created.single;
    // FakePlatformPlayer.open 只设置 state，不会像真实播放器那样发布时长事件。
    player.emitDuration(FakePlatformPlayer.episodeDuration);
    await tester.pumpAndSettle();
    expect(find.text('02:00'), findsOneWidget);
    final rect = tester.getRect(progressBar());
    final gesture = await tester.startGesture(rect.center);
    await gesture.moveBy(Offset(rect.width / 4, 0));
    await tester.pump();
    player.tickPosition(const Duration(seconds: 24));
    await tester.pumpAndSettle();
    expectThumb(tester, 0.75);
    expect(find.text('00:24'), findsOneWidget);
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(seekCalls(), isEmpty);
    expectThumb(tester, 0.2);
    await tester.tapAt(rect.center);
    await tester.pumpAndSettle();
    expect(seekCalls(), hasLength(1));
    expect(player.state.position.inSeconds, 60);
  });

  testWidgets('拖动中不发 seek，松手只发一次且落点正确', (WidgetTester tester) async {
    await pumpPlayer(tester);
    expect(progressBar(), findsOneWidget);
    final int baseline = seekCalls().length;

    final Rect rect = tester.getRect(progressBar());
    final Offset start = Offset(rect.left + rect.width * 0.2, rect.center.dy);
    final TestGesture gesture = await tester.startGesture(start);
    final int steps = 12;
    final double step = rect.width * 0.6 / steps;
    for (int i = 0; i < steps; i++) {
      await gesture.moveBy(Offset(step, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }

    // 拖动进行中：一次 seek 都不许发（旧实现此处已连发十几次）。
    expect(seekCalls().length, baseline, reason: '拖动中发了 seek，连发风暴复发');

    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final List<String> seeks = seekCalls();
    expect(seeks.length, baseline + 1, reason: '松手应恰好提交一次 seek');
    // 落点约 80% × 120 秒 = 96 秒（坐标换算允许少量误差）。
    final Duration position = created.single.state.position;
    expect(
      (position.inSeconds - 96).abs(),
      lessThanOrEqualTo(3),
      reason: '松手落点应约在 96s，实际 $position',
    );
  });

  testWidgets('单击进度条只发一次 seek 并跳播', (WidgetTester tester) async {
    await pumpPlayer(tester);
    final int baseline = seekCalls().length;

    final Rect rect = tester.getRect(progressBar());
    await tester.tapAt(Offset(rect.left + rect.width * 0.5, rect.center.dy));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(seekCalls().length, baseline + 1);
    expect(
      (created.single.state.position.inSeconds - 60).abs(),
      lessThanOrEqualTo(3),
    );
  });

  testWidgets('拖动进度条期间控制栏不自动隐藏，松手后恢复计时', (WidgetTester tester) async {
    await pumpPlayer(tester);
    await created.single.play();
    await tester.pump();

    double controlsOpacity() => tester
        .widget<AnimatedOpacity>(find.byKey(const Key('player-controls')))
        .opacity;
    expect(controlsOpacity(), 1);

    final Rect rect = tester.getRect(progressBar());
    final TestGesture gesture = await tester.startGesture(
      Offset(rect.left + rect.width * 0.2, rect.center.dy),
    );
    for (int i = 0; i < 4; i++) {
      await gesture.moveBy(Offset(rect.width * 0.1, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pump(const Duration(seconds: 3));
    expect(controlsOpacity(), 1, reason: '按住拖动进度条期间不自动隐藏控制栏');

    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(controlsOpacity(), 0, reason: '松手后恢复自动隐藏计时');
  });
}
