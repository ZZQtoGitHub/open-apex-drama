import 'dart:math';

import 'package:apexduanju/player/danmaku_scheduler.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  DanmakuScheduler make({bool fixed = false}) =>
      DanmakuScheduler(lanes: 1, travelMs: 8000, viewport: 324, fixed: fixed);

  test(
    'scrolling clearance uses the previous accepted width across batches',
    () {
      final scheduler = make();
      addTearDown(scheduler.dispose);
      expect(scheduler.assign([(offsetMs: 0, width: 76.0)]), [0]);
      expect(
        scheduler.assign([
          (offsetMs: 1999, width: 2.0),
          (offsetMs: 2000, width: 100.0),
        ]),
        [-1, 0],
      );
    },
  );

  test(
    'two layouts have independent state; zero width never claims a lane',
    () {
      final first = make(fixed: true);
      final second = make(fixed: true);
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      expect(first.assign([]), isEmpty);
      expect(
        first.assign([
          (offsetMs: 0, width: 0.0),
          (offsetMs: 0, width: 10.0),
          (offsetMs: 7999, width: 10.0),
          (offsetMs: 8000, width: 10.0),
        ]),
        [-1, 0, -1, 0],
      );
      expect(second.assign([(offsetMs: 1, width: 5.0)]), [0]);
    },
  );

  test('rejects oversized batches and use after dispose', () {
    final scheduler = make();
    final large = List<MeasuredCue>.filled(65, (offsetMs: 0, width: 8.0));
    expect(() => scheduler.assign(large), throwsRangeError);
    scheduler.dispose();
    scheduler.dispose();
    expect(() => scheduler.assign([]), throwsStateError);
  });

  if (DanmakuScheduler.rustEnabled) {
    test(
      'Rust FFI matches Dart for 20,480 cues across modes and lane counts',
      () {
        final random = Random(1852);
        for (final fixed in [false, true]) {
          for (int lanes = 1; lanes <= 5; lanes++) {
            final viewport = random.nextDouble() * 900 + 120;
            final travel = 2000 + random.nextInt(7000);
            DanmakuScheduler create(bool rust) => DanmakuScheduler(
              lanes: lanes,
              travelMs: travel,
              viewport: viewport,
              fixed: fixed,
              rust: rust,
            );
            final native = create(true);
            final dart = create(false);
            addTearDown(native.dispose);
            addTearDown(dart.dispose);
            int offset = 0;
            for (int batch = 0; batch < 32; batch++) {
              final cues = List<MeasuredCue>.generate(64, (i) {
                if (i % 7 != 0) offset += random.nextInt(1100);
                return (
                  offsetMs: offset,
                  width: i % 19 == 0
                      ? 0.0
                      : random.nextDouble() * viewport * 0.75,
                );
              });
              expect(
                native.assign(cues),
                dart.assign(cues),
                reason: 'fixed=$fixed lanes=$lanes batch=$batch',
              );
            }
          }
        }
      },
    );
  }
}
