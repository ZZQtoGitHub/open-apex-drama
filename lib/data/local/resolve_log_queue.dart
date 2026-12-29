import 'dart:io';

enum ResolveLogKind { ordinary, failure, retry, recovery }

/// Android 的临时取址日志。一次只写一批；慢盘时给排队日志留固定预算。
class ResolveLogQueue {
  ResolveLogQueue({Future<void> Function(String)? append})
      : _append = append ?? _write;

  static const int limit = 32;
  static const int _maxLineLength = 1024;
  final Future<void> Function(String) _append;
  final _pending = <({String line, ResolveLogKind kind})>[];
  int _dropped = 0;
  bool _writing = false;
  Future<void> _idle = Future<void>.value();

  Future<void> get idle => _idle;

  void add(String line, ResolveLogKind kind) {
    if (_pending.length >= limit) {
      int victim = _pending.indexWhere((e) => e.kind == ResolveLogKind.ordinary);
      _dropped++;
      if (victim < 0) {
        if (kind == ResolveLogKind.ordinary) return;
        // 全是关键事件时仅丢同类旧记录，确保每种都留有最新一条。
        final latest = <ResolveLogKind>{kind};
        for (int i = _pending.length - 1; i >= 0; i--) {
          if (!latest.add(_pending[i].kind)) victim = i;
        }
      }
      _pending.removeAt(victim);
    }
    final String text = line.length > _maxLineLength
        ? '${line.substring(0, _maxLineLength)}…'
        : line;
    _pending.add((line: text, kind: kind));
    if (!_writing) {
      _writing = true;
      _idle = _drain();
    }
  }

  Future<void> _drain() async {
    while (_pending.isNotEmpty) {
      final batch = StringBuffer();
      if (_dropped > 0) batch.writeln('resolve log dropped=$_dropped');
      _dropped = 0;
      for (final entry in _pending) {
        batch.writeln(entry.line);
      }
      _pending.clear();
      try {
        await _append(batch.toString());
      } catch (_) {
        // 临时目录不可写不能影响播放，也不能阻塞下一批日志。
      }
    }
    _writing = false;
  }

  static Future<void> _write(String batch) async {
    await File('${Directory.systemTemp.path}/apex-resolve.log').writeAsString(
      batch,
      mode: FileMode.append,
      flush: true,
    );
  }
}
