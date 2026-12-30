import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:apexduanju/app_state/danmaku_prefs.dart';
import 'package:apexduanju/app_state/download_prefs.dart';
import 'package:apexduanju/app_state/playback_prefs.dart';
import 'package:apexduanju/data/mock_data.dart';
import 'package:apexduanju/data/remote/openhongguo_service.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/data/repository/repositories.dart';
import 'package:apexduanju/data/repository/sdk_repositories.dart';
import 'package:apexduanju/download/download_paths.dart';
import 'package:apexduanju/models/playback.dart';
import 'package:apexduanju/player/player_environment.dart';
import 'package:apexduanju/player/video_output.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/player_screen.dart';
import 'package:apexduanju/screens/watch_feed_screen.dart';
import 'package:apexduanju/services/download/download_store.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:openhongguo/openhongguo.dart' as sdk;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_platform_player.dart';

// 让真正的 Video 进树，但不注册纹理、不创建原生播放器。环境仍走生产的
// 双路判断、开流和提升路径；记录的是应用侧调用和对象，不是硬件计数。
class _Controller implements VideoController {
  _Controller(this.player);

  @override
  final Player player;
  @override
  final notifier = ValueNotifier<PlatformVideoController?>(null);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Decoder extends FakePlatformPlayer {
  _Decoder(this.delayedFrame);

  final bool delayedFrame;
  Completer<void>? retirement;
  Duration? retireDelay;
  int reads = 0;

  @override
  PlayerState get state {
    reads++;
    return super.state;
  }

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    await super.open(playable, play: play);
    if (!delayedFrame) frame();
  }

  void frame() {
    state = state.copyWith(width: 720, height: 1280);
    widthController.add(720);
    heightController.add(1280);
    emitVideoSize(720, 1280);
  }

  @override
  Future<void> dispose() async {
    if (retireDelay != null) await Future<void>.delayed(retireDelay!);
    if (retirement != null) await retirement!.future;
    await super.dispose();
  }
}

class _Source extends MockPlaybackRepository {
  final requests = <String>[];

  @override
  Future<PlaybackBundle> resolve(String episodeId) async {
    requests.add(episodeId);
    return PlaybackBundle(
      episodeId: episodeId,
      streams: [
        StreamInfo(
          definition: '720p',
          url: 'https://example.invalid/$episodeId',
          backupUrl: '',
        ),
      ],
    );
  }
}

class _LongSeries extends _Source {
  @override
  Future<List<EpisodeInfo>> episodes(String seriesId) async => List.generate(
    21,
    (i) => EpisodeInfo(
      id: 'e${i + 1}',
      seriesId: seriesId,
      number: i + 1,
      title: '',
      playable: true,
    ),
  );
}

class _Environment extends PlayerEnvironment {
  _Environment(this.delayed, {required super.now});

  final bool delayed;
  final players = <_Decoder>[];
  final outputs = <VideoControllerConfiguration>[];

  @override
  PlayerBundle createPlayer(
    VideoControllerConfiguration configuration, {
    PlayerEntry entry = PlayerEntry.playerScreen,
    PlayerRole role = PlayerRole.main,
    VideoOutputMode? outputMode,
  }) {
    final fake = _Decoder(delayed && role == PlayerRole.preload);
    players.add(fake);
    outputs.add(configuration);
    final player = Player(platformPlayer: fake);
    return (player: player, controller: _Controller(player), probe: null);
  }
}

Future<void> _tick(WidgetTester tester, _Decoder p, int seconds) async {
  p.tickPosition(Duration(seconds: seconds));
  await tester.pump();
  await tester.pump();
}

Future<_Environment> _mount(
  WidgetTester tester, {
  bool delayed = false,
  double rate = 1,
  bool autoplay = true,
  PlaybackRepository? source,
  DateTime Function()? now,
}) async {
  final oldRate = playbackRateNotifier.value;
  final oldAuto = autoPlayNotifier.value;
  playbackRateNotifier.value = rate;
  autoPlayNotifier.value = autoplay;
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  final lifecycle = tester.binding.handleAppLifecycleStateChanged;
  lifecycle(AppLifecycleState.resumed);
  addTearDown(() {
    lifecycle(AppLifecycleState.resumed);
    playbackRateNotifier.value = oldRate;
    autoPlayNotifier.value = oldAuto;
    tester.view.reset();
  });
  final env = _Environment(delayed, now: now ?? DateTime.now);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
        playbackRepositoryProvider.overrideWithValue(source ?? _Source()),
        rankRepositoryProvider.overrideWithValue(MockRankRepository()),
      ],
      child: MaterialApp(
        theme: AppTheme.light,
        home: PlayerScreen(drama: mockHero, environment: env),
      ),
    ),
  );
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(env.players.single.state.playing, isTrue);
  expect(find.byType(Video), findsOneWidget);
  return env;
}

Future<void> _finish(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 3));
  expect(tester.takeException(), isNull);
}

void main() {
  group('工作量对照', _measurements);

  testWidgets('主路参数刷新不替换 Video；片尾双路保持硬解，零点提升不重复跳播', (tester) async {
    final env = await _mount(tester);
    final main = env.players.single;
    final original = tester.widget<Video>(find.byType(Video));
    for (var i = 0; i < 20; i++) {
      main.emitVideoSize(i.isEven ? 1080 : 720, i.isEven ? 1920 : 1280);
      await tester.pump();
      await tester.pump();
      expect(tester.widget<Video>(find.byType(Video)), same(original));
    }
    await _tick(tester, main, 109);
    expect(env.players, hasLength(1));
    await _tick(tester, main, 110);
    expect(env.players, hasLength(2));
    expect(find.byType(Video), findsNWidgets(2));
    expect(env.outputs.map((o) => o.hwdec), everyElement('mediacodec'));
    expect(env.outputs.map((o) => o.vo), everyElement('mediacodec_embed'));
    final promoted = env.players.last;
    expect(promoted.state.playing, isFalse);
    expect(promoted.state.volume, 0);
    final blocked = main.retirement = Completer<void>();
    main.emitEpisodeEnd();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(promoted.state.playing, isTrue);
    expect(promoted.calls.where((c) => c.startsWith('seek:')), isEmpty);
    await _tick(tester, promoted, 110);
    expect(main.disposed, isFalse);
    expect(env.players, hasLength(2));
    blocked.complete();
    await tester.pump();
    await _tick(tester, promoted, 111);
    expect(main.disposed, isTrue);
    expect(env.players, hasLength(3));
    await _finish(tester);
    expect(env.players.every((p) => p.disposed), isTrue);
  });

  testWidgets('2 倍速等待真实尺寸事件，非零首帧提升仍跳回开头', (tester) async {
    final env = await _mount(tester, delayed: true, rate: 2);
    final main = env.players.first;
    await _tick(tester, main, 99);
    expect(env.players, hasLength(1));
    await _tick(tester, main, 100);
    expect(env.players, hasLength(2));
    final next = env.players.last;
    await tester.pump(const Duration(seconds: 2));
    expect(find.byType(Video), findsOneWidget);
    next.frame();
    await tester.pump();
    await tester.pump();
    expect(find.byType(Video), findsNWidgets(2));
    await _tick(tester, next, 1);
    main.emitEpisodeEnd();
    await tester.pump();
    expect(next.calls.where((c) => c.startsWith('seek:')), [
      'seek:${Duration.zero}',
    ]);
    expect(next.state.rate, 2);
    expect(next.state.playing, isTrue);
    await _finish(tester);
  });

  testWidgets('等首帧期间回拖，及时清理且允许再次预热；五秒超时不重复建路', (tester) async {
    final env = await _mount(tester, delayed: true);
    final main = env.players.first;
    await _tick(tester, main, 111);
    expect(env.players, hasLength(2));
    await _tick(tester, main, 30);
    expect(env.players.last.disposed, isTrue);
    await _tick(tester, main, 112);
    expect(env.players, hasLength(3));
    await tester.pump(const Duration(seconds: 5));
    expect(env.players.last.disposed, isTrue);
    await _tick(tester, main, 115);
    expect(env.players, hasLength(3));
    expect(main.state.playing, isTrue);
    await _finish(tester);
  });

  testWidgets('关闭自动连播或已暂停，均不申请第二路', (tester) async {
    final source = _Source();
    final env = await _mount(tester, autoplay: false, source: source);
    final main = env.players.first;
    await _tick(tester, main, 115);
    expect(source.requests, hasLength(1));
    expect(env.players, hasLength(1));
    await _finish(tester);
    final active = await _mount(tester);
    await active.players.first.pause();
    await _tick(tester, active.players.first, 115);
    expect(active.players, hasLength(1));
    await _finish(tester);
  });

  testWidgets('下一集已下载，跳过线上取址和双路预热，播完直接打开本地文件', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('apex_next_');
    final old = customDownloadDirNotifier.value;
    customDownloadDirNotifier.value = tmp.path;
    addTearDown(() {
      customDownloadDirNotifier.value = old;
      tmp.deleteSync(recursive: true);
    });
    final path = DownloadStore.episodePath(
      DownloadPaths.knownRootsSync().last,
      mockHero.id,
      'e2',
    );
    File(path).createSync(recursive: true);
    final source = _LongSeries();
    final env = await _mount(tester, source: source);
    final player = env.players.single;
    await _tick(tester, player, 111);
    expect(env.players, hasLength(1));
    expect(source.requests, ['e1']);
    player.emitEpisodeEnd();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    // media_kit 会把 file URI 规范化为平台本地路径。
    expect(player.calls, contains('open:$path'));
    expect(source.requests, isNot(contains('e2')));
    expect(player.state.playing, isTrue);
    await _finish(tester);
  });

  testWidgets('正片内存压力立即收回预热，冷却后仍能再次预热', (tester) async {
    final env = await _mount(tester);
    final main = env.players.single;
    await _tick(tester, main, 110);
    expect(env.players, hasLength(2));
    tester.binding.handleMemoryPressure();
    await tester.pump();
    expect(env.players.last.disposed, isTrue);
    expect(main.state.playing, isTrue);
    await tester.pump(const Duration(seconds: 29));
    await _tick(tester, main, 111);
    expect(env.players, hasLength(2));
    await tester.pump(const Duration(seconds: 1));
    await _tick(tester, main, 112);
    expect(env.players, hasLength(3));
    await _finish(tester);
  });

  for (final leave in [false, true]) {
    testWidgets('切集等待 Surface 时退后台，等待前台或退出页面：退页=$leave', (tester) async {
      final env = await _mount(tester, source: _Source());
      final main = env.players.single;
      // 原生换流时可能先上报空尺寸；否则已出画的 Surface 会直接复用。
      main.emitVideoSize(0, 0);
      await tester.pump();
      main.emitEpisodeEnd();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final lifecycle = tester.binding.handleAppLifecycleStateChanged;
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.hidden);
      lifecycle(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 60));
      expect(main.calls.where((c) => c.startsWith('open:')), hasLength(1));
      lifecycle(AppLifecycleState.hidden);
      lifecycle(AppLifecycleState.inactive);
      // paused 下 Flutter 不调度帧；在能卸载组件、尚未 resumed 时退页。
      if (leave) {
        await _finish(tester);
        expect(main.disposed, isTrue);
      }
      lifecycle(AppLifecycleState.resumed);
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(
        main.calls.where((c) => c.startsWith('open:')),
        hasLength(leave ? 1 : 2),
      );
      expect(main.state.playing, !leave);
      if (!leave) await _finish(tester);
      expect(main.disposed, isTrue);
    });
  }

  testWidgets('后台迟到的播完事件不提前提升，恢复时仅连播一次', (tester) async {
    final env = await _mount(tester);
    final main = env.players.single;
    await _tick(tester, main, 115);
    final next = env.players.last;
    final lifecycle = tester.binding.handleAppLifecycleStateChanged;
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.hidden);
    lifecycle(AppLifecycleState.paused);
    main.emitEpisodeEnd();
    await tester.pump(const Duration(seconds: 2));
    expect(next.calls, isNot(contains('play')));
    lifecycle(AppLifecycleState.hidden);
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(main.disposed, isTrue);
    expect(next.calls.where((c) => c == 'play'), hasLength(1));
    await _finish(tester);
  });

  testWidgets('正片退后台暂停探针、收回备用路，回前台不抢播且重启检测', (tester) async {
    var checks = 0;
    final env = await _mount(
      tester,
      now: () {
        checks++;
        return DateTime(2026);
      },
    );
    final main = env.players.first;
    await _tick(tester, main, 110);
    final lifecycle = tester.binding.handleAppLifecycleStateChanged;
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.hidden);
    lifecycle(AppLifecycleState.paused);
    await tester.pump();
    final start = checks;
    await tester.pump(const Duration(seconds: 60));
    expect(checks, start);
    expect(env.players.last.disposed, isTrue);
    expect(main.disposed, isFalse);
    lifecycle(AppLifecycleState.hidden);
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.resumed);
    await tester.pump(const Duration(seconds: 2));
    expect(main.state.playing, isFalse);
    expect(checks, greaterThan(start));
    await _finish(tester);
  });
}

// 该组也可在第三版运行：结果从替身和组件树直接读取，不给生产代码埋点。
void _report(String name, Map<String, int> counts) {
  debugPrint('METRIC $name ${jsonEncode(counts)}');
}

void _measurements() {
  for (final rate in [1.0, 2.0]) {
    testWidgets('片尾预热与回收 $rate', (tester) async {
      final env = await _mount(tester, rate: rate);
      final main = env.players.first;
      var view = tester.widget<Video>(find.byType(Video));
      var changed = 0;
      for (var i = 0; i < 20; i++) {
        main.emitVideoSize(i.isEven ? 1080 : 720, i.isEven ? 1920 : 1280);
        await tester.pump();
        await tester.pump();
        final next = tester.widget<Video>(find.byType(Video));
        if (!identical(view, next)) changed++;
        view = next;
      }
      var overlap = 0;
      for (var second = 0; second < 120; second++) {
        await _tick(tester, main, second);
        if (env.players.length == 2) overlap++;
      }
      expect(env.players, hasLength(2));
      final next = env.players.last;
      final gate = main.retirement = Completer<void>();
      main.emitEpisodeEnd();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(next.state.playing, isTrue);
      await _tick(tester, next, 110);
      _report('speed${rate.toInt()}', {
        'standby_media_seconds': overlap,
        'video_config_changes': changed,
        'promotion_seeks': next.calls
            .where((c) => c.startsWith('seek:'))
            .length,
        'undisposed_at_next_tail': env.players.where((p) => !p.disposed).length,
      });
      gate.complete();
      await _finish(tester);
      expect(env.players.every((p) => p.disposed), isTrue);
    });
  }

  testWidgets('连续 20 次切集，慢回收时仍能进入目标集', (tester) async {
    final env = await _mount(tester, source: _LongSeries());
    var peak = 0;
    for (var i = 0; i < 20; i++) {
      final main = env.players.singleWhere((p) => p.state.playing);
      main.retireDelay = const Duration(milliseconds: 2700);
      // 模拟每一集从片头推进到片尾，避免 position 流将连续的 110 秒去重。
      await _tick(tester, main, 1);
      await _tick(tester, main, 110);
      final live = env.players.where((p) => !p.disposed).length;
      if (live > peak) peak = live;
      main.emitEpisodeEnd();
      await tester.pump();
      for (var j = 0; j < 5; j++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      final playing = env.players.singleWhere((p) => p.state.playing);
      expect(
        playing.calls.lastWhere((c) => c.startsWith('open:')),
        'open:https://example.invalid/e${i + 2}',
      );
    }
    await _finish(tester);
    expect(env.players.every((p) => p.disposed), isTrue);
    expect(env.players.length, greaterThan(2), reason: '回收结束后应能再次预热');
    _report('sequence', {
      'transitions': 20,
      'peak_at_tail_samples': peak,
      'players_created': env.players.length,
      'remaining_after_teardown': 0,
    });
  });

  testWidgets('等待尺寸事件与后台探针', (tester) async {
    var checks = 0;
    final env = await _mount(
      tester,
      delayed: true,
      now: () {
        checks++;
        return DateTime(2026);
      },
    );
    final main = env.players.first;
    await _tick(tester, main, 110);
    final next = env.players[1];
    final initial = next.reads;
    await tester.pump(const Duration(seconds: 2));
    final reads = next.reads - initial;
    next.frame();
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump();
    expect(find.byType(Video), findsNWidgets(2));
    final lifecycle = tester.binding.handleAppLifecycleStateChanged;
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.hidden);
    lifecycle(AppLifecycleState.paused);
    await tester.pump();
    final start = checks;
    await tester.pump(const Duration(seconds: 60));
    _report('idle', {
      'standby_state_reads': reads,
      'background_clock_calls': checks - start,
    });
    expect(next.disposed, isTrue);
    lifecycle(AppLifecycleState.hidden);
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.resumed);
    await _finish(tester);
  });

  testWidgets('推荐流慢回收和长后台', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final players = <_Decoder>[];
    final env = PlayerEnvironment(
      platformPlayerFactory: () {
        final p = _Decoder(false);
        players.add(p);
        return p;
      },
    );
    Future<void> settle() async {
      for (var i = 0; i < 24; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    int live() => players.where((p) => !p.disposed).length;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(
            MockPlaybackRepository(),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          home: WatchFeedScreen(environment: env),
        ),
      ),
    );
    await settle();
    expect(live(), 2);
    final gate = players.first.retirement = Completer<void>();
    await tester.fling(find.byType(PageView), const Offset(0, -720), 1800);
    await settle();
    final waiting = live();
    gate.complete();
    await settle();
    expect(live(), 2);
    final count = players.length;
    const pos = Duration(seconds: 27);
    players.singleWhere((p) => p.state.playing).tickPosition(pos);
    final lifecycle = tester.binding.handleAppLifecycleStateChanged;
    lifecycle(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 9));
    final short = live();
    await tester.pump(const Duration(seconds: 51));
    final long = live();
    lifecycle(AppLifecycleState.resumed);
    await settle();
    final restored = players.singleWhere((p) => p.state.playing);
    expect(restored.state.position, pos);
    _report('feed', {
      'waiting_dispose': waiting,
      'after_9s': short,
      'after_60s': long,
      'restored_seconds': restored.state.position.inSeconds,
      'recreated_on_return': players.length - count,
    });
    await _finish(tester);
  });

  testWidgets('弹幕同页并发与过期分页', (tester) async {
    final previous = danmakuEnabledNotifier.value;
    danmakuEnabledNotifier.value = true;
    addTearDown(() => danmakuEnabledNotifier.value = previous);
    final client = _Pages();
    final repo = SdkPlaybackRepository(service: client);
    final lists = await Future.wait(
      List.generate(8, (_) => repo.danmaku('s', 'parallel')),
    );
    expect(lists, everyElement(hasLength(6)));
    await _mount(tester, source: repo);
    expect(client.calls['ep1'], 1);
    await tester.pumpWidget(const SizedBox());
    client.gate.complete();
    await tester.pump(const Duration(seconds: 1));
    _report('sdk', {
      'parallel_page_calls': client.calls['parallel']!,
      'cues_per_viewer': lists.first.length,
      'departed_page_calls': client.calls['ep1']!,
    });
  });
}

class _Pages implements sdk.OpenhongguoClient, OpenhongguoService {
  final calls = <String, int>{};
  final gate = Completer<void>();

  @override
  Future<sdk.OpenhongguoClient> client() async => this;

  @override
  Future<sdk.PagedResult<sdk.Episode>> listEpisodes(
    String seriesId, [
    sdk.EpisodeOptions options = const sdk.EpisodeOptions(),
  ]) async => sdk.PagedResult(
    items: const [sdk.Episode(id: 'ep1', number: 1)],
    cursor: '',
    hasMore: false,
  );

  @override
  Future<sdk.PlaybackResult> resolvePlayback(
    String episodeId, {
    String channel = '',
  }) async => const sdk.PlaybackResult(
    playback: sdk.Playback(
      episodeId: 'ep1',
      streams: [
        sdk.VideoStream(
          definition: '720p',
          url: 'https://example.invalid/1',
          height: 720,
        ),
      ],
    ),
  );

  @override
  Future<sdk.DanmakuPage> listDanmaku(
    String seriesId,
    String episodeId, [
    sdk.DanmakuOptions options = const sdk.DanmakuOptions(),
  ]) async {
    calls.update(episodeId, (n) => n + 1, ifAbsent: () => 1);
    if (episodeId == 'ep1') await gate.future;
    final page = int.parse(options.cursor ?? '0');
    return sdk.DanmakuPage(
      items: [sdk.Danmaku(text: '第$page 页', offsetMs: page * 30000)],
      cursor: '${page + 1}',
      hasMore: page < 5,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
