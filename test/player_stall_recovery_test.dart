import 'dart:async';

import 'package:apexduanju/app_state/danmaku_prefs.dart';
import 'package:apexduanju/app_state/playback_prefs.dart';
import 'package:apexduanju/data/mock_data.dart';
import 'package:apexduanju/data/remote/openhongguo_service.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/data/repository/repositories.dart';
import 'package:apexduanju/models/danmaku_cue.dart';
import 'package:apexduanju/models/playback.dart';
import 'package:apexduanju/player/player_environment.dart';
import 'package:apexduanju/player/playback_health.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/player_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' show PlayerLog;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_clock.dart';
import 'support/fake_platform_player.dart';

class _StreamErrorPlayer extends FakePlatformPlayer {
  void fail() => errorController.add('network error ${opens.length}');

  List<String> get opens =>
      calls.where((call) => call.startsWith('open:')).toList();
}

class _RetiringPlayer extends _StreamErrorPlayer {
  final disposalGate = Completer<void>();
  int disposalCount = 0;

  void failDecode() {
    logController.add(PlayerLog(
      prefix: 'test',
      level: 'error',
      text: 'mediacodec failed to start',
    ));
  }

  @override
  Future<void> dispose() async {
    disposalCount++;
    await disposalGate.future;
    await super.dispose();
  }
}

class _RecoveryRepository extends MockPlaybackRepository {
  _RecoveryRepository({this.backup = '', this.pendingCues});

  static const String primary = 'https://cdn.example/main.mp4';
  final String backup;
  final Completer<List<DanmakuCue>>? pendingCues;
  final List<String> invalidated = <String>[];
  final List<String> cueRequests = <String>[];
  final cueChecks = <bool Function()>[];

  @override
  Future<PlaybackBundle> resolve(String episodeId) async => PlaybackBundle(
    episodeId: episodeId,
    streams: <StreamInfo>[
      StreamInfo(definition: '720p', url: primary, backupUrl: backup),
    ],
  );

  @override
  void invalidate(String episodeId) => invalidated.add(episodeId);

  @override
  Future<List<DanmakuCue>> danmaku(
    String seriesId, String episodeId, {bool Function()? isCurrent}
  ) {
    cueRequests.add(episodeId);
    if (isCurrent != null) cueChecks.add(isCurrent);
    return pendingCues?.future ?? super.danmaku(seriesId, episodeId);
  }
}

/// 测试专用仓库：返回一条带备用地址的流，其余接口复用 Mock 实现。
class _BackupPlaybackRepository implements PlaybackRepository {
  _BackupPlaybackRepository(this._bundle);

  final PlaybackBundle _bundle;
  final MockPlaybackRepository _base = MockPlaybackRepository();

  @override
  Future<List<EpisodeInfo>> episodes(String seriesId) =>
      _base.episodes(seriesId);

  @override
  Future<PlaybackBundle> resolve(String episodeId) async => _bundle;

  @override
  Future<PlaybackBundle> resolveForPlayback(String episodeId) =>
      resolve(episodeId);

  @override
  void invalidate(String episodeId) {}

  @override
  Future<List<DanmakuCue>> danmaku(
    String seriesId, String episodeId, {bool Function()? isCurrent}
  ) => _base.danmaku(seriesId, episodeId, isCurrent: isCurrent);
}

/// 首次解析正常，后续解析全部抛业务异常，用于模拟播放中断网 / 上游抖动。
class _FailAfterFirstResolveRepository implements PlaybackRepository {
  _FailAfterFirstResolveRepository(this._firstBundle);

  final PlaybackBundle _firstBundle;
  final MockPlaybackRepository _base = MockPlaybackRepository();
  bool _firstServed = false;

  @override
  Future<List<EpisodeInfo>> episodes(String seriesId) =>
      _base.episodes(seriesId);

  @override
  Future<PlaybackBundle> resolve(String episodeId) async {
    if (!_firstServed) {
      _firstServed = true;
      return _firstBundle;
    }
    throw const ApiException(
      code: 'ANONYMOUS_LIMITED',
      message: 'empty result',
      retryable: true,
    );
  }

  @override
  Future<PlaybackBundle> resolveForPlayback(String episodeId) =>
      resolve(episodeId);

  @override
  void invalidate(String episodeId) {}

  @override
  Future<List<DanmakuCue>> danmaku(
    String seriesId, String episodeId, {bool Function()? isCurrent}
  ) => _base.danmaku(seriesId, episodeId, isCurrent: isCurrent);
}

void main() {
  late FakeClock clock;
  late List<FakePlatformPlayer> created;

  setUp(() {
    clock = FakeClock();
    created = <FakePlatformPlayer>[];
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  PlayerEnvironment environment() => PlayerEnvironment(
    now: clock.now,
    platformPlayerFactory: () {
      final FakePlatformPlayer player = FakePlatformPlayer();
      created.add(player);
      return player;
    },
  );

  Future<void> settleOpen(WidgetTester tester) async {
    // 分集 300ms + endOfFrame + 350ms；分步走完，避免跨过控制栏的隐藏时间。
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  Future<_StreamErrorPlayer> pumpStream(
    WidgetTester tester,
    _RecoveryRepository repo, {
    Size size = const Size(400, 800),
    _StreamErrorPlayer? initial,
    FakePlatformPlayer Function()? factory,
    bool expectFailure = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final player = initial ?? _StreamErrorPlayer();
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
              platformPlayerFactory: factory ?? () => player,
            ),
          ),
        ),
      ),
    );
    await settleOpen(tester);
    if (!expectFailure) {
      expect(player.opens, <String>['open:${_RecoveryRepository.primary}']);
    }
    return player;
  }

  testWidgets('创建失败后仅用户重试时再建，连续失败仍可手动恢复', (tester) async {
    final player = _StreamErrorPlayer();
    int attempts = 0;
    await pumpStream(
      tester,
      _RecoveryRepository(),
      initial: player,
      expectFailure: true,
      factory: () {
        if (++attempts <= 2) throw StateError('test player unavailable');
        return player;
      },
    );
    expect(attempts, 1);
    expect(find.text('播放器初始化失败'), findsOneWidget);
    expect(find.text('重试').hitTestable(), findsOneWidget);
    await tester.tap(find.text('重试'));
    await settleOpen(tester);
    expect(attempts, 2);
    expect(find.text('播放器初始化失败'), findsOneWidget);
    expect(player.opens, isEmpty);
    expect(find.text('重试').hitTestable(), findsOneWidget);
    await tester.tap(find.text('重试'));
    await settleOpen(tester);
    expect(attempts, 3);
    expect(find.text('播放器初始化失败'), findsNothing);
    expect(player.opens, hasLength(1));
  });

  testWidgets('软解重建销毁中换集只接管一次，不把旧进度带给新集', (tester) async {
    final first = _RetiringPlayer();
    final next = _StreamErrorPlayer();
    int creations = 0;
    await pumpStream(
      tester,
      _RecoveryRepository(),
      size: const Size(800, 400),
      initial: first,
      factory: () => ++creations == 1 ? first : next,
    );
    first.tickPosition(const Duration(seconds: 19));
    first.failDecode();
    await tester.pump();
    // 与诊断回归测试一致：订阅取消可能在真实微任务队列完成。
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(first.disposalCount, 1);
    await tester.tap(find.byIcon(Icons.skip_next_rounded));
    await tester.pump();
    expect(creations, 1);
    first.disposalGate.complete();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await settleOpen(tester);
    expect(first.disposalCount, 1);
    expect(creations, 2);
    expect(next.opens, hasLength(1));
    expect(next.calls.where((call) => call.startsWith('seek:')), isEmpty);
    next.emitEpisodeEnd();
    await settleOpen(tester);
    expect(next.opens, hasLength(2), reason: '接管后 completed 仍应能触发连播');
  });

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

  testWidgets('手机关弹幕不请求，开启后同集恢复不重复发起在途请求', (tester) async {
    final bool previous = danmakuEnabledNotifier.value;
    addTearDown(() => danmakuEnabledNotifier.value = previous);
    danmakuEnabledNotifier.value = false;
    final cues = Completer<List<DanmakuCue>>();
    final repo = _RecoveryRepository(pendingCues: cues);
    final player = await pumpStream(tester, repo);
    expect(repo.cueRequests, isEmpty);
    await tester.tap(find.byIcon(Icons.subtitles_off_rounded));
    await tester.pump();
    expect(repo.cueRequests, <String>['${mockHero.id}-ep1']);
    player.fail();
    await settleOpen(tester);
    expect(player.opens, hasLength(2));
    expect(repo.cueRequests, hasLength(1));
    cues.complete(const <DanmakuCue>[]);
    await tester.pump();
  });

  testWidgets('同集重开复用非空弹幕，连播换集不能沿用旧弹幕', (tester) async {
    final previous = danmakuEnabledNotifier.value;
    addTearDown(() => danmakuEnabledNotifier.value = previous);
    danmakuEnabledNotifier.value = true;
    final cues = Completer<List<DanmakuCue>>()
      ..complete(const [DanmakuCue(text: '第一集', offsetMs: 999)]);
    final repo = _RecoveryRepository(pendingCues: cues);
    final player = await pumpStream(tester, repo);
    player.fail();
    await settleOpen(tester);
    expect(player.opens, hasLength(2));
    expect(repo.cueRequests, hasLength(1));
    player.emitEpisodeEnd();
    await settleOpen(tester);
    expect(repo.cueRequests, ['${mockHero.id}-ep1', '${mockHero.id}-ep2']);
    expect(repo.cueChecks.first(), isFalse);
  });

  testWidgets('后台作废在途弹幕，回来只补当前一集；关弹幕与退页也能中止', (tester) async {
    final previous = danmakuEnabledNotifier.value;
    addTearDown(() => danmakuEnabledNotifier.value = previous);
    danmakuEnabledNotifier.value = true;
    final cues = Completer<List<DanmakuCue>>();
    final repo = _RecoveryRepository(pendingCues: cues);
    await pumpStream(tester, repo);
    expect(repo.cueChecks.single(), isTrue);
    final lifecycle = tester.binding.handleAppLifecycleStateChanged;
    addTearDown(() => lifecycle(AppLifecycleState.resumed));
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.hidden);
    lifecycle(AppLifecycleState.paused);
    expect(repo.cueChecks.single(), isFalse);
    lifecycle(AppLifecycleState.hidden);
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.resumed);
    await tester.pump();
    expect(repo.cueChecks, hasLength(2));
    expect(repo.cueChecks.last(), isTrue);
    await tester.tap(find.byIcon(Icons.subtitles_rounded));
    await tester.pump();
    expect(repo.cueChecks.last(), isFalse);
    await tester.tap(find.byIcon(Icons.subtitles_off_rounded));
    await tester.pump();
    expect(repo.cueChecks, hasLength(3));
    await tester.pumpWidget(const SizedBox());
    expect(repo.cueChecks.last(), isFalse);
    cues.complete(const []);
    await tester.pump();
  });

  testWidgets('后台断流先不取址，回前台恢复同一进度但不自行播放', (tester) async {
    final repo = _RecoveryRepository();
    final player = await pumpStream(tester, repo);
    const at = Duration(seconds: 17);
    player.tickPosition(at);
    await tester.pump();
    final lifecycle = tester.binding.handleAppLifecycleStateChanged;
    addTearDown(() => lifecycle(AppLifecycleState.resumed));
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.hidden);
    lifecycle(AppLifecycleState.paused);
    player.fail();
    await tester.pump(const Duration(seconds: 60));
    expect(player.opens, hasLength(1));
    expect(repo.invalidated, isEmpty);
    expect(player.state.playing, isFalse);
    lifecycle(AppLifecycleState.hidden);
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.resumed);
    await settleOpen(tester);
    expect(player.opens, hasLength(2));
    expect(player.state.position, at);
    expect(player.state.playing, isFalse);
  });

  testWidgets('Android 大屏关闭弹幕仍沿用原有主动加载', (tester) async {
    final bool previous = danmakuEnabledNotifier.value;
    addTearDown(() => danmakuEnabledNotifier.value = previous);
    danmakuEnabledNotifier.value = false;
    final repo = _RecoveryRepository();
    await pumpStream(tester, repo, size: const Size(1280, 720));
    expect(repo.cueRequests, <String>['${mockHero.id}-ep1']);
  });

  testWidgets('进度停滞 20 秒后用备用地址重开', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // widget 测试默认 lifecycleState 为 null，而停滞检测只在前台触发。
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

    const String backup = 'https://cdn.example/backup.m3u8';
    final PlaybackBundle bundle = PlaybackBundle(
      episodeId: 'mock-hero-ep1',
      streams: <StreamInfo>[
        StreamInfo(
          definition: '720p',
          url: 'https://cdn.example/main.m3u8',
          backupUrl: backup,
          height: 720,
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(
            _BackupPlaybackRepository(bundle),
          ),
          rankRepositoryProvider.overrideWithValue(MockRankRepository()),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          home: PlayerScreen(drama: mockHero, environment: environment()),
        ),
      ),
    );
    // 仓库有 300ms 延迟，开流前还要等一帧再等 350ms。
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.pumpAndSettle();

    expect(
      created.single.calls.any((String call) => call.startsWith('open:')),
      isTrue,
      reason: '首播应已开流',
    );

    // 定时器首次触发只记录基线；墙钟推进 20 秒后再触发才判定停滞。
    // position 始终是 Duration.zero，FakePlatformPlayer 不会自行推进。
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    clock.advance(PlaybackHealth.stallTimeout);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    expect(
      created.single.calls.contains('open:$backup'),
      isTrue,
      reason: '停滞恢复应改用备用地址',
    );
  });

  testWidgets('停滞恢复报错后当前集自行恢复播放时应自动清除错误提示', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

    final PlaybackBundle bundle = PlaybackBundle(
      episodeId: 'mock-hero-ep1',
      streams: <StreamInfo>[
        StreamInfo(
          definition: '720p',
          url: 'https://cdn.example/main.m3u8',
          backupUrl: '',
          height: 720,
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(
            _FailAfterFirstResolveRepository(bundle),
          ),
          rankRepositoryProvider.overrideWithValue(MockRankRepository()),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          home: PlayerScreen(drama: mockHero, environment: environment()),
        ),
      ),
    );
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.pumpAndSettle();

    created.single.tickPosition(const Duration(seconds: 10));
    await tester.pump();

    // 停滞 20 秒触发 refresh 恢复，解析抛 ApiException 后显示错误提示。
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    clock.advance(PlaybackHealth.stallTimeout);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    expect(find.text('内容暂时获取失败，请稍后重试'), findsOneWidget);

    // 停留在同一位置不应误清错误提示。
    created.single.tickPosition(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(find.text('内容暂时获取失败，请稍后重试'), findsOneWidget);

    // 网络恢复后底层流继续播放、进度推进，错误提示应自动消失。
    created.single.tickPosition(const Duration(seconds: 11));
    await tester.pumpAndSettle();
    expect(find.text('内容暂时获取失败，请稍后重试'), findsNothing);
  });

  testWidgets(
    '切集解析失败时旧集残余进度推进不应清除新集错误提示',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final PlaybackBundle bundle = PlaybackBundle(
        episodeId: 'mock-hero-ep1',
        streams: <StreamInfo>[
          StreamInfo(
            definition: '720p',
            url: 'https://cdn.example/main.m3u8',
            backupUrl: '',
            height: 720,
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
            playbackRepositoryProvider.overrideWithValue(
              _FailAfterFirstResolveRepository(bundle),
            ),
            rankRepositoryProvider.overrideWithValue(MockRankRepository()),
          ],
          child: MaterialApp(
            theme: AppTheme.light,
            home: PlayerScreen(drama: mockHero, environment: environment()),
          ),
        ),
      );
      for (int i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      await tester.pumpAndSettle();

      created.single.tickPosition(const Duration(seconds: 10));
      await tester.pump();

      // 切到第 2 集，第 2 集解析失败。
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      for (int i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      await tester.pumpAndSettle();

      expect(find.text('内容暂时获取失败，请稍后重试'), findsOneWidget);

      // 旧集播放器仍在推进进度，不应清除第 2 集的错误提示。
      created.single.tickPosition(const Duration(seconds: 12));
      await tester.pumpAndSettle();
      expect(find.text('内容暂时获取失败，请稍后重试'), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}
