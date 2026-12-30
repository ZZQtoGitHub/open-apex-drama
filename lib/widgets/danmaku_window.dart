part of 'danmaku_layer.dart';

/// Track decisions survive seeks; native paragraphs live only while visible.
/// Keeping the sorted prefix (including its tie order) makes a seek give the
/// same lanes as uninterrupted playback, even across chains of busy lanes.
class _CueWindow extends ChangeNotifier {
  _CueWindow(
    DanmakuLayer layer, {
    required this.size,
    required this.lineHeight,
    required int lanes,
  }) : cues = List<DanmakuCue>.of(layer.cues)
         ..sort((a, b) => a.offsetMs.compareTo(b.offsetMs)),
       bottom = layer.area == DanmakuArea.bottom,
       style = TextStyle(
         fontSize: layer.fontSize,
         height: 1.15,
         fontWeight: FontWeight.w600,
         color: Colors.white,
         shadows: const [Shadow(color: Color(0xCC000000), blurRadius: 3)],
       ),
       scheduler = DanmakuScheduler(
         lanes: lanes,
         travelMs: layer.travel.inMilliseconds,
         viewport: size.width,
         fixed: layer.area != DanmakuArea.scroll,
       );

  final Size size;
  final double lineHeight;
  final bool bottom;
  final TextStyle style;
  final List<DanmakuCue> cues;
  final DanmakuScheduler scheduler;
  final _accepted = <({DanmakuCue cue, double top})>[];
  final _live = <int, _CueLayout>{};
  final layouts = <_CueLayout>[];
  int _cursor = 0;
  int _first = 0;
  int _end = 0;
  int? nextChangeMs;
  int? _time;
  int get timeMs => _time!;
  bool get moving => !scheduler.fixed && layouts.isNotEmpty;
  int measurements = 0;

  TextPainter _measure(DanmakuCue cue) {
    final painter = TextPainter(
      text: TextSpan(text: cue.text, style: style),
      maxLines: 1,
      ellipsis: '…',
      textDirection: TextDirection.ltr,
    );
    try {
      painter.layout(maxWidth: size.width * 0.75);
      assert(() {
        measurements++;
        return true;
      }());
      return painter;
    } catch (_) {
      painter.dispose();
      rethrow;
    }
  }

  void _scheduleThrough(int ms) {
    while (_cursor < cues.length) {
      final first = cues[_cursor];
      final free = scheduler.freeLanesAt(first.offsetMs);
      // No text width can change the outcome. Skip even future overflows
      // now, so fixed mode doesn't wake up to reject each of them later.
      if (free == 0) {
        _cursor++;
        continue;
      }
      if (first.offsetMs > ms) return;
      final pending = <TextPainter?>[];
      final batch = <MeasuredCue>[];
      try {
        while (batch.length < free && _cursor + batch.length < cues.length) {
          final cue = cues[_cursor + batch.length];
          if (cue.offsetMs > ms) break;
          final painter = _measure(cue);
          pending.add(painter);
          batch.add((offsetMs: cue.offsetMs, width: painter.width));
        }
        final lanes = scheduler.assign(batch);
        for (int i = 0; i < lanes.length; i++) {
          final lane = lanes[i];
          if (lane < 0) continue; // Empty/zero-width text doesn't claim a lane.
          final cue = cues[_cursor + i];
          final top = bottom
              ? size.height - (lane + 1) * lineHeight - 2
              : lane * lineHeight + 2;
          if (cue.offsetMs >= ms - scheduler.travelMs) {
            _live[_accepted.length] = _CueLayout(
              cue: cue,
              painter: pending[i]!,
              top: top,
            );
            pending[i] = null; // Ownership moved to the active window.
          }
          _accepted.add((cue: cue, top: top));
        }
        _cursor += batch.length;
      } finally {
        for (final painter in pending) {
          painter?.dispose();
        }
      }
    }
  }

  int _lowerBound(int ms) {
    int lo = 0;
    int hi = _accepted.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (_accepted[mid].cue.offsetMs < ms) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  void advance(int ms) {
    final previous = _time;
    if (ms == previous) return;
    _time = ms;
    if (previous != null &&
        ms > previous &&
        (nextChangeMs == null || ms < nextChangeMs!)) {
      if (moving) notifyListeners();
      return;
    }
    _scheduleThrough(ms);
    final first = _lowerBound(ms - scheduler.travelMs);
    final end = _lowerBound(ms + 1);
    final changed = first != _first || end != _end;
    if (changed) {
      _live.removeWhere((index, item) {
        if (index >= first && index < end) return false;
        item.painter.dispose();
        return true;
      });
      layouts.clear();
      for (int i = first; i < end; i++) {
        final entry = _accepted[i];
        layouts.add(
          _live[i] ??= _CueLayout(
            cue: entry.cue,
            painter: _measure(entry.cue),
            top: entry.top,
          ),
        );
      }
      _first = first;
      _end = end;
    }
    int? next = end < _accepted.length
        ? _accepted[end].cue.offsetMs
        : _cursor < cues.length
        ? cues[_cursor].offsetMs
        : null;
    if (layouts.isNotEmpty) {
      // The original painter includes the final millisecond.
      final expires = layouts.first.cue.offsetMs + scheduler.travelMs + 1;
      if (next == null || expires < next) next = expires;
    }
    nextChangeMs = next;
    if (changed || moving) notifyListeners();
  }

  @override
  void dispose() {
    for (final item in _live.values) {
      item.painter.dispose();
    }
    scheduler.dispose();
    super.dispose();
  }
}
