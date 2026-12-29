# Android 手机端改动：Dart 静态一致性复核

## 结论

**阻断 0 项，高风险 0 项，建议 1 项。未发现可静态判定的编译级错误，不等于可编译；Dart/Flutter analyze 与测试未执行。**

## 范围与方法

- 分支 `perf/android-mobile`，基线 `baseline-2400da1`。合并 `git diff` 和 `git status --untracked-files=all` 的清单，覆盖全部 **32 个 Dart 文件**：已跟踪修改 27 个（lib 24、test 3），未跟踪新增 5 个（lib 1、test 4）。
- 逐文件读差异及新增源码，在 lib/test 反查声明、消费点、旧符号、构造参数、异步返回类型、替身覆盖及同名定义。仅审编译与接口契约，不复审性能方案、执行时序或实际测试结果。
- 轻量脚本核对 242 条本地 import、4 条 part/part of 路径，均存在；41 条 `dart:`、76 条外部包 import（10 个包，均在 `pubspec.yaml:12-57` 声明）另计。未见同文件重复引用或忽略注释、字符串后的括号失配。路径存在不证明包导出有效。
- `git diff --check` 与 `git diff --check baseline-2400da1` 均无输出，退出码 0。Git 不覆盖未跟踪文件；另查 5 个新增 Dart 文件，未见行尾空白或缺末尾换行。

## Findings

| 级别 | file:line | 问题 | 依据 | 建议修法 / 归属 |
| --- | --- | --- | --- | --- |
| 建议 | `test/ui_layout_check_test.dart:1267` | 注释仍写 `rankPageProvider([contentId, boardId])`，不是可执行调用。 | `lib/providers/data_providers.dart:146-156` 改为命名记录；`lib/screens/rank_screen.dart:30-66` 已按新类型调用。 | 测试维护者下次改该文件时换成命名记录示例，或仅写“切换榜单”；不阻断。 |

## 接口与测试交叉核对

以下行号指本次工作树；同段省略路径的行号沿用前一文件。

### 数据、日志与 Provider

- `lib/data/local/resolve_log_queue.dart:3-20` 定义四种 `ResolveLogKind`、可选异步 `append`、`add(String, ResolveLogKind)` 和 `Future<void> get idle`；`lib/data/repository/sdk_repositories.dart:944,988,994,1042-1055` 使用相同枚举与参数顺序。`test/perf/providers_data/store_log_test.dart:69-102` 传异步闭包、按 getter 等待 `queue.idle`。
- `test/perf/providers_data/store_log_test.dart:8-66` 提供 `WatchSnapshot` 六个必传字段；`copyWith`、历史编码、增删、清空及 `applySyncedData` 的两个列表、两个墓碑映射与 `lib/data/local/watch_store.dart:17-30,93-99,238-250,275,304-311,334-374,439-444,551` 一致。
- `lib/providers/data_providers.dart:86-143` 的 `_Window`、`_retain`、`_request<T>` 传递 `Future<T>` 与可选 `bool Function(T)`；榜单、联想、分集、详情和推荐流的类型分别见 149、172、257、268、332 行。`kDiscoverChannels` 的 `show` 导入对应 `lib/data/mappers.dart:13-18`。
- `test/perf/providers_data/window_test.dart:12-63,71-79,128-169` 的 `_Rank`、`_Catalog`、`_RecoveringFeed` 覆盖所用方法；榜单传命名记录，推荐流传 `HomeFeedKey`，未用成员由继承或 `noSuchMethod` 处理。对照 `lib/data/repository/repositories.dart:20-31,54,61-64`、`lib/models/catalog.dart:10-14,91-96`、`lib/models/series_detail.dart:27-35`。
- `lib/providers/data_providers.dart:184-202` 搜索两分支均返回 `Stream<SearchPage>`；仅在类型收窄为 `SdkCatalogRepository` 后传 `onPreview: pages.add`，与 `lib/data/repository/sdk_repositories.dart:112-117` 的额外可选命名参数一致，不要求修改基接口或 Mock。
- `lib/screens/search_screen.dart:371,710,776-808` 仍读联想值及 `AsyncValue<SearchPage>`。`test/perf/providers_data/repository_test.dart:120-143` 用 `c.listen(key, …)` 收后续值，`await c.read(key.future)` 取首值，最后 `sub.close()`；没有调用 provider 的 `.stream`，`pages.stream` 属于 `StreamController`。
- `test/perf/providers_data/repository_test.dart:11-111,146-169` 显式实现搜索、批量详情、季数、详情、推荐、发现及播放解析；`_Service.client`、`_Rotation.rotate<T>` 匹配 `lib/data/remote/openhongguo_service.dart:110,311-313`。仓库注入和实际调用见 `lib/data/repository/sdk_repositories.dart:51-57,119,218,271,446-454,547,715-728,924-930,967-970`。
- 分集与详情消费见 `lib/screens/drama_detail_screen.dart:67-124`、`lib/screens/player_screen.dart:3507-3513`、`test/player_auto_advance_edge_test.dart:281`；推荐流见 `lib/screens/home_screen.dart:69,131`、`lib/screens/watch_feed_screen.dart:729,1096-1145`、`test/net_error_diagnostics_test.dart:210,223`。`watch`、`listen`、`.future`、`invalidate`、覆盖回调与对应值类型相符。

### 下载

- `lib/providers/download_providers.dart:104-115,145-154,249-268` 保留单集 `enqueue`；批量 `enqueueAll(Drama, Iterable<EpisodeInfo>)` 接收 `lib/screens/drama_detail_screen.dart:838-856` 的 `List<EpisodeInfo>`；取消与完成均传字符串给 `_removeFromQueue`。`lib/screens/downloads_screen.dart:112-121,140-163` 的 `key`、`manager.refreshStore()` 有对应声明。
- `test/download/download_range_validation_test.dart:37-53,77-98,115-126,173-176` 的媒体参数、任务参数、进度属性和异常与 `lib/services/download/download_media.dart:5-16`、`lib/services/download/download_task.dart:15-32,45-55,77` 相符。成功路径等待 `Future<File>`，失败路径把未展开的 Future 交给 `await expectLater(..., throwsA(...))`。
- 测试夹具 `test/dlna/cenc_test_support.dart:9-16` 提供 `chunkOffsets` 与 `.media/.file/.plain`。`lib/services/download/download_task.dart:143-165,225-236,283-300,344-373` 的取块回调匹配 `lib/services/dlna/mp4_range.dart:4-12`；范围校验返回的可空记录经判空后读取 `total/length`。`lib/services/download/download_store.dart:139-169` 的 `writeMeta` 仍返回 `Future<void>`，调用方见 `lib/providers/download_providers.dart:205-212`。

### 播放器与弹幕

- `test/player_stall_recovery_test.dart:169-205` 和 `test/player_progress_drag_test.dart:89-108` 均在 `ProviderScope` 覆盖仓库，直接构造 `PlayerScreen(drama: …, environment: PlayerEnvironment(now: …, platformPlayerFactory: …))`，不是给页面传工厂。声明与调用见 `lib/screens/player_screen.dart:145-164,1423-1435`、`lib/player/player_environment.dart:219-234,255-263`。
- `test/support/fake_clock.dart:8` 返回 `DateTime`；`test/support/fake_platform_player.dart:10-17,28-45,54-79,90-96,131-135` 继承 `PlatformPlayer`，符合工厂返回类型。新增子类的事件、`dispose` 及替身仓库见 `test/player_stall_recovery_test.dart:26-78`、`test/player_progress_drag_test.dart:15-20`；`lib/data/repository/mock_repositories.dart:272-303` 的 `resolveForPlayback` 转调可覆盖的 `resolve`。
- `lib/screens/player_screen.dart:476-480,1534-1564,1576-1588,1983-1999,2453-2459,4874-4885`：`_bootToken` 为 `int`，`_mainDisposal` 为 `Future<void>?`；重建处按 `(Player, int)` 等待 `_retireMain`、检查 `_detachRetiredMain` 的布尔值，`_tryBuildMain` 的 `expectPlaying` 均已提供。
- 同文件 1898-1982、2176-2184、2487-2492、4666-4674：两处 `_listenOpenError` 都传入 `token/bundle/stream/playWhenReady`，提升处先判非空；`resumeFrom` 有回落值，`_boot` 接收 `isRecovery`。1917、5634、6183 行的无参 `_retryFromError` 可作 `VoidCallback`。
- 同文件 462、5771-5776、6686-6717、6765-6790、7173 行：唯一 `_PlaybackProgress` 调用已传 `ValueNotifier<Duration>` 给 `ValueListenable<Duration>`，进度语义和键与 `test/player_progress_drag_test.dart:78,114-148` 一致。`const BoxDecoration` 的颜色与圆角均为常量（`lib/theme/app_colors.dart:252`、`lib/screens/player_screen.dart:7138,7206-7209`）。
- `test/danmaku_layer_test.dart:218-256` 的常量弹幕、位置与播放通知器匹配 `lib/models/danmaku_cue.dart:9`、`lib/widgets/danmaku_layer.dart:19-37`；动态读取的 `clockForTest` 在 137 行返回 `Duration`。同库 `lib/widgets/danmaku_layer_painter.dart:1-8,31-34` 提供布局字段及 `TextPainter`。

### 其余改动与删除符号

- `lib/app_state/appearance.dart:11-25`、`lib/main.dart:101-111,140-145` 的加载返回类型、诊断调用与 `lib/services/runtime_config.dart:126,186,211-229,249-264`、`lib/services/diagnostic_log.dart:38` 对齐。`lib/screens/app_shell.dart:240-278,309` 的槽位方法返回 `List<Widget>`；`lib/screens/watch_feed_screen.dart:141,274-297,918-931,1150` 的节点和列表类型一致。
- `lib/providers/sync_providers.dart:174-181,219-237` 的 `http.Client`、`WebDavClient` 和两种 Future 返回类型匹配 `lib/services/webdav_client.dart:138-144,233`、`lib/services/watch_sync_service.dart:47-61`。`lib/providers/watch_providers.dart:108` 的收藏键仍为字符串，消费处为 `lib/screens/drama_detail_screen.dart:105`、`lib/screens/player_screen.dart:5145`。
- `lib/services/dlna/cast_controller_poll.dart:220-221` 可访问同库 `lib/services/dlna/cast_controller.dart:11,60` 的可空计时器。`lib/services/update_service.dart:119-167,479-486` 中局部变量先声明后用；`lib/services/update_download_race.dart:189-192,216`、`lib/services/update_mirror_probe.dart:190-201`、`lib/services/update_stall_watch.dart:10-49` 的响应、定时回调与公开签名相符。
- 全仓未见 `_primeSeasonCounts`、`_channelValue`、`_signerField`、`_initialIds`、`_danmakuEpisodeId`、`_downloadDoneNow`、`_downloadLabelNow` 残留引用。下载任务移除的 `_totalOf` 在投屏库有独立声明与调用（`lib/services/dlna/cast_proxy_upstream.dart:55`、`lib/services/dlna/cast_proxy.dart:161`），并非漏改。

## 未能静态确认项（需 CI 验证）

- 仓库内无依赖源码可逐一核验。`pubspec.lock:222-229,620-627` 锁定 Riverpod 3.5.0；需由 CI 确认 `autoDispose.family`、`retry`、`StreamProvider.future`、容器 `pump/exists` 和异步回调类型推断，尤其 `test/perf/providers_data/window_test.dart:68-117`。
- `pubspec.lock:392-400,483-491` 的 media_kit 与 openhongguo 为 Git 依赖。现有 `test/player_diagnostics_test.dart:35-40`、`test/sdk_repository_cache_test.dart:39-123,595` 提供同形用例，但不能证明全部导出或构造参数，尤其 `test/perf/providers_data/repository_test.dart:37` 的 `Series(relatedAlbumId: …)`；同样需 CI 核验 Flutter 的 `Semantics.properties.label`、动态 getter 和测试断言。
- 对应门禁：`.github/workflows/ci.yml:20,35-41`（Flutter 3.47.9，解析依赖后执行 `flutter analyze` 与 `flutter test`）。本次未安装工具链、未构建、未运行上述命令。
