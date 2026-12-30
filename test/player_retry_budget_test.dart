import 'package:apexduanju/app_state/playback_prefs.dart';
import 'package:apexduanju/data/mock_data.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/models/playback.dart';
import 'package:apexduanju/player/player_environment.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/player_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_clock.dart';
import 'support/fake_platform_player.dart';

class _StreamErrorPlayer extends FakePlatformPlayer {
  void fail() => errorController.add('network error ${opens.length}');

  List<String> get opens =>
      calls.where((call) => call.startsWith('open:')).toList();
}

class _RecoveryRepository extends MockPlaybackRepository {
  _RecoveryRepository({this.backup = ''});

  static const String primary = 'https://cdn.example/main.mp4';
  final String backup;
  final List<String> invalidated = <String>[];

  @override
  Future<PlaybackBundle> resolve(String episodeId) async => PlaybackBundle(
    episodeId: episodeId,
    streams: <StreamInfo>[
      StreamInfo(definition: '720p', url: primary, backupUrl: backup),
    ],
  );

  @override
  void invalidate(String episodeId) => invalidated.add(episodeId);
}

void main() {
  late FakeClock clock;

  setUp(() {
    clock = FakeClock();
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Future<void> settleOpen(WidgetTester tester) async {
    // 分集 300ms + endOfFrame + 350ms；分步走完，避免跨过控制栏的隐藏时间。
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  Future<_StreamErrorPlayer> pumpStream(
    WidgetTester tester,
    _RecoveryRepository repo,
  ) async {
    const size = Size(400, 800);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final player = _StreamErrorPlayer();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(repo),
          rankRepositoryProvider.overrideWithValue(MockRankRepository()),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          home: PlayerScreen(
            drama: mockHero,
            environment: PlayerEnvironment(
              now: clock.now,
              platformPlayerFactory: () => player,
            ),
          ),
        ),
      ),
    );
    await settleOpen(tester);
    expect(player.opens, <String>['open:${_RecoveryRepository.primary}']);
    return player;
  }

  testWidgets('在线流已停止播放且未缓冲时，同轮连续 error 只恢复一次', (tester) async {
    final repo = _RecoveryRepository();
    final player = await pumpStream(tester, repo);
    await player.pause();
    expect(player.state.playing, isFalse);
    expect(player.state.buffering, isFalse);
    player.fail();
    player.fail();
    await settleOpen(tester);
    expect(repo.invalidated, hasLength(1));
    expect(player.opens, hasLength(2));
  });

  for (final backup in <String>['https://cdn.example/backup.mp4', '']) {
    testWidgets('${backup.isEmpty ? '无' : '有'}备用地址时持续报错有界，手动重试重置额度', (
      WidgetTester tester,
    ) async {
      const mainOpen = 'open:${_RecoveryRepository.primary}';
      final repo = _RecoveryRepository(backup: backup);
      final player = await pumpStream(tester, repo);
      final expected = <String>[mainOpen];
      if (backup.isNotEmpty) {
        player.fail();
        await settleOpen(tester);
        expected.add('open:$backup');
        expect(player.opens, expected);
        expect(repo.invalidated, isEmpty);
      }
      player.fail();
      await settleOpen(tester);
      expected.add(mainOpen);
      expect(player.opens, expected);
      expect(repo.invalidated, <String>['${mockHero.id}-ep1']);

      player.fail();
      await settleOpen(tester);
      expect(find.text('播放失败，请稍后重试'), findsOneWidget);
      expect(player.opens, expected);
      expect(repo.invalidated, hasLength(1));

      expect(find.text('重试').hitTestable(), findsOneWidget);
      await tester.tap(find.text('重试'));
      await settleOpen(tester);
      expect(find.text('播放失败，请稍后重试'), findsNothing);
      player.fail();
      await settleOpen(tester);
      expect(player.opens, <String>[
        ...expected,
        mainOpen,
        if (backup.isEmpty) mainOpen else 'open:$backup',
      ]);
      expect(repo.invalidated, hasLength(backup.isEmpty ? 2 : 1));
    });
  }

  testWidgets('上一集用过重解析后，连播的新集仍有独立的重解析额度', (tester) async {
    final bool previous = autoPlayNotifier.value;
    addTearDown(() => autoPlayNotifier.value = previous);
    autoPlayNotifier.value = true;
    final repo = _RecoveryRepository();
    final player = await pumpStream(tester, repo);
    player.fail();
    await settleOpen(tester);
    expect(repo.invalidated, <String>['${mockHero.id}-ep1']);
    player.emitEpisodeEnd();
    await settleOpen(tester);
    expect(player.opens, hasLength(3));
    player.fail();
    await settleOpen(tester);
    expect(repo.invalidated, <String>['${mockHero.id}-ep1', '${mockHero.id}-ep2']);
    expect(player.opens, hasLength(4));
  });
}
