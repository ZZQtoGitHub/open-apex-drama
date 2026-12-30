import 'dart:async';

import 'package:apexduanju/data/mock_data.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/player/player_environment.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/player_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_platform_player.dart';

/// 模拟原生播放器：释放时会取消仍在等待回执的命令。
class _ExitPlayer extends FakePlatformPlayer {
  _ExitPlayer({this.failDispose = false});

  final bool failDispose;
  Completer<void>? _pending;

  @override
  Future<void> stop() {
    calls.add('stop');
    _pending = Completer<void>();
    return _pending!.future;
  }

  @override
  Future<void> dispose() async {
    _pending?.completeError(StateError('pending stop canceled'));
    await super.dispose();
    if (failDispose) throw StateError('late dispose error');
  }
}

void main() {
  Future<void> playAndExit(WidgetTester tester, _ExitPlayer player) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(MockPlaybackRepository()),
          rankRepositoryProvider.overrideWithValue(MockRankRepository()),
        ],
        child: MaterialApp(theme: AppTheme.light, home: const Text('列表')),
      ),
    );
    final result = openPlayer(
      tester.element(find.text('列表')),
      mockHero,
      environment: PlayerEnvironment(platformPlayerFactory: () => player),
    );
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(player.state.playing, isTrue);
    player.tickPosition(const Duration(seconds: 31));
    await tester.pump();
    player.calls.clear();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(PlayerScreen), findsNothing);
    expect(await result, isFalse);
    expect(player.calls.where((call) => call == 'dispose'), hasLength(1));
    expect(player.calls, isNot(contains('stop')));
  }

  testWidgets('播放中返回不再发出会被释放流程取消的停播命令', (tester) async {
    await playAndExit(tester, _ExitPlayer());
  });

  testWidgets('播放器异步释放失败不影响返回列表', (tester) async {
    await playAndExit(tester, _ExitPlayer(failDispose: true));
  });
}
