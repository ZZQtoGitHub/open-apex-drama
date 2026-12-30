part of 'player_screen.dart';

/// 同一次进度事件有三种精度：滑块用毫秒，文本用秒，读屏用整数百分比。
/// 控制层隐藏时，父级传入静止的时钟；重新显示需立刻从新时钟取值。
class _PlaybackTimeline extends StatefulWidget {
  const _PlaybackTimeline({
    required this.position,
    required this.total,
    required this.onSeek,
  });

  final ValueListenable<Duration> position;
  final Duration total;
  final ValueChanged<double> onSeek;

  @override
  State<_PlaybackTimeline> createState() => _PlaybackTimelineState();
}

class _PlaybackTimelineState extends State<_PlaybackTimeline> {
  static final _timeStyle = TextStyle(
    fontSize: 11,
    height: 1.2,
    color: Colors.white.withValues(alpha: 0.72),
  );

  final _seconds = ValueNotifier(0);
  final _percent = ValueNotifier(0);
  final _thumb = ValueNotifier(0.0);
  double? _dragPreview;

  @override
  void initState() {
    super.initState();
    widget.position.addListener(_sync);
    _sync();
  }

  @override
  void didUpdateWidget(_PlaybackTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.position != widget.position) {
      oldWidget.position.removeListener(_sync);
      widget.position.addListener(_sync);
    }
    _sync();
  }

  @override
  void dispose() {
    widget.position.removeListener(_sync);
    _seconds.dispose();
    _percent.dispose();
    _thumb.dispose();
    super.dispose();
  }

  void _sync() {
    final position = widget.position.value;
    final totalMs = widget.total.inMilliseconds;
    final fraction = totalMs > 0
        ? (position.inMilliseconds / totalMs).clamp(0.0, 1.0)
        : 0.0;
    _seconds.value = position.inSeconds;
    _percent.value = (fraction * 100).round();
    _thumb.value = _dragPreview ?? fraction;
  }

  // 拖动只预览，不覆盖真实时间和读屏进度。松手只 seek 一次（#142）。
  void _finishDrag({required bool commit}) {
    final preview = _dragPreview;
    if (preview == null) return;
    _dragPreview = null;
    _sync();
    if (commit) widget.onSeek(preview);
  }

  Widget _buildBar(BuildContext context, BoxConstraints constraints) {
    final width = constraints.maxWidth;
    double fractionAt(Offset point) => (point.dx / width).clamp(0.0, 1.0);
    void preview(Offset point) {
      if (width > 0) _thumb.value = _dragPreview = fractionAt(point);
    }

    return GestureDetector(
      key: const Key('player-progress-bar'),
      behavior: HitTestBehavior.opaque,
      onTapUp: (d) {
        if (width > 0) widget.onSeek(fractionAt(d.localPosition));
      },
      onHorizontalDragStart: (d) => preview(d.localPosition),
      onHorizontalDragUpdate: (d) => preview(d.localPosition),
      onHorizontalDragEnd: (_) => _finishDrag(commit: true),
      onHorizontalDragCancel: () => _finishDrag(commit: false),
      // 手势已经获胜后收到系统取消，Flutter 也可能走 dragEnd。先清预览，
      // 避免通知栏、来电等打断时把最后一次移动误当成松手。
      child: Listener(
        onPointerCancel: (_) => _finishDrag(commit: false),
        child: RepaintBoundary(
          child: CustomPaint(painter: _ProgressPainter(_thumb)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        ValueListenableBuilder<int>(
          valueListenable: _seconds,
          builder: (context, seconds, child) => Text(
            _formatDuration(Duration(seconds: seconds)),
            style: _timeStyle,
          ),
        ),
        Expanded(
          child: ValueListenableBuilder<int>(
            valueListenable: _percent,
            builder: (context, percent, bar) =>
                Semantics(label: '播放进度 $percent%', child: bar),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: SizedBox(
                height: 22,
                child: LayoutBuilder(builder: _buildBar),
              ),
            ),
          ),
        ),
        Text(_formatDuration(widget.total), style: _timeStyle),
      ],
    );
  }
}

/// 不改变布局尺寸。沿用原 2px 圆角轨道、8px 圆点、内描边和片尾裁切。
class _ProgressPainter extends CustomPainter {
  _ProgressPainter(this.position) : super(repaint: position);

  final ValueListenable<double> position;
  static final _track = Paint()..color = Colors.white.withValues(alpha: 0.24);
  static final _accent = Paint()..color = AppTokens.immersiveAccent;
  static final _outline = Paint()
    ..color = Colors.white.withValues(alpha: 0.85)
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    final played = size.width * position.value;
    RRect track(double width) => RRect.fromRectAndRadius(
      Rect.fromLTWH(0, y - 1, width, 2),
      const Radius.circular(1),
    );
    final center = Offset(played < 4 ? 4 : played, y);
    final clip = center.dx + 4 > size.width;
    if (clip) {
      canvas.save();
      canvas.clipRect(Offset.zero & size, doAntiAlias: false);
    }
    canvas.drawRRect(track(size.width), _track);
    canvas.drawRRect(track(played), _accent);
    canvas.drawCircle(center, 4, _accent);
    canvas.drawCircle(center, 3.5, _outline);
    if (clip) canvas.restore();
  }

  @override
  bool shouldRepaint(_ProgressPainter oldDelegate) =>
      position != oldDelegate.position;
}
