import 'dart:io';
import 'dart:typed_data';

import '../dlna/cenc/cenc_layout.dart';
import '../dlna/cenc/cenc_media.dart';
import '../dlna/mp4_range.dart';
import 'download_media.dart';

/// 下载任务被取消。
class DownloadCancelled implements Exception {
  const DownloadCancelled();
}

/// 下载目标没有可下载的流（HLS / DASH / 无密钥等）。
class DownloadUnsupported implements Exception {
  const DownloadUnsupported(this.reason);

  final String reason;

  @override
  String toString() => reason;
}

/// 下载进度快照：字节与总长（未知为 0）。
class DownloadProgress {
  const DownloadProgress({required this.bytes, required this.total});

  final int bytes;
  final int total;

  /// 0.0 ~ 1.0；总长未知时返回 0。
  double get fraction => total <= 0 ? 0 : (bytes / total).clamp(0.0, 1.0);
}

/// 一个分集的下载引擎：回源（官方 UA）→ 解密 → 原子落盘。
///
/// 产物是已解密的标准 MP4：
/// - 明文流直接流式转发写盘；
/// - CENC 加密流先按 Range 取 `moov` 建立解密布局，再按固定块下载，
///   每块 `CencLayout.apply` 就地解密后追加写盘（`apply` 对任意偏移与
///   跨样本边界的块都正确，与投屏转发用的是同一份实现）。
///
/// 写盘用 `.part` 中间名，全部成功后原子 rename，残留不会被视为成品。
class DownloadTask {
  DownloadTask({
    required this.media,
    required this.userAgent,
    required this.partFile,
    this.chunkSize = 1 << 20,
    HttpClient? client,
  }) : _clientFactory = client == null ? null : (() => client);

  final DownloadMedia media;
  final String userAgent;
  final File partFile;

  /// 分块大小：加密流按此切块逐块解密（必须能被 `apply` 处理任意边界，
  /// 该实现满足），同时限制单次内存占用。
  final int chunkSize;

  final HttpClient Function()? _clientFactory;

  HttpClient? _activeClient;
  // 同一任务内布局探测与下载串行取块，只由首个完整通过校验的 206 确定总长。
  int? _rangeTotal;
  bool _cancelled = false;
  bool _ran = false;

  /// 只关闭本任务持有的客户端：响应体停滞时也能退出，不必等下一块数据。
  void cancel() {
    _cancelled = true;
    _activeClient?.close(force: true);
    _activeClient = null;
  }

  /// 执行下载；[onProgress] 每 块 回调一次。成功返回成品文件。
  Future<File> run({void Function(DownloadProgress)? onProgress}) async {
    if (_ran) {
      throw StateError('同一个任务只能运行一次');
    }
    _ran = true;
    final HttpClient client = (_clientFactory ?? HttpClient.new)()
      ..connectionTimeout = const Duration(seconds: 10)
      ..idleTimeout = const Duration(seconds: 5)
      ..autoUncompress = false;
    _activeClient = client;
    try {
      _checkCancelled();
      final List<Uri> candidates = <Uri>[
        media.upstream,
        if (media.backupUpstream != null) media.backupUpstream!,
      ];
      await partFile.parent.create(recursive: true);
      if (media.encrypted) {
        await _runEncrypted(client, candidates, onProgress);
      } else {
        await _runPlain(client, candidates, onProgress);
      }
      _checkCancelled();
      final File done = File(_stripPart(partFile.path));
      try {
        await partFile.rename(done.path);
      } on FileSystemException {
        // Windows 上目标被占用等极端情况：内容已完整，保留 .part 也不安全，
        // 直接删除半成品并上抛。
        try {
          await partFile.delete();
        } catch (_) {}
        rethrow;
      }
      return done;
    } catch (error) {
      // 主动断开也可能报网络错误。取消或明文传输失败，等写端关闭后再删半成品。
      final bool cancelled = _cancelled || error is DownloadCancelled;
      if (!cancelled && (media.encrypted || error is! DownloadUnsupported)) {
        rethrow;
      }
      try {
        await partFile.delete();
      } catch (_) {}
      if (cancelled) {
        throw const DownloadCancelled();
      }
      rethrow;
    } finally {
      _activeClient?.close(force: true);
      _activeClient = null;
    }
  }

  /// 加密流：建布局后分块下载，逐块解密写盘。
  Future<void> _runEncrypted(
    HttpClient client,
    List<Uri> candidates,
    void Function(DownloadProgress)? onProgress,
  ) async {
    final RandomAccessFile out = await partFile.open(mode: FileMode.write);
    try {
      // 布局探测也从 0 开始读，解析器会复制 moov。仅复用与下载首块同范围
      // 的原始字节，避免默认块大小下再请求一遍；不跨任务、跨集缓存。
      RangeChunk? firstBlock;
      final CencLayout layout = await loadCencLayout(
        fetch: (int start, int end) => _rangeFetch(
          client,
          candidates,
          start,
          end,
          onFirstBlock: (RangeChunk chunk) => firstBlock = chunk,
        ),
        key: decodeContentKey(media.contentKeyHex),
      );
      _checkCancelled();
      final int total = layout.total;
      int position = 0;
      while (position < total) {
        final int end =
            (position + chunkSize < total ? position + chunkSize : total) - 1;
        final RangeChunk? cached = firstBlock;
        firstBlock = null;
        final Uint8List data = position == 0 &&
                cached != null &&
                cached.total == total &&
                cached.bytes.length == end + 1
            ? cached.bytes
            : (await _rangeFetch(client, candidates, position, end)).bytes;
        _checkCancelled();
        layout.apply(position, data);
        await out.writeFrom(data);
        position += data.length;
        onProgress?.call(DownloadProgress(bytes: position, total: total));
      }
    } finally {
      await out.close();
    }
  }

  /// 明文流：请求从 0 到文件末尾，兼容服务端忽略 Range 直接返回整包。
  Future<void> _runPlain(
    HttpClient client,
    List<Uri> candidates,
    void Function(DownloadProgress)? onProgress,
  ) async {
    final IOSink out = partFile.openWrite();
    try {
      int received = 0;
      int total = 0;
      int buffered = 0;
      try {
        // 主地址断流时不拼接备用源的内容，失败由 run 清理半成品。
        await for (final List<int> chunk
            in _openStream(client, candidates, (int t) {
          total = t;
        })) {
          _checkCancelled();
          if (total > 0 && chunk.length > total - received) {
            throw const HttpException('视频数据超出声明长度');
          }
          out.add(chunk);
          received += chunk.length;
          onProgress?.call(DownloadProgress(bytes: received, total: total));
          // 网速快于磁盘时给写端背压，避免 IOSink 一直堆到整集下载结束。
          buffered += chunk.length;
          if (buffered >= 1 << 20) {
            await out.flush();
            buffered = 0;
          }
        }
        await out.flush();
      } on DownloadCancelled {
        rethrow;
      } catch (error) {
        // 与加密路径的错误文案保持一致，不把 HttpException 原文甩给用户。
        throw DownloadUnsupported('无法连接视频服务器：$error');
      }
      // bytes=0- 要求完整视频。206 可能只返回前缀就正常结束；无总长的
      // 整包 200 仍可用，但至少要实际收到内容，不能把空文件发布为成品。
      if (received == 0 || (total > 0 && received != total)) {
        throw const DownloadUnsupported('视频数据不完整，请重新下载');
      }
    } finally {
      await out.close();
    }
  }

  Stream<List<int>> _openStream(
    HttpClient client,
    List<Uri> candidates,
    void Function(int total) onTotal,
  ) async* {
    Object? failure;
    for (final Uri uri in candidates) {
      final HttpClientResponse response;
      try {
        response = await _request(client, uri, 'bytes=0-');
        if (response.statusCode == HttpStatus.partialContent) {
          final range = _validatedRange(response, 0, null);
          if (range == null) {
            await response.listen((_) {}).cancel();
            throw const HttpException('视频服务器未返回完整范围');
          }
          onTotal(range.total);
        } else if (response.statusCode == HttpStatus.ok) {
          // 200 是整份资源，Content-Length 是全长，不是 Range 偏移。
          if (response.contentLength == 0) {
            await response.listen((_) {}).cancel();
            throw const HttpException('视频服务器返回了空数据');
          }
          onTotal(response.contentLength > 0 ? response.contentLength : 0);
        } else {
          final int status = response.statusCode;
          await response.listen((_) {}).cancel();
          throw HttpException('HTTP $status', uri: uri);
        }
      } on DownloadCancelled {
        rethrow;
      } catch (error) {
        failure = error;
        continue;
      }
      // 一旦开始写正文，断流必须整次失败，不能把备用源从头拼在后面。
      yield* response;
      return;
    }
    throw DownloadUnsupported('无法连接视频服务器：$failure');
  }

  Future<HttpClientResponse> _request(
    HttpClient client,
    Uri uri,
    String range,
  ) async {
    _checkCancelled();
    final HttpClientRequest request =
        await client.getUrl(uri).timeout(const Duration(seconds: 10));
    request.headers.set(HttpHeaders.userAgentHeader, userAgent);
    request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    request.headers.set(HttpHeaders.rangeHeader, range);
    final HttpClientResponse response =
        await request.close().timeout(const Duration(seconds: 30));
    return response;
  }

  Future<RangeChunk> _rangeFetch(
    HttpClient client,
    List<Uri> candidates,
    int start,
    int end, {
    void Function(RangeChunk)? onFirstBlock,
  }) async {
    Object? failure;
    for (final Uri uri in candidates) {
      try {
        final HttpClientResponse response =
            await _request(client, uri, 'bytes=$start-$end');
        if (response.statusCode != HttpStatus.partialContent) {
          final int status = response.statusCode;
          await response.listen((_) {}).cancel();
          throw HttpException('HTTP $status', uri: uri);
        }
        final range = _validatedRange(response, start, end);
        if (range == null || (_rangeTotal != null && range.total != _rangeTotal)) {
          await response.listen((_) {}).cancel();
          throw const HttpException('视频服务器返回的范围或总长不符');
        }
        final BytesBuilder buffer = BytesBuilder(copy: true);
        await for (final List<int> chunk in response) {
          _checkCancelled();
          if (buffer.length + chunk.length > range.length) {
            throw HttpException('视频服务器返回的数据超出了请求范围', uri: uri);
          }
          buffer.add(chunk);
        }
        if (buffer.length != range.length) {
          throw const HttpException('视频服务器返回的数据不完整');
        }
        final int total = range.total;
        _rangeTotal ??= total;
        final RangeChunk result = RangeChunk(buffer.takeBytes(), total);
        // 复用仍要求规范的首块响应头；合法但写法不同则独立请求下载首块。
        if (onFirstBlock != null &&
            start == 0 &&
            end == chunkSize - 1 &&
            response.headers.value(HttpHeaders.contentRangeHeader) ==
                'bytes 0-${result.bytes.length - 1}/$total') {
          onFirstBlock(result);
        }
        return result;
      } on DownloadCancelled {
        rethrow;
      } catch (error) {
        failure = error;
      }
    }
    throw DownloadUnsupported('无法连接视频服务器：$failure');
  }

  static final RegExp _contentRange = RegExp(
    r'^bytes[ \t]+([0-9]+)-([0-9]+)/([0-9]+)$',
    caseSensitive: false,
  );

  /// 206 的 Content-Length 只描述当前段，不能替代 Content-Range 的全长。
  /// 开放尾端（明文）和超出文件的探测窗口均应精确返回到文件末尾。
  static ({int total, int length})? _validatedRange(
    HttpClientResponse response,
    int start,
    int? requestedEnd,
  ) {
    final List<String>? values = response.headers[HttpHeaders.contentRangeHeader];
    if (values == null || values.length != 1) {
      return null;
    }
    final RegExpMatch? match = _contentRange.firstMatch(values.single.trim());
    if (match == null || int.tryParse(match[1]!) != start) {
      return null;
    }
    final int? total = int.tryParse(match[3]!);
    if (total == null || total <= start) {
      return null;
    }
    final int end = requestedEnd == null || requestedEnd >= total
        ? total - 1
        : requestedEnd;
    if (end < start || int.tryParse(match[2]!) != end) {
      return null;
    }
    final int length = end - start + 1;
    if (response.contentLength >= 0 && response.contentLength != length) {
      return null;
    }
    return (total: total, length: length);
  }

  void _checkCancelled() {
    if (_cancelled) {
      throw const DownloadCancelled();
    }
  }

  static String _stripPart(String path) {
    const String suffix = '.part';
    return path.endsWith(suffix)
        ? path.substring(0, path.length - suffix.length)
        : path;
  }
}
