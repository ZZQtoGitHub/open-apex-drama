# 性能与架构文档导航

## 文档清单

- `docs/perf/architecture.md`：当前工作树的分层、状态、启动、数据、播放器、设备、下载与跨平台边界。
- `docs/perf/index.md`：本导航、查找表、任务入口和高风险区域。
- `docs/perf/startup-shell-report.md`：启动 gate、首帧 IO、AppShell 懒挂载与 IndexedStack 细节。
- `docs/perf/providers-data-report.md`：Riverpod family、窗口缓存、repository 选择与数据请求性能。
- `docs/perf/player-infra-report.md`：播放器生命周期、输出模式、恢复/停滞、弹幕和设备基础设施。
- `docs/perf/watch-feed-report.md`：观看流分页、焦点节点回收与 pending identity 竞态。
- `docs/perf/services-download-report.md`：下载队列、Range/解密、存储扫描、meta 锁和服务侧限流。

## 核心模块查找表（当前工作树行号）

| 模块 | 文件 | 入口/关键字段 |
|---|---|---|
| 启动 | `lib/main.dart:44-146` | `main`、偏好 await、`runApp`、TV 后台探测 |
| 应用壳 | `lib/app.dart:13-87` | `ApexApp`、builder scopes、Android rotateInsets |
| Tab 壳 | `lib/screens/app_shell.dart:26-361` | `_visited`、`_buildPageSlots`、`IndexedStack` |
| 外观偏好 | `lib/app_state/appearance.dart:5-30` | `appearanceMode`、`loadAppearance` |
| 播放偏好 | `lib/app_state/playback_prefs.dart:12-355` | notifier、load/save 系列 |
| 弹幕偏好 | `lib/app_state/danmaku_prefs.dart:7-138` | `DanmakuSettings`、load/save |
| 投屏偏好 | `lib/app_state/cast_prefs.dart:12-83` | iOS gate、设备列表持久化 |
| runtime 配置 | `lib/services/runtime_config.dart:80-203` | channel notifier、6h cache、`applyCached` |
| 数据模式 | `lib/providers/data_providers.dart:22-81` | `dataModeProvider`、SDK/Mock repository |
| family 窗口 | `lib/providers/data_providers.dart:84-143` | `_Window`、`_retain`、in-flight keepAlive |
| 首页分页 | `lib/providers/data_providers.dart:285-347` | `HomeFeedKey(channel,cursor)`、首屏 keepAlive |
| 观看 provider | `lib/providers/watch_providers.dart:16-116` | `watchStoreProvider`、history/favorites、`isFavorite` |
| 同步 | `lib/providers/sync_providers.dart:64-382` | `WebDavSyncController`、15s debounce/15m cooldown |
| 下载队列 | `lib/providers/download_providers.dart:71-285` | `DownloadManager`、FIFO、`_maxConcurrent=2` |
| Repository 契约 | `lib/data/repository/repositories.dart:14-90` | Catalog/Rank/Playback、`resolveForPlayback` |
| SDK repository | `lib/data/repository/sdk_repositories.dart:50-1130` | 详情/分集/季数/resolve cache 与退避 |
| Mock repository | `lib/data/repository/mock_repositories.dart:13-302` | SDK 替身、播放测试数据 |
| SDK 服务 | `lib/data/remote/openhongguo_service.dart:13-240` | 单例、client creation、profile/rotation |
| mapper | `lib/data/mappers.dart:1-176` | SDK → 域模型、频道与 palette |
| 观看存储 | `lib/data/local/watch_store.dart:16-576` | `WatchSnapshot`、SharedPreferences/内存降级 |
| 播放输出 | `lib/player/video_output.dart:4-91` | UA、Android embed、桌面 texture |
| 播放环境 | `lib/player/player_environment.dart:53-319` | `PlayerProbe`、`PlayerBundle`、`createPlayer` |
| 恢复/健康 | `lib/player/playback_recovery.dart:10-34`；`playback_health.dart:3-28` | 配额恢复、20s stall |
| 播放页结构 | `lib/screens/player_screen.dart:227-4539` | `_buildPlayer`、`_boot`、`_loadDanmaku`、`_preloadNext` |
| 弹幕层 | `lib/widgets/danmaku_layer.dart:115-431` | Ticker、补间、布局与 dispose |
| 弹幕 Painter | `lib/widgets/danmaku_layer_painter.dart:22-87` | 可见时间窗口二分绘制 |
| 设备判定 | `lib/services/device_profile.dart:5-151` | TV、ABI、键盘、Surface compatibility |
| 下载存储 | `lib/services/download/download_store.dart:9-295` | roots、ID/path 校验、meta 锁、删除 |
| 下载任务 | `lib/services/download/download_task.dart:35-342` | `.part`、Range、加密解密、取消 |
| 更新 | `lib/services/update_service.dart:17-830` | platform target、资产筛选、清单/API |
| DLNA 轮询 | `lib/services/dlna/cast_controller_poll.dart:3-225` | session 校验、PLAYING 后 seek、连播 |
| 网络诊断 | `lib/services/net_diagnostics.dart:11-205` | 错误枚举、探活摘要 |

## 按任务进入

- **改播放器**：先读 `architecture.md` 第 5/6 节，再读 `player-infra-report.md`；代码顺序为 `video_output.dart` → `player_environment.dart` → `player_screen.dart` 的 init/build/dispose/boot/preload 区段，最后看 `playback_recovery.dart`、`playback_health.dart` 与弹幕层。
- **改数据层**：先读 `architecture.md` 第 4 节和 `providers-data-report.md`；先改接口 `repositories.dart`，再同步 SDK/Mock 实现与 mapper，最后接 provider family/cache。
- **加设备分支**：先读 `device_profile.dart` 与 `architecture.md` 第 6 节；明确 Android 手机/TV/平板/桌面判据，再同步 `main.dart`、`video_output.dart`、`player_screen.dart` 或 `app_shell.dart`，不要新造局部 gate。
- **改下载/更新**：先读 `services-download-report.md`；路径必须经过 `DownloadIds.isSafeId`，解析必须复用 repository cache，更新必须保留 IntegrityGate 和 stall watch。
- **改观看/同步**：先读 `watch-feed-report.md`、`watch_store.dart` 和 `sync_providers.dart`；保留 tombstone、pending identity、debounce/cooldown。
- **改启动**：先读 `startup-shell-report.md`；区分首帧前必要 await 与 runApp 后后台任务，勿把镜像测速或同步改成启动阻塞。

## 高风险文件与禁改区域

- 高风险：`lib/screens/player_screen.dart`（约 8k 行，boot/生命周期/预加载/投屏集中）、`lib/main.dart`（平台 gate 与首帧 IO）、`lib/providers/data_providers.dart`（family 保留策略）、`lib/data/repository/sdk_repositories.dart`（resolve/详情/分集缓存）、`lib/services/download/download_store.dart`（路径与 meta 锁）。
- 禁止反向依赖：screens/widgets 不得直接 import SDK；provider 不得绕过 repository；Android 分支不得假设 TV 等于手机；下载不得绕过 ID 校验或 `.part` 原子流程。
- 本次交付改动：28 个已跟踪文件（24 个生产 Dart + 4 个测试，1840 插入 / 744 删除），另新增 `lib/data/local/resolve_log_queue.dart` 与 4 个测试文件（`test/download/download_range_validation_test.dart`、`test/perf/providers_data/{repository,store_log,window}_test.dart`）。交付总览见 `docs/perf/delivery.md`，独立复审见 `docs/perf/core-audit.md` 与 `docs/perf/risk-register.md`。

## 常用 git 命令

```bash
# 当前分支、基线与整体变更
git branch --show-current
git diff --stat baseline-2400da1...HEAD
# 对比基线的当前工作树（含未提交改动）
git diff baseline-2400da1 -- lib/main.dart
git diff baseline-2400da1 -- lib/screens/player_screen.dart
# 只看单文件未提交 diff
git diff -- lib/providers/data_providers.dart
git diff -- lib/services/download/download_store.dart
# 核对文档变更范围与行数
git diff --stat -- docs/perf/architecture.md docs/perf/index.md
wc -l docs/perf/architecture.md docs/perf/index.md
```
