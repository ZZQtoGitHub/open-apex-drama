import 'dart:async';

import 'package:apexduanju/data/remote/openhongguo_service.dart';
import 'package:apexduanju/data/repository/sdk_repositories.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openhongguo/openhongguo.dart';

class _Client implements OpenhongguoClient {
  int resolutions = 0;

  @override
  Future<PlaybackResult> resolvePlayback(String episodeId, {String channel = ''}) async {
    resolutions++;
    return PlaybackResult(
      playback: Playback(
        episodeId: episodeId,
        streams: [
          VideoStream(
            definition: '720p',
            url: 'https://example.invalid/$resolutions',
            height: 720,
            codec: resolutions <= 2 ? 'bytevc2' : 'h264',
          ),
        ],
      ),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Service implements OpenhongguoService {
  _Service(this.stub);
  final _Client stub;

  @override
  Future<OpenhongguoClient> client() async => stub;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Rotation implements DeviceRotation {
  _Rotation(this.client);
  final _Client client;
  final started = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<T?> rotate<T>(Future<T?> Function(OpenhongguoClient) verify) async {
    started.complete();
    await resume.future;
    return verify(client);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

void main() {
  test('设备轮换迟到：旧调用仍收结果，但不得覆盖 invalidate 后的新缓存', () async {
    final client = _Client();
    final rotation = _Rotation(client);
    final repo = SdkPlaybackRepository(service: _Service(client), rotation: rotation);
    final old = repo.resolveForPlayback('ep');
    await rotation.started.future;
    repo.invalidate('ep');
    final fresh = await repo.resolve('ep');
    rotation.resume.complete();
    expect((await old).streams.first.url, endsWith('/4'));
    expect(await repo.resolve('ep'), same(fresh));
    expect(client.resolutions, 4);
  });
}
