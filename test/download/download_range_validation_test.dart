import 'dart:io';

import 'package:apexduanju/services/download/download_media.dart';
import 'package:apexduanju/services/download/download_task.dart';
import 'package:flutter_test/flutter_test.dart';

import '../dlna/cenc_test_support.dart';

void main() {
  late Directory root;
  late HttpServer server;
  late void Function(HttpRequest request) respond;
  late List<String> requests;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('apex_range_test');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    requests = <String>[];
    server.listen((HttpRequest request) async {
      requests.add(request.uri.path);
      respond(request);
      try {
        await request.response.close();
      } on SocketException {
        // 非法响应头会在正文到达前被客户端取消。
      }
    });
  });

  tearDown(() async {
    await server.close(force: true);
    await root.delete(recursive: true);
  });

  File output() => File('${root.path}${Platform.pathSeparator}video.mp4');

  DownloadTask task({
    bool backup = false,
    bool encrypted = false,
    int chunkSize = 1 << 20,
  }) {
    final Uri base = Uri.parse('http://127.0.0.1:${server.port}');
    return DownloadTask(
      media: DownloadMedia(
        upstream: base.resolve('/main'),
        backupUpstream: backup ? base.resolve('/backup') : null,
        contentKeyHex: encrypted ? '0' * 32 : '',
        definition: '720p',
      ),
      userAgent: 'test',
      partFile: File('${output().path}.part'),
      chunkSize: chunkSize,
    );
  }

  void partial(HttpResponse out, String? range, List<int> body) {
    out.statusCode = HttpStatus.partialContent;
    if (range != null) {
      out.headers.set(HttpHeaders.contentRangeHeader, range);
    }
    out.contentLength = body.length;
    out.add(body);
  }

  for (final String? header in <String?>[
    null,
    'bytes 0-2/*',
    'bytes 0-2/10',
    'bytes 1-3/4',
    'bytes 0-3/3',
    'bytes 0-3/4', // 声明 4 字节，实际 Content-Length 为 3。
  ]) {
    test('明文 206 拒绝缺失、未知总长或不完整的区间：$header', () async {
      respond = (request) => partial(request.response, header, <int>[1, 2, 3]);
      final DownloadTask download = task();
      await output().writeAsBytes(<int>[9]);
      await expectLater(download.run(), throwsA(isA<DownloadUnsupported>()));
      expect(await output().readAsBytes(), <int>[9]);
      expect(await download.partFile.exists(), isFalse);
    });
  }

  test('明文 206 坏头先换源，200 整包用 Content-Length 计进度', () async {
    respond = (request) {
      if (request.uri.path == '/main') {
        partial(request.response, 'bytes 0-1/*', <int>[7, 8]);
      } else {
        request.response
          ..contentLength = 3
          ..add(<int>[1, 2, 3]);
      }
    };
    DownloadProgress? last;
    final File file = await task(backup: true).run(onProgress: (p) => last = p);
    expect(requests, <String>['/main', '/backup']);
    expect(await file.readAsBytes(), <int>[1, 2, 3]);
    expect(last?.total, 3);
    expect(last?.fraction, 1);
  });

  test('明文 chunked 200 可接受非空整包，206 短正文即使没有 Content-Length 也失败', () async {
    respond = (request) {
      request.response.headers.chunkedTransferEncoding = true;
      request.response.add(<int>[1, 2, 3]);
    };
    final File done = await task().run();
    expect(await done.readAsBytes(), <int>[1, 2, 3]);
    respond = (request) {
      request.response.statusCode = HttpStatus.partialContent;
      request.response.headers
        ..chunkedTransferEncoding = true
        ..set(HttpHeaders.contentRangeHeader, 'bytes 0-3/4');
      request.response.add(<int>[7, 8]);
    };
    await expectLater(task().run(), throwsA(isA<DownloadUnsupported>()));
    expect(await done.readAsBytes(), <int>[1, 2, 3]);
  });

  test('明文 206 完整范围可保存，报告准确总长', () async {
    respond = (r) => partial(r.response, 'bytes 0-2/3', <int>[1, 2, 3]);
    DownloadProgress? last;
    final file = await task().run(onProgress: (p) => last = p);
    expect(await file.readAsBytes(), <int>[1, 2, 3]);
    expect(last?.total, 3);
    expect(last?.fraction, 1);
  });

  final List<int> key = List<int>.filled(16, 0);
  final int offset = cencTestFile(key, null).media;
  final sample = cencTestFile(
    key,
    null,
    chunkOffsets: <int>[offset, offset + 73 + 8],
  );
  final List<int> bytes = sample.file;
  for (final String unit in <String>['bytes', 'Bytes']) {
    test('小文件探测可到文件末尾，范围单位不区分大小写：$unit', () async {
      respond = (request) {
        partial(
          request.response,
          '$unit 0-${bytes.length - 1}/${bytes.length}',
          bytes,
        );
      };
      final File done = await task(encrypted: true).run();
      expect(await done.length(), bytes.length);
      expect((await done.readAsBytes()).sublist(offset), sample.plain);
      expect(requests, hasLength(2));
    });
  }

  for (final String defect in <String>['重复第一块', '总长变化', '区间不足', '正文不足']) {
    test('加密下载第二块$defect：不可写成成品', () async {
      respond = (request) {
        final String? range = request.headers.value(HttpHeaders.rangeHeader);
        final int total = bytes.length;
        if (range == 'bytes=0-1048575') {
          partial(request.response, 'bytes 0-${total - 1}/$total', bytes);
        } else if (range == 'bytes=0-63') {
          partial(request.response, 'bytes 0-63/$total', bytes.sublist(0, 64));
        } else if (range == 'bytes=64-127') {
          final String header = switch (defect) {
            '重复第一块' => 'bytes 0-63/$total',
            '总长变化' => 'bytes 64-127/${total + 1}',
            '区间不足' => 'bytes 64-95/$total',
            _ => 'bytes 64-127/$total',
          };
          if (defect == '正文不足') {
            request.response.statusCode = HttpStatus.partialContent;
            request.response.headers
              ..chunkedTransferEncoding = true
              ..set(HttpHeaders.contentRangeHeader, header);
            request.response.add(bytes.sublist(64, 96));
          } else {
            final int count = defect == '区间不足' ? 32 : 64;
            partial(request.response, header, bytes.sublist(0, count));
          }
        } else {
          request.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        }
      };
      await expectLater(
        task(encrypted: true, chunkSize: 64).run(),
        throwsA(isA<DownloadUnsupported>()),
      );
      expect(requests, hasLength(3));
      expect(await output().exists(), isFalse);
    });
  }
}
