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

  testWidgets('报错前底层停播归零，备用流恢复最近位置；再报错尊重回拖', (tester) async {
    final repo = _RecoveryRepository(backup: 'https://cdn.example/backup.mp4');
    final player = await pumpStream(tester, repo);
    const first = Duration(seconds: 45);
    player.tickPosition(first);
    await tester.pump();
    await player.stop();
    await tester.pump();
    player.fail();
    await settleOpen(tester);
    expect(player.opens.last, 'open:${repo.backup}');
    expect(player.state.position, first);
    expect(player.state.playing, isTrue);

    const back = Duration(seconds: 17);
    player.tickPosition(back);
    await tester.pump();
    player.fail();
    await settleOpen(tester);
    expect(player.opens, hasLength(3));
    expect(player.calls.where((c) => c.startsWith('seek:')), [
      'seek:$first',
      'seek:$back',
    ]);
    expect(player.state.position, back);
    expect(player.state.playing, isTrue);
  });

  testWidgets('用户主动暂停后出错，重开不抢播且仍停在原位置', (tester) async {
    final previous = portraitControlsModeNotifier.value;
    addTearDown(() => portraitControlsModeNotifier.value = previous);
    portraitControlsModeNotifier.value = PortraitControlsMode.pauseWithControls;
    final player = await pumpStream(tester, _RecoveryRepository());
    const position = Duration(seconds: 32);
    player.tickPosition(position);
    await tester.pump();
    await tester.tapAt(const Offset(200, 260));
    await tester.pump(const Duration(milliseconds: 420));
    expect(player.state.playing, isFalse);
    player.fail();
    await settleOpen(tester);
    expect(player.opens, hasLength(2));
    expect(player.state.position, position);
    expect(player.state.playing, isFalse);
  });
}
