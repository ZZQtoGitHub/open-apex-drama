import 'dart:ffi';

import 'package:ffi/ffi.dart';

typedef MeasuredCue = ({int offsetMs, double width});

/// One instance per layout, never per frame. A bounded batch lets Flutter
/// dispose dropped TextPainters without retaining an entire episode of them.
abstract class DanmakuScheduler {
  static const int batchSize = 64;
  static const bool rustEnabled = bool.fromEnvironment('APEX_RUST');

  factory DanmakuScheduler({
    required int lanes,
    required int travelMs,
    required double viewport,
    required bool fixed,
    bool rust = rustEnabled,
  }) {
    RangeError.checkValueInInterval(lanes, 1, 5, 'lanes');
    if (travelMs <= 0 || !viewport.isFinite || viewport < 0) {
      throw ArgumentError('Invalid danmaku layout');
    }
    return rust
        ? _RustScheduler(lanes, travelMs, viewport, fixed)
        : _DartScheduler(lanes, travelMs, viewport, fixed);
  }

  DanmakuScheduler._(this.lanes, this.travelMs, this.viewport, this.fixed);

  final int lanes;
  final int travelMs;
  final double viewport;
  final bool fixed;
  bool _disposed = false;

  /// Input must be chronological across all batches. -1 means no free lane.
  List<int> assign(List<MeasuredCue> cues) {
    if (_disposed) throw StateError('Disposed danmaku scheduler');
    RangeError.checkValueInInterval(cues.length, 0, batchSize, 'batch length');
    return _assign(cues);
  }

  List<int> _assign(List<MeasuredCue> cues);

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _release();
  }

  void _release() {}
}

// Original first-free-lane algorithm for other platforms and parity tests.
class _DartScheduler extends DanmakuScheduler {
  _DartScheduler(super.lanes, super.travelMs, super.viewport, super.fixed)
    : _last = List<MeasuredCue?>.filled(lanes, null),
      super._();

  final List<MeasuredCue?> _last;

  @override
  List<int> _assign(List<MeasuredCue> cues) => cues
      .map((cue) {
        if (!cue.width.isFinite || cue.width <= 0) return -1;
        for (int i = 0; i < lanes; i++) {
          final previous = _last[i];
          if (previous != null) {
            final elapsed = cue.offsetMs - previous.offsetMs;
            final wait = fixed
                ? travelMs
                : (previous.width + 24) *
                      travelMs /
                      (viewport + previous.width);
            if (elapsed < wait) continue;
          }
          _last[i] = cue;
          return i;
        }
        return -1;
      })
      .toList(growable: false);
}

// repr(C) Row in rust/src/lib.rs. Pass the actual stride to catch ABI drift.
final class _Row extends Struct {
  @Int64()
  external int offsetMs;
  @Double()
  external double width;
  @Int32()
  external int lane;
}

typedef _NativeSchedule = Int32 Function(
  Pointer<_Row>,
  Uint32,
  Uint32,
  Uint32,
  Int64,
  Double,
  Uint32,
);
typedef _Schedule = int Function(
  Pointer<_Row>,
  int,
  int,
  int,
  int,
  double,
  int,
);

class _RustScheduler extends DanmakuScheduler {
  _RustScheduler(super.lanes, super.travelMs, super.viewport, super.fixed)
    : _rows = calloc<_Row>(lanes + DanmakuScheduler.batchSize),
      super._();

  // CI uses an absolute path to the Linux host build. Android loads only
  // the packaged library; a Rust build must never silently use Dart instead.
  static const _library = String.fromEnvironment(
    'APEX_RUST_LIB',
    defaultValue: 'libapex_core.so',
  );
  static final _Schedule _schedule = DynamicLibrary.open(_library)
      .lookupFunction<_NativeSchedule, _Schedule>('apex_danmaku_schedule_v1');
  final Pointer<_Row> _rows;

  @override
  List<int> _assign(List<MeasuredCue> cues) {
    for (int i = 0; i < cues.length; i++) {
      _rows[lanes + i]
        ..offsetMs = cues[i].offsetMs
        ..width = cues[i].width;
    }
    final status = _schedule(
      _rows,
      sizeOf<_Row>(),
      lanes + cues.length,
      lanes,
      travelMs,
      viewport,
      fixed ? 1 : 0,
    );
    if (status != 0) throw StateError('Rust danmaku ABI rejected the batch');
    return List<int>.generate(
      cues.length,
      (i) => _rows[lanes + i].lane,
      growable: false,
    );
  }

  @override
  void _release() => calloc.free(_rows);
}
