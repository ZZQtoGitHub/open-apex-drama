import 'dart:async';
import 'dart:io';

/// 无进度计时：每收到一块数据就重置空闲时长——只有「连续
/// [timeout] 收不到任何字节」才算卡死。
///
/// 不要改回 `Timer.periodic`：那会退化成「整体下载必须在 timeout 内完成」，
/// 慢速或大包一律被掐断（issue #114）。
class StallWatch {
  StallWatch(this._timeout, this._done);

  final Duration _timeout;

  /// 超时后被置为失败的 completer。
  final Completer<void> _done;

  final Stopwatch _idle = Stopwatch();
  Timer? _timer;

  /// 收到数据只重置单调时钟，不为每个网络小块取消并重建计时器。
  void touch() {
    if (_done.isCompleted) {
      return;
    }
    _idle
      ..reset()
      ..start();
    _timer ??= Timer(_timeout, _check);
  }

  void _check() {
    _timer = null;
    if (_done.isCompleted) {
      return;
    }
    final Duration remaining = _timeout - _idle.elapsed;
    if (remaining > Duration.zero) {
      // Timer 为毫秒精度，向上取整，避免不足一毫秒时零延迟反复唤醒。
      final int ms = (remaining.inMicroseconds + 999) ~/ 1000;
      _timer = Timer(Duration(milliseconds: ms), _check);
      return;
    }
    _done.completeError(const SocketException('download stalled'));
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
    _idle.stop();
  }
}
