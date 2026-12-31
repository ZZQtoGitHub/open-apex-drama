import 'dart:ffi';
import 'dart:io' show Platform;

import 'package:ffi/ffi.dart';

typedef MeasuredCue = ({int offsetMs, double width});

/// One instance per timeline. Only advance it when new cues become due.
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

  MeasuredCue? _previous(int lane);

  bool _free(int lane, int atMs) {
    final previous = _previous(lane);
    if (previous == null) return true;
    final wait = fixed
        ? travelMs
        : (previous.width + 24) * travelMs / (viewport + previous.width);
    return atMs - previous.offsetMs >= wait;
  }

  /// Availability depends only on the previous occupant, not on the new
  /// string. If k lanes are free now, the next k chronological inputs cannot
  /// exhaust them before their turn. Never measure a known overflow cue.
  int freeLanesAt(int atMs) {
    if (_disposed) throw StateError('Disposed danmaku scheduler');
    int free = 0;
    for (int i = 0; i < lanes; i++) {
      if (_free(i, atMs)) free++;
    }
    return free;
  }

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
  MeasuredCue? _previous(int lane) => _last[lane];

  @override
  List<int> _assign(List<MeasuredCue> cues) => cues
      .map((cue) {
        if (!cue.width.isFinite || cue.width <= 0) return -1;
        for (int i = 0; i < lanes; i++) {
          if (!_free(i, cue.offsetMs)) continue;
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

  // iOS links the core into Runner. Android loads the packaged .so and
  // host tests supply a library path. Never silently fall back to Dart.
  static const _library = String.fromEnvironment(
    'APEX_RUST_LIB',
    defaultValue: 'libapex_core.so',
  );
  static final _Schedule _schedule =
      (Platform.isIOS
              ? DynamicLibrary.process()
              : DynamicLibrary.open(_library))
          .lookupFunction<_NativeSchedule, _Schedule>(
            'apex_danmaku_schedule_v1',
          );
  final Pointer<_Row> _rows;

  @override
  MeasuredCue? _previous(int lane) {
    final row = _rows[lane];
    return row.width > 0 ? (offsetMs: row.offsetMs, width: row.width) : null;
  }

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
