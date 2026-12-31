import 'dart:convert';
import 'dart:ui' as ui;

import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/app_shell.dart';
import 'package:apexduanju/services/heic_thumbnail_cache.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _compareOnly = bool.fromEnvironment('CACHE_COMPARE_ONLY');
const _mib = 1024 * 1024;

class _Thumbnails extends HeicThumbnailCache {
  int trims = 0;

  @override
  void trimMemory() {
    trims++;
    super.trimMemory();
  }
}

Future<void> _mount(WidgetTester tester, TargetPlatform platform) async {
  debugDefaultTargetPlatformOverride = platform;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
        playbackRepositoryProvider.overrideWithValue(MockPlaybackRepository()),
        rankRepositoryProvider.overrideWithValue(MockRankRepository()),
      ],
      child: MaterialApp(theme: AppTheme.light, home: const AppShell()),
    ),
  );
  await tester.pump(const Duration(seconds: 1));
  await tester.pumpAndSettle();
}

// A separate raster per key, not 144 references to one shared image. Measure
// the real Flutter LRU, not process RSS, GPU allocations or phone frame time.
Future<ui.Image> _poster(int index, int width, int height) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawColor(Color(0xff102030 + index), BlendMode.src);
  final picture = recorder.endRecording();
  try {
    return await picture.toImage(width, height);
  } finally {
    picture.dispose();
  }
}

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('mobile poster working set: ${platform.name}', (tester) async {
      final cache = imageCache;
      final original = cache.maximumSizeBytes;
      final previous = HeicThumbnailCache.instance;
      final thumbs = _Thumbnails();
      HeicThumbnailCache.instance = thumbs;
      addTearDown(() => HeicThumbnailCache.instance = previous);
      final lifecycle = tester.binding.handleAppLifecycleStateChanged;
      lifecycle(AppLifecycleState.resumed);
      await _mount(tester, platform);
      cache.clear();
      final width = platform == TargetPlatform.android ? 384 : 512;
      final height = width * 3 ~/ 2;
      const count = 144;
      final listener = ImageStreamListener((info, _) => info.dispose());
      late ImageStreamCompleter visible;
      for (int i = 0; i < count; i++) {
        final image = (await tester.runAsync(() => _poster(i, width, height)))!;
        final stream = cache.putIfAbsent(
          i,
          () => OneFrameImageStreamCompleter(
            Future.value(ImageInfo(image: image)),
          ),
        )!;
        if (i == 0) {
          visible = stream;
          visible.addListener(listener);
        }
        if (i % 12 == 11) await tester.pump();
      }
      final foreground = cache.currentSizeBytes;
      expect(foreground, cache.currentSize * width * height * 4);
      int hits(int n) => List.generate(
        n,
        (i) => count - i - 1,
      ).where((i) => cache.statusForKey(i).keepAlive).length;
      expect(hits(24), 24);
      lifecycle(AppLifecycleState.inactive);
      expect(cache.currentSizeBytes, foreground);
      expect(thumbs.trims, 0);
      lifecycle(AppLifecycleState.hidden);
      lifecycle(AppLifecycleState.paused);
      final background = cache.currentSizeBytes;
      lifecycle(AppLifecycleState.hidden);
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.resumed);
      await tester.pump();
      expect(cache.currentSizeBytes, background);
      expect(hits(8), 8);
      expect(cache.statusForKey(0).live, isTrue);
      expect(
        cache.putIfAbsent(0, () => fail('visible image reloaded')),
        same(visible),
      );
      visible.removeListener(listener);
      final metrics = <String, int>{
        'images': count,
        'width': width,
        'height': height,
        'foreground': foreground,
        'background': background,
        'thumbnailTrims': thumbs.trims,
      };
      debugPrintSynchronously('METRIC ${platform.name} ${jsonEncode(metrics)}');
      if (!_compareOnly) {
        expect(foreground, inInclusiveRange(46 * _mib, 48 * _mib));
        expect(background, lessThanOrEqualTo(12 * _mib));
        expect(thumbs.trims, 1);
        expect(cache.maximumSizeBytes, 48 * _mib);
      }
      tester.binding.handleMemoryPressure();
      expect(cache.currentSizeBytes, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(cache.maximumSizeBytes, original);
      debugDefaultTargetPlatformOverride = null;
    });
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.linux]) {
    testWidgets('respect existing image limits: ${platform.name}', (
      tester,
    ) async {
      final original = imageCache.maximumSizeBytes;
      addTearDown(() => imageCache.maximumSizeBytes = original);
      final limit = platform == TargetPlatform.android ? 6 * _mib : original;
      imageCache.maximumSizeBytes = limit;
      final lifecycle = tester.binding.handleAppLifecycleStateChanged;
      lifecycle(AppLifecycleState.paused);
      await _mount(tester, platform);
      expect(imageCache.maximumSizeBytes, limit);
      lifecycle(AppLifecycleState.resumed);
      expect(imageCache.maximumSizeBytes, limit);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(imageCache.maximumSizeBytes, limit);
      debugDefaultTargetPlatformOverride = null;
    });
  }
}
