import 'dart:async';

import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/player/player_environment.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/watch_feed_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_platform_player.dart';

void main() {
  testWidgets('加载中的预览滑走后不能启动播放', (tester) async {
    final pending = Completer<void>();
    final old = _DelayedOpenPlayer(pending.future);
    final players = await _mountFeed(tester, old);
    expect(old.calls.any((call) => call.startsWith('open:')), isTrue);

    await tester.tapAt(const Offset(195, 320));
    await tester.pump();
    await _swipeNext(tester);
    expect(players[1].state.playing, isTrue);

    pending.complete();
    await _advance(tester);

    expect(old.calls, isNot(contains('play')));
    expect(old.disposed, isTrue);
    expect(players[1].state.playing, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切换到已预加载的下一页时先静音旧页', (tester) async {
    final mute = Completer<void>();
    final old = _DelayedMutePlayer();
    final players = await _mountFeed(tester, old);
    expect(old.state.playing, isTrue);
    expect(players, hasLength(2));
    final next = players[1];
    expect(next.state.playing, isFalse);
    old.nextMute = mute.future;

    await _swipeNext(tester);
    expect(next.state.playing, isFalse);
    expect(players, hasLength(2), reason: '旧路尚未回收，不能分配第三路');

    mute.complete();
    await _advance(tester);

    expect(old.state.playing, isFalse);
    expect(old.disposed, isTrue);
    expect(next.state.playing, isTrue);
    expect(players.where((p) => !p.disposed), hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('静音交接中退后台，已就绪的新页不抢播，回来仍能启动', (tester) async {
    final mute = Completer<void>();
    final old = _DelayedMutePlayer();
    final players = await _mountFeed(tester, old);
    old.nextMute = mute.future;
    await _swipeNext(tester);
    final next = players[1];
    final lifecycle = tester.binding.handleAppLifecycleStateChanged;
    addTearDown(() => lifecycle(AppLifecycleState.resumed));
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.hidden);
    lifecycle(AppLifecycleState.paused);
    mute.complete();
    await _advance(tester);
    expect(next.calls, isNot(contains('play')));
    expect(players, hasLength(2));
    lifecycle(AppLifecycleState.hidden);
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.resumed);
    await _advance(tester);
    expect(next.calls.where((c) => c == 'play'), hasLength(1));
    expect(players.where((p) => p.state.playing), [next]);
  });

  testWidgets('旧页回收受阻时再滑一页，过期的预热不分配也不抢播', (tester) async {
    final mute = Completer<void>();
    final old = _DelayedMutePlayer();
    final players = await _mountFeed(tester, old);
    old.nextMute = mute.future;
    await _swipeNext(tester);
    await tester.fling(find.byType(PageView), const Offset(0, -720), 1800);
    await _advance(tester);
    expect(players, hasLength(2));
    mute.complete();
    await _advance(tester);
    expect(players, hasLength(4));
    expect(players[1].calls, isNot(contains('play')));
    expect(players.take(2).every((p) => p.disposed), isTrue);
    expect(players.where((p) => p.state.playing), [players[2]]);
  });
}

Future<List<FakePlatformPlayer>> _mountFeed(
  WidgetTester tester,
  FakePlatformPlayer first,
) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final players = <FakePlatformPlayer>[];
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
        playbackRepositoryProvider.overrideWithValue(MockPlaybackRepository()),
      ],
      child: MaterialApp(
        theme: AppTheme.light,
        home: WatchFeedScreen(
          environment: PlayerEnvironment(
            platformPlayerFactory: () {
              final player = players.isEmpty ? first : FakePlatformPlayer();
              players.add(player);
              return player;
            },
          ),
        ),
      ),
    ),
  );
  await _advance(tester);
  return players;
}

Future<void> _swipeNext(WidgetTester tester) async {
  await tester.fling(find.byType(PageView), const Offset(0, -720), 1800);
  await _advance(tester);
  final page = tester.widget<PageView>(find.byType(PageView));
  expect(page.controller!.page, 1);
}

Future<void> _advance(WidgetTester tester) async {
  for (int i = 0; i < 24; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

class _DelayedOpenPlayer extends FakePlatformPlayer {
  _DelayedOpenPlayer(this.pending);

  final Future<void> pending;

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    await super.open(playable, play: play);
    await pending;
  }
}

class _DelayedMutePlayer extends FakePlatformPlayer {
  Future<void>? nextMute;

  @override
  Future<void> setVolume(double volume) async {
    if (volume == 0) {
      final pending = nextMute;
      nextMute = null;
      await pending;
    }
    await super.setVolume(volume);
  }
}
