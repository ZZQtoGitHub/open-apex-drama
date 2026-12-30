part of 'danmaku_layer.dart';

/// 一条弹幕预排后的位置与已 layout 的文本。
class _CueLayout {
  _CueLayout({required this.cue, required this.painter, required this.top});

  final DanmakuCue cue;
  final TextPainter painter;
  final double top;

  double get width => painter.width;
}

/// 弹幕绘制器：滚动弹幕从右往左，顶部/底部弹幕水平居中停留。
class _DanmakuPainter extends CustomPainter {
  _DanmakuPainter(this.window) : super(repaint: window);

  final _CueWindow window;

  @override
  void paint(Canvas canvas, Size size) {
    if (window.layouts.isEmpty) return;
    final double ms = window.timeMs.toDouble();
    final double travelMs = window.scheduler.travelMs.toDouble();
    final bool fixed = window.scheduler.fixed;
    for (final layout in window.layouts) {
      final double start = layout.cue.offsetMs.toDouble();
      final double x;
      if (fixed) {
        // 顶部/底部弹幕水平居中，停留 travel 时长后消失。
        x = (size.width - layout.width) / 2;
      } else {
        final double progress = (ms - start) / travelMs;
        x = size.width - progress * (size.width + layout.width);
        if (x > size.width || x + layout.width < 0) {
          continue;
        }
      }
      layout.painter.paint(canvas, Offset(x, layout.top));
    }
  }

  @override
  bool shouldRepaint(covariant _DanmakuPainter oldDelegate) =>
      oldDelegate.window != window;
}
