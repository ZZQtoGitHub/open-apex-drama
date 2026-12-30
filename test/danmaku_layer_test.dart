import 'package:apexduanju/app_state/danmaku_prefs.dart';
import 'package:apexduanju/models/danmaku_cue.dart';
import 'package:apexduanju/player/danmaku_scheduler.dart';
import 'package:apexduanju/widgets/danmaku_layer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final area in DanmakuArea.values) {
    testWidgets('窗口与全量排轨一致，跳转和回拖不重排历史：$area', (tester) async {
      final position = ValueNotifier(Duration.zero);
      final playing = ValueNotifier(false);
      addTearDown(position.dispose);
      addTearDown(playing.dispose);
      final cues = List.generate(
        2400,
        (i) => DanmakuCue(
          text: i % 47 == 0 ? '' : '弹幕$i${'长' * (i % 31)}',
          offsetMs: (i * 97 % 2400) ~/ 4 * 200,
        ),
      );
      await tester.pumpWidget(
        Center(
          child: SizedBox(
            width: 400,
            height: 500,
            child: DanmakuLayer(
              cues: cues,
              area: area,
              position: position,
              playing: playing,
            ),
          ),
        ),
      );
      final dynamic state = tester.state(find.byType(DanmakuLayer));
      expect(state.measuredCountForTest, 4);

      // 旧版整集测量，保留所有接纳的轨道；不使用窗口的提前淘汰判据。
      final reference = DanmakuScheduler(
        lanes: 5,
        travelMs: 8000,
        viewport: 400,
        fixed: area != DanmakuArea.scroll,
        rust: false,
      );
      addTearDown(reference.dispose);
      final accepted = <({DanmakuCue cue, double top, double width})>[];
      final ordered = List.of(cues)
        ..sort((a, b) => a.offsetMs.compareTo(b.offsetMs));
      for (final cue in ordered) {
        final painter = TextPainter(
          text: TextSpan(
            text: cue.text,
            style: const TextStyle(
              fontSize: 15,
              height: 1.15,
              fontWeight: FontWeight.w600,
            ),
          ),
          maxLines: 1,
          ellipsis: '…',
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: 300);
        final width = painter.width;
        painter.dispose();
        final lane = reference.assign([
          (offsetMs: cue.offsetMs, width: width),
        ]).single;
        if (lane < 0) continue;
        final top = area == DanmakuArea.bottom
            ? 498 - (lane + 1) * 25.25
            : lane * 25.25 + 2;
        accepted.add((cue: cue, top: top, width: width));
      }
      for (final ms in [
        0,
        199,
        200,
        7999,
        8000,
        8001,
        17300,
        88000,
        12500,
        0,
        119999,
        127800,
        127801,
      ]) {
        position.value = Duration(milliseconds: ms);
        await tester.pump();
        final visible = accepted.where(
          (item) => item.cue.offsetMs <= ms && item.cue.offsetMs >= ms - 8000,
        );
        expect(
          state.visibleCuesForTest,
          visible.map((e) => e.cue),
          reason: 'ms=$ms',
        );
        expect(
          state.layoutTopsForTest,
          visible.map((e) => e.top),
          reason: 'ms=$ms',
        );
        expect(
          state.layoutWidthsForTest,
          visible.map((e) => e.width),
          reason: 'ms=$ms',
        );
      }
      expect(state.layoutCountForTest, 0);
      expect(state.measuredCountForTest, lessThan(cues.length ~/ 2));
    });
  }

  testWidgets('固定弹幕在边界唤醒，暂停、倍速和隐藏时不空转', (tester) async {
    final position = ValueNotifier(Duration.zero);
    final playing = ValueNotifier(true);
    addTearDown(position.dispose);
    addTearDown(playing.dispose);
    Future<void> show(bool visible, double rate) => tester.pumpWidget(
      TickerMode(
        enabled: visible,
        child: DanmakuLayer(
          cues: const [DanmakuCue(text: '边界', offsetMs: 2000)],
          area: DanmakuArea.top,
          position: position,
          playing: playing,
          rate: rate,
          travel: const Duration(milliseconds: 1000),
        ),
      ),
    );
    await show(true, 1);
    final dynamic state = tester.state(find.byType(DanmakuLayer));
    expect(state.measuredCountForTest, 0);
    expect(state.tickingForTest, isFalse);
    await show(true, 2);
    await tester.pump(const Duration(milliseconds: 999));
    expect(state.layoutCountForTest, 0);
    await tester.pump(const Duration(milliseconds: 1));
    expect(state.layoutCountForTest, 1);
    expect(state.tickingForTest, isFalse);
    position.value = const Duration(milliseconds: 2400);
    playing.value = false;
    await tester.pump(const Duration(seconds: 3));
    expect(state.layoutCountForTest, 1);
    playing.value = true;
    await tester.pump(const Duration(milliseconds: 300));
    expect(state.layoutCountForTest, 1);
    await tester.pump(const Duration(milliseconds: 1));
    expect(state.layoutCountForTest, 0);
    position.value = Duration.zero;
    await show(false, 2);
    position.value = const Duration(milliseconds: 2500);
    await tester.pump(const Duration(seconds: 2));
    expect(state.layoutCountForTest, 0);
    await show(true, 2);
    expect(state.layoutCountForTest, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('滚动弹幕只在可见期间逐帧推进，隐藏后从实际位置恢复', (tester) async {
    final position = ValueNotifier(Duration.zero);
    final playing = ValueNotifier(true);
    addTearDown(position.dispose);
    addTearDown(playing.dispose);
    Future<void> show(bool visible) => tester.pumpWidget(
      TickerMode(
        enabled: visible,
        child: DanmakuLayer(
          cues: const [DanmakuCue(text: '滚动', offsetMs: 5000)],
          position: position,
          playing: playing,
        ),
      ),
    );
    await show(false);
    final dynamic state = tester.state(find.byType(DanmakuLayer));
    expect(state.tickingForTest, isFalse);
    await show(true);
    await tester.pump(const Duration(milliseconds: 4999));
    expect(state.tickingForTest, isFalse);
    await tester.pump(const Duration(milliseconds: 1));
    expect(state.tickingForTest, isTrue);
    await show(false);
    expect(state.tickingForTest, isFalse);
    position.value = const Duration(seconds: 9);
    await show(true);
    expect(state.tickingForTest, isTrue);
    expect(state.clockForTest, position.value);
    await tester.pump(const Duration(milliseconds: 4001));
    expect(state.tickingForTest, isFalse);
    expect(state.layoutCountForTest, 0);
  });

  test('暂停时弹幕时钟停在当前播放位置，不随流逝时间推进', () {
    const Duration base = Duration(seconds: 5);
    const Duration baseAtTick = Duration(seconds: 1);
    const Duration tickNow = Duration(seconds: 3);

    expect(
      danmakuClockAt(
        base: base,
        baseAtTick: baseAtTick,
        tickNow: tickNow,
        playing: false,
      ),
      base,
    );
    // 播放时按两次真实位置更新之间的流逝时间补间。
    expect(
      danmakuClockAt(
        base: base,
        baseAtTick: baseAtTick,
        tickNow: tickNow,
        playing: true,
      ),
      const Duration(seconds: 7),
    );
    // 倍速播放时补间同样按倍速推进，避免落后进度条。
    expect(
      danmakuClockAt(
        base: base,
        baseAtTick: baseAtTick,
        tickNow: tickNow,
        playing: true,
        rate: 2.0,
      ),
      const Duration(seconds: 9),
    );
  });

  test('竖屏手机按视频比例居中，弹幕避开上下黑边', () {
    final Rect rect = danmakuVideoRect(
      area: const Size(360, 800),
      videoWidth: 1920,
      videoHeight: 1080,
    );
    expect(rect.width, 360);
    expect(rect.height, closeTo(202.5, 0.01));
    // 垂直居中：上方留出状态栏与标题栏，下方留出控制栏。
    expect(rect.top, closeTo(298.75, 0.01));
  });

  test('视频尺寸未知时弹幕使用整个可用区域', () {
    final Rect rect = danmakuVideoRect(
      area: const Size(360, 800),
      videoWidth: 0,
      videoHeight: 0,
    );
    expect(rect, const Rect.fromLTWH(0, 0, 360, 800));
  });

  testWidgets('弹幕层随播放位置推进且不抛异常', (WidgetTester tester) async {
    final ValueNotifier<Duration> position = ValueNotifier<Duration>(
      Duration.zero,
    );
    final ValueNotifier<bool> playing = ValueNotifier<bool>(true);
    addTearDown(position.dispose);
    addTearDown(playing.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 300,
            child: DanmakuLayer(
              cues: const <DanmakuCue>[
                DanmakuCue(text: '第一条弹幕', offsetMs: 0),
                DanmakuCue(text: '第二条弹幕，稍长一点', offsetMs: 1200),
                DanmakuCue(text: '第三条弹幕', offsetMs: 3000),
              ],
              position: position,
              playing: playing,
            ),
          ),
        ),
      ),
    );

    // 依次推进位置：进入、中途、离开窗口，覆盖绘制分支。
    for (final int ms in <int>[0, 600, 1600, 4000, 12000]) {
      position.value = Duration(milliseconds: ms);
      await tester.pump(const Duration(milliseconds: 16));
    }

    expect(tester.takeException(), isNull);
    expect(find.byType(DanmakuLayer), findsOneWidget);
  });

  testWidgets('顶部与底部弹幕按新参数重排且不抛异常', (WidgetTester tester) async {
    final ValueNotifier<Duration> position = ValueNotifier<Duration>(
      Duration.zero,
    );
    final ValueNotifier<bool> playing = ValueNotifier<bool>(true);
    addTearDown(position.dispose);
    addTearDown(playing.dispose);

    Widget buildLayer(DanmakuArea area, double fontSize) {
      return MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 300,
            child: DanmakuLayer(
              cues: const <DanmakuCue>[
                DanmakuCue(text: '顶部弹幕', offsetMs: 0),
                DanmakuCue(text: '会话弹幕', offsetMs: 1500),
              ],
              position: position,
              playing: playing,
              area: area,
              fontSize: fontSize,
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(buildLayer(DanmakuArea.top, 13));
    position.value = const Duration(milliseconds: 100);
    await tester.pump(const Duration(milliseconds: 16));

    await tester.pumpWidget(buildLayer(DanmakuArea.bottom, 19));
    position.value = const Duration(milliseconds: 1600);
    await tester.pump(const Duration(milliseconds: 16));

    expect(tester.takeException(), isNull);
  });

  test('位置偏差在 300ms 内线性补齐', () {
    expect(
      danmakuCorrectionProgress(
        startedAt: Duration.zero,
        now: Duration.zero,
        window: const Duration(milliseconds: 300),
      ),
      0,
    );
    expect(
      danmakuCorrectionProgress(
        startedAt: Duration.zero,
        now: const Duration(milliseconds: 150),
        window: const Duration(milliseconds: 300),
      ),
      closeTo(0.5, 0.001),
    );
    expect(
      danmakuCorrectionProgress(
        startedAt: Duration.zero,
        now: const Duration(milliseconds: 300),
        window: const Duration(milliseconds: 300),
      ),
      1,
    );
    expect(
      danmakuCorrectionProgress(
        startedAt: Duration.zero,
        now: const Duration(seconds: 1),
        window: const Duration(milliseconds: 300),
      ),
      1,
    );
  });

  testWidgets('位置小幅回跳不会瞬移，300ms 内平滑追平', (WidgetTester tester) async {
    final ValueNotifier<Duration> position = ValueNotifier<Duration>(
      Duration.zero,
    );
    final ValueNotifier<bool> playing = ValueNotifier<bool>(true);
    addTearDown(position.dispose);
    addTearDown(playing.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 300,
            child: DanmakuLayer(
              cues: const <DanmakuCue>[DanmakuCue(text: '平滑', offsetMs: 0)],
              position: position,
              playing: playing,
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    final dynamic state = tester.state(find.byType(DanmakuLayer));
    final Duration before = state.clockForTest as Duration;

    // 播放器位置比补间时钟落后 200ms：不能瞬移回去，只能小幅修正。
    position.value = const Duration(milliseconds: 300);
    await tester.pump(const Duration(milliseconds: 16));
    final Duration after = state.clockForTest as Duration;
    expect((after - before).abs(), lessThan(const Duration(milliseconds: 50)));

    // 300ms 内把误差追平。
    await tester.pump(const Duration(milliseconds: 300));
    final Duration caughtUp = state.clockForTest as Duration;
    expect(caughtUp, greaterThanOrEqualTo(const Duration(milliseconds: 580)));
  });

  testWidgets('位置补间完成后保持连续时钟，不丢失补间窗口', (WidgetTester tester) async {
    final ValueNotifier<Duration> position = ValueNotifier<Duration>(
      Duration.zero,
    );
    final ValueNotifier<bool> playing = ValueNotifier<bool>(true);
    addTearDown(position.dispose);
    addTearDown(playing.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DanmakuLayer(
            cues: const <DanmakuCue>[DanmakuCue(text: '连续', offsetMs: 0)],
            position: position,
            playing: playing,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    final dynamic state = tester.state(find.byType(DanmakuLayer));
    final Duration beforeCorrection = state.clockForTest as Duration;

    // 位置流回报一个落后约 200ms 的位置，触发 300ms 线性补间。
    position.value = const Duration(milliseconds: 300);
    await tester.pump(const Duration(milliseconds: 300));
    final Duration atCompletion = state.clockForTest as Duration;
    await tester.pump(const Duration(milliseconds: 16));
    final Duration afterCompletion = state.clockForTest as Duration;

    expect(beforeCorrection, greaterThan(const Duration(milliseconds: 400)));
    // 修正完成后的下一帧只能继续前进，不能退回到 correction target 附近。
    expect(
      afterCompletion,
      greaterThanOrEqualTo(atCompletion - const Duration(milliseconds: 50)),
    );
  });

  testWidgets('同一时刻的弹幕不会强行叠轨，超出轨道数直接丢弃', (WidgetTester tester) async {
    final ValueNotifier<Duration> position = ValueNotifier<Duration>(
      Duration.zero,
    );
    final ValueNotifier<bool> playing = ValueNotifier<bool>(true);
    addTearDown(position.dispose);
    addTearDown(playing.dispose);

    final List<DanmakuCue> cues = List<DanmakuCue>.generate(
      20,
      (int i) => DanmakuCue(text: '弹幕 $i', offsetMs: 0),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 300,
            child: DanmakuLayer(
              cues: cues,
              position: position,
              playing: playing,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final dynamic state = tester.state(find.byType(DanmakuLayer));
    final int count = state.layoutCountForTest as int;
    final List<double> tops = state.layoutTopsForTest as List<double>;
    expect(count, lessThanOrEqualTo(5));
    expect(tops.toSet().length, tops.length);
  });

  testWidgets('超长弹幕会按可用宽度截断', (WidgetTester tester) async {
    final ValueNotifier<Duration> position = ValueNotifier<Duration>(
      Duration.zero,
    );
    final ValueNotifier<bool> playing = ValueNotifier<bool>(true);
    addTearDown(position.dispose);
    addTearDown(playing.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 300,
            child: DanmakuLayer(
              cues: <DanmakuCue>[DanmakuCue(text: '长' * 300, offsetMs: 0)],
              position: position,
              playing: playing,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final dynamic state = tester.state(find.byType(DanmakuLayer));
    final List<double> widths = state.layoutWidthsForTest as List<double>;
    expect(widths, isNotEmpty);
    expect(widths.single, lessThanOrEqualTo(400 * 0.75 + 1));
  });

  testWidgets('没有弹幕时不构建绘制层', (WidgetTester tester) async {
    final ValueNotifier<Duration> position = ValueNotifier<Duration>(
      Duration.zero,
    );
    final ValueNotifier<bool> playing = ValueNotifier<bool>(true);
    addTearDown(position.dispose);
    addTearDown(playing.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DanmakuLayer(
            cues: const <DanmakuCue>[],
            position: position,
            playing: playing,
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    // 只看弹幕层内部：Material/Scaffold 自己也有 CustomPaint。
    expect(
      find.descendant(
        of: find.byType(DanmakuLayer),
        matching: find.byType(CustomPaint),
      ),
      findsNothing,
    );
  });
}
