# ApexDrama 架构与 Android 手机性能边界

> 适用分支：`perf/android-mobile`；基线：`baseline-2400da1`。本文描述当前工作树，不代表基线。交付工作树已跟踪变更为 24 个 Dart 生产文件 + 4 个测试文件（1840 插入 / 744 删除），另新增 1 个生产文件与 4 个测试文件（详见 `docs/perf/index.md` 与 `docs/perf/delivery.md`）；涉及段落标注 **本次优化改动**。目标平台是 Android 手机；其它平台差异见末节。

## 1. 分层与依赖方向

```text
screens/widgets
    │  只依赖域模型、provider、app_state
    ▼
providers（Riverpod：异步请求、队列、同步）
    │
    ▼
data/repository/repositories.dart（接口/域模型边界）
    ├── sdk_repositories.dart ──▶ remote/openhongguo_service.dart ──▶ openhongguo SDK
    └── mock_repositories.dart（测试/开发替身）

本地支撑：data/local/watch_store.dart（SharedPreferences/内存降级）
转换边界：data/mappers.dart（SDK 类型 → 域模型）
```

- 依赖只能向下：UI 不直接 import SDK；SDK 类型只应出现在 `data/remote/`、`sdk_repositories.dart` 与 mapper（`lib/data/mappers.dart:1-18,37-79,140-176`）。
- Repository 接口是替换 SDK/Mock 的唯一契约（`lib/data/repository/repositories.dart:14-90`）；禁止 repository 反向依赖 screens/widgets，禁止 provider 绕过 repository 直接调用 SDK。
- 播放器、下载、DLNA 是 services/player 侧的基础设施；screens 通过 provider/控制器使用，不把平台 MethodChannel 扩散到页面。

## 2. 两套状态体系

| 体系 | 所属与职责 | 新代码放置 |
|---|---|---|
| `app_state` | 顶层 `ValueNotifier` + `SharedPreferences`，保存主题、播放/弹幕/投屏偏好等；启动前加载，UI 用 `ValueListenableBuilder`。典型：`appearance.dart:5-30`、`playback_prefs.dart:12-19,169-226`、`danmaku_prefs.dart:7,77-87`、`cast_prefs.dart:12-44`。 | 新增“用户偏好”沿用文件内 load/save、顶层 notifier；不要把异步列表/请求状态塞进这里。 |
| Riverpod | provider/family、异步请求、观看记录派生、下载队列、WebDAV 同步与 SDK/Mock 选择（`data_providers.dart:22-81`、`watch_providers.dart:16-116`）。 | 新业务数据、远端请求、生命周期/错误/刷新状态放 provider；持久化细节放 store/repository。 |

`RuntimeConfig` 不在 `app_state`，实际是 `lib/services/runtime_config.dart:80-203`；它是缓存配置服务，不能当作普通用户偏好。

## 3. 启动链路与壳

1. `main()` 从 `lib/main.dart:44` 开始，先 `WidgetsFlutterBinding.ensureInitialized()`（:45）。
2. 仅 Windows/macOS/Linux 调 `windowManager.ensureInitialized()`（:62-64）；`MediaKit.ensureInitialized()` 在 try/catch 中降级（:65-73）。Android 不得调用桌面 window channel。
3. `runApp` 前顺序 IO（:79-96）：appearance、profile、playback/boss-key、Surface 兼容探测/应用、danmaku、feed、search history、privacy、cast、category、download、TV、update channel 偏好；这些 SharedPreferences 读取会推迟首帧。`RuntimeConfig.applyCached()` 及 SDK 可用性处理在 :97-112。
4. `ProviderScope` 包 `ApexApp` 后 `runApp`（:113-127）；`ApexApp` 用 appearance notifier 选主题，并在 builder 中包 Foldable/rotation/focus scope（`lib/app.dart:13-53`）。Android rotateInsets gate 是 `!kIsWeb && defaultTargetPlatform == android`（`lib/app.dart:42-49`）。
5. **本次优化改动**：`AppShell` 初始只把 Tab 0 标为 visited（`lib/screens/app_shell.dart:46-60`），按访问创建页面槽（:237-280），再以 `IndexedStack` 保活（:301-310）；宽度 720 以上用侧栏，否则底部导航（:303-361）。WebDAV controller 在壳中常驻 watch（:286-290）。壳的 post-frame channel guide/update/sync 与生命周期在 :88-150、:132-150。
6. TV 探测在 `runApp` 后异步执行（`lib/main.dart:128-130`）；因此首帧前没有等待 TV 原生查询，但偏好与 Surface 兼容仍在首帧前。

## 4. 数据层、family 与缓存

- `dataModeProvider` 按 SDK/Mock 提供 `CatalogRepository`、`PlaybackRepository`、`RankRepository`（`lib/providers/data_providers.dart:22-81`）；`OpenhongguoService` 是单例并负责客户端创建/轮换（`lib/data/remote/openhongguo_service.dart:13-20,97-202`）。
- **本次优化改动**：`_Window` 以 ProviderContainer 隔离 FIFO/TTL 保留窗口（`lib/providers/data_providers.dart:84-124`）：suggest 16/30s、search 8/5m、rank 16/5m、detail 40/10m、episodes 20/10m、feedPage 8/5m。`_request` 对 in-flight keepAlive，成功后才进入窗口（:126-143）。
- family 键：rank 用 `RankPageKey`（:145-164）；suggest/search 用字符串（:171-202）；episodes/detail 用 `seriesId`（:256-274）；首页用 `HomeFeedKey(channelLabel,cursor)`（:285-310）。多数请求 `autoDispose`，非空结果/首屏固定频道才 keepAlive（:332-347）。
- Repository 缓存：详情 TTL 10 分钟（`sdk_repositories.dart:407,498`）；分集 TTL 10 分钟、页/条目限制 20（:755-817）；播放 `resolve` 按 `episodeId` 缓存，`resolveForPlayback` 复用并在必要时刷新，失效入口 `invalidate`（`repositories.dart:67-90`、`sdk_repositories.dart:879-959`）；播放缓存 FIFO 上限 128（:735-738,953-959）；季数探测缓存 FIFO 上限 256、失败冷却 10 分钟（:191-197,276-288）；解析退避 1/3/6 秒（:843-850）。
- `WatchStore` 把 history/favorites 共用 SharedPreferences JSON，读取超时后内存降级（`lib/data/local/watch_store.dart:225-318`），写入、合并与 tombstone 在 :334-503；只保存最小观看元数据，不持久化易过期签名封面 URL。

## 5. 播放器与弹幕

- `PlayerEnvironment.createPlayer` 创建 `Player`、真机 `VideoController` 与 `PlayerProbe`，失败会释放已创建 Player（`lib/player/player_environment.dart:203-319`）。`player_screen.dart` 只保留结构入口：`part` 在 :58，主状态字段/预加载字段在 :227-342。
- `initState` 负责接入生命周期与监听（`lib/screens/player_screen.dart:1296-1381`）；`_buildPlayer` 负责重建时停止并释放旧实例（:1414-1491）；`dispose` 先停生命周期、投屏、预加载和订阅，再 stop/dispose 主播放器（:1600-1697）。
- `_boot` 链路为 episodes → resolve/本地文件 → UA/key → open → 等 duration → seek/play → 弹幕/预取（:1873-2281）；token/ownership 防止旧异步覆盖（:1906-1919），已下载文件可跳过 resolve（:1993-1998），open 后等待时长再 seek（:2161-2174）。
- 输出分支（`lib/player/video_output.dart:38-91`）：Android `mediacodec_embed + mediacodec`；桌面 `texture`；iOS/macOS/Windows 的硬件加速策略另行配置。所有 CDN 请求带 `kCdnUserAgent`（:4-11）。
- `PlaybackRecovery` 每会话最多 backup→refresh→stop 各一次（`playback_recovery.dart:10-34`）；`PlaybackHealth` 在 playing、前台且位置 20 秒不变时判定停滞（`playback_health.dart:3-28`）。
- **本次优化改动**：Android 预加载只做解析与片头首帧等待，桌面可建立第二 Player，失败回退冷开流（`player_screen.dart:4333-4539`）。弹幕 Ticker 随暂停停止并释放 TextPainter（`lib/widgets/danmaku_layer.dart:115-215`），位置补间/重排在 :217-431；Painter 对 offset 排序并二分可见时间窗口（`danmaku_layer_painter.dart:22-87`）。

## 6. 设备判定与平台差异

项目缺少统一“Android 手机” gate。现有判据是分散的：`Platform.isAndroid`（`lib/data/remote/openhongguo_service.dart:141`、`lib/data/repository/sdk_repositories.dart:1054` 及安装/更新服务）、`defaultTargetPlatform`（`app.dart:42-49`、`video_output.dart:47-51`、player）、`kIsWeb`、`shortestSide < 600` 的手机判定（`player_screen.dart:812-824`）、AppShell 的 720 宽断点与 `FocusManager` 传统高亮/遥控判定（`app_shell.dart:42-44,77-86`）、原生 Leanback OR UiMode TV（`device_profile.dart:5-11,138-151`）、ABI 选择 arm64→armv7（:13-48）、键盘/遥控箭头与 Surface compatibility（:50-136）。本次优化在不同位置仍各用原判据：

- **本次优化改动** `player_screen.dart:812-824,2737,4217,4346` 以 `defaultTargetPlatform == android` 与 `shortestSide < 600` 区分手机/平板；不是统一 Android 手机判断。
- **本次优化改动** `lib/screens/app_shell.dart:42-44,77-86,303-361` 以 720 宽度和 `FocusManager` 传统高亮模式选择导航/遥控行为；它同样不是 Android 手机判据。
- `video_output.dart:47-51` 仅按 `defaultTargetPlatform` 选 embed/texture；`main.dart:62-64` 仅按 `Platform.isWindows/MacOS/Linux` 做桌面 gate。
- Android 手机走 embed；Android TV 仍可能命中 Android 分支，TV 体验另靠 native TV 判据、焦点与遥控。Windows/Linux/macOS 走桌面壳/texture；iOS 受 Foldable gate 与 DLNA 组播授权限制；Linux 的 WebDAV provider 不支持（`sync_providers.dart:64-65`）。共享 Dart 文件（`lib/providers/*.dart`、`lib/data/repository/*.dart`、`lib/data/mappers.dart`、`lib/data/local/watch_store.dart`、`lib/widgets/danmaku_layer*.dart`、`lib/services/download/*.dart`、`lib/services/update_*.dart`、`lib/services/net_diagnostics.dart`、`lib/services/dlna/*.dart`）改动会影响 Android、Windows、macOS、Linux、iOS；平台分支仍以各自 gate 为准。

## 7. 下载、存储与服务边界

- 下载根目录由 `DownloadPaths`/`DownloadStore` 管理（`lib/services/download/download_store.dart:9-46`），成品按 `<root>/ApexDrama/downloads/<dramaId>/<episodeId>.mp4`；ID 必须过安全字符校验（:128-153）。扫描会清理 `.part`，meta 写入有按路径锁（:116-203,235-238），删除需同步清理元数据（:205-233）。
- `DownloadTask` 使用官方 UA、`.part` 原子 rename、取消关闭 HttpClient（`download_task.dart:35-126`）；加密资源按 Range 解密，明文每 1 MiB flush/背压（:129-218），Range 请求在 :255-318。
- **本次优化改动**：`DownloadManager` 维护 pending FIFO、active/cancel 集合，最多 2 个并发槽（`download_providers.dart:71-95`）；enqueue/enqueueAll/cancel/pump/run 在 :110-265，provider 常驻 :283-285。下载与播放共享远端解析契约，不能绕过 ID 校验或 `resolveForPlayback` 缓存。
- 更新服务按平台资产筛选（`lib/services/update_service.dart:193-203,648-830`）；镜像后台以 512 KiB 探针、6 小时缓存测速（`update_mirror_probe.dart:12-26,30-89`），候选并行下载后做 SHA-256 IntegrityGate（`update_download_race.dart:12-15,49-124`），stall watch 只在连续无字节超时失败（`update_stall_watch.dart:5-46`）。这些共享 Dart 服务的改动也会影响桌面/iOS。

## 8. 结构性风险（导航）

1. Android 手机 gate 分散且 TV 可能命中 Android 播放分支；新增设备分支若只改一处会产生行为漂移。
2. `player_screen.dart` 集中 boot、播放器生命周期、预加载、弹幕和投屏接入；旧异步 ownership、stop/dispose 顺序是高风险约束。
3. 启动前串行偏好 IO 与 runtime cache 会推迟首帧；把后台测速/同步改成启动 await 会放大冷启动，而削弱 keepAlive 又会重复 SDK resolve。
