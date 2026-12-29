# Player / Android 手机端性能审查报告

> 任务：tree-4357f91920cae1ea / player-infra；分支 `perf/android-mobile`；基线 `baseline-2400da1`（`2400da13fcf3a71550c1455988eadf07c54e0a0c`，v1.11.0+210）。
>
> 行号约定：`基线：` 是 `git show baseline-2400da1:<path>` 的行号；`工作树：` 是本次修改后行号。未运行 Android/Flutter 真机或 APK 构建。

## 所有权与审查结论

本代理拥有并审查：`lib/player/**`、`lib/widgets/danmaku_layer.dart`、`lib/widgets/danmaku_layer_painter.dart`、`lib/widgets/danmaku_settings*.dart`、`lib/widgets/focus_ring_overlay.dart`、`lib/services/device_profile.dart`、`lib/services/screen_brightness_service.dart`、`android/app/src/main/kotlin/com/apex/apexduanju/MainActivity.kt`。未修改 `player_screen.dart`、providers/data/services 其他文件、依赖或平台配置。

结论：当前平台门禁和兼容兜底总体完整；最确定、低风险且对手机感知最直接的是弹幕暂停时停掉 Ticker、弹幕绘制按时间窗口二分、销毁时释放 TextPainter。播放器恢复 P0 已确认由 player-core 修复调用方预算生命周期，本代理不改恢复 API，避免两边接口漂移。

## P0–P3 清单

| 优先级 | 文件:行号（基线） | 依据与触发条件 | 处理 |
|---|---|---|---|
| P0 | `lib/player/playback_recovery.dart:14-33`；调用方 `lib/screens/player_screen.dart:1959-1963`、`2393-2429` | `PlaybackRecovery` 的 backup/refresh 预算本应每播放会话各一次；若 `_runRecovery → _boot` 无条件 `reset()`，持续错误可反复 backup/refresh。 | **协调中**：player-core 按新会话 reset、恢复重开不 reset 修复；本代理已将 API 方案发给 player-core/lead。 |
| P1 | `lib/widgets/danmaku_layer.dart:167-172`、`229-245` | 基线暂停状态仍保持 Ticker 常驻；播放暂停/锁屏时每帧回调 `_onTick`，手机端无补间收益。 | **已实施**：初始暂停不启动；暂停停止；恢复启动并重置时间基线。 |
| P1 | `lib/widgets/danmaku_layer_painter.dart:42-59` | 基线每帧遍历全部 `_layouts`；长集弹幕数量增长后 60fps 下每帧做 O(N) 时间判断。`_ensurePrepared` 已按 `offsetMs` 排序。 | **已实施**：按 `offsetMs + travel` 二分首个仍可能可见项，再只画当前时间窗口。 |
| P1 | `lib/widgets/danmaku_layer.dart:197-203` | 基线 dispose 只释放 Ticker/clock；已 layout 的 `TextPainter` 只在下一次重排时释放，直接离开页面会保留资源。 | **已实施**：dispose 遍历释放全部 `_CueLayout.painter`。 |
| P2 | `lib/widgets/focus_ring_overlay.dart:135-143` | 焦点框可见时 `_sync()` 每次都排下一帧 post-frame callback；电视/遥控模式与滚动/动画同时运行时会持续做坐标查询。 | **未改**：需要更精确的位移触发信号，否则会破坏 TV 路由动画、Transform、滚动时跟随；手机默认门控关闭。 |
| P2 | `lib/player/episode_head_cache.dart:116-185` | 同一片头服务收到重叠 Range 请求时各自回源，可能重复下载尾部；触发于播放器并发 Range 请求或重复 seek。 | **未改**：加入合并缓存会改变回源/取消/ETag 竞态，需先有真机/网络日志，且当前 1 MiB 上限、4 秒超时、close 兜底已有效。 |
| P2 | `lib/services/screen_brightness_service.dart:20-50`、工作树 `lib/screens/player_screen.dart:3922-3933` | 亮度竖滑每个 DragUpdate 都发 MethodChannel；Android 原生 setWindowBrightness 在主线程改 Window attributes。 | **仅报告**：需要与 player-screen/service-download 协调，设计“只保留最新值”的单飞队列，并保证 reset 不被旧 set 覆盖；不在本代理文件内贸然改契约。 |
| P3 | `lib/player/shader_precompile.dart:113-126`、`lib/player/super_resolution.dart:18-76` | 着色器后台预编译和超分平台集合明确只启用 Windows；Android 手机不创建 isolate/纹理超分路径。 | **不处理**：桌面专属，不为手机优化而改变 Windows 行为。 |
| P3 | `lib/player/video_output.dart:47-90`、`lib/services/device_profile.dart:14-29,105-151` | Android 使用 `mediacodec_embed`，桌面走 texture；ABI、TV、Surface 兼容均有 `kIsWeb/defaultTargetPlatform` 与原生名单门禁。 | **不处理**：跨平台输出契约和 Surface/TV 兼容回退不能用“少一次判断”换风险。 |


## 设备/平台与原生通道审查

- **Android 手机/TV/桌面门禁**：`lib/services/device_profile.dart:14-16,105-106,124-126,139-141` 先判 `kIsWeb`，再判 `defaultTargetPlatform == TargetPlatform.android`；非 Android/ Web 返回空、false 或 no-op。`lib/player/video_output.dart:47-50` Android 默认 `mediacodec_embed`，非 Android 默认 texture；未把 Android TV 误当桌面路径。`MainActivity.kt:110-113` 用 Leanback OR `UiModeManager` TELEVISION 判 TV，DeX/手机大屏不报 TELEVISION 时不会误判；TV 遥控模式只在 `main.dart:120-122` 异步自动开启。
- **ABI**：`device_profile.dart:13-48` 只在 Android 通过 MethodChannel 读 `Build.SUPPORTED_ABIS`，Dart 侧 64 位 `arm64-v8a` 优先、32 位回落 `armeabi-v7a`，未知 ABI 返回 null 走历史默认；无缓存/持久化，避免把一次探测结果写成用户数据。需真机覆盖 32 位、arm64、x86 模拟器（后者应保持 null 回退）。
- **SurfaceTexture 兼容**：`MainActivity.kt:116-145` 的设备名单是按 `Build.DEVICE/MODEL` 的已知故障窄名单；`setForceSurfaceProducerGlTextures` 直接调用 FlutterRenderer 字段，避免 R8 反射失效。Dart `applySurfaceCompat` 只在 Android 调用且吞通道异常；开关只影响随后创建的 SurfaceProducer，符合启动前下发顺序，不应在播放中随意切换已存在实例。
- **MethodChannel 主线程/生命周期**：`configureFlutterEngine` 在 `MainActivity.kt:32-77` 各通道只注册一次；MethodChannel 回调在 Android 主线程。`isTv`、ABI、Surface 名单是常量级查询；`showKeyboard`（`153-158`）和亮度属性写入必须主线程，不能迁移到后台线程。当前亮度竖滑每个 DragUpdate 都可能发一次 `setBrightness`（Dart `screen_brightness_service.dart:31-40`，原生 `MainActivity.kt:58-76,99-104`），列为 P2 协调项，尚未冒险做跨 iOS/Android 的异步合并。
- **键盘/安装权限**：`showKeyboard` 使用当前焦点或 root view + `SHOW_FORCED`，仅电视输入路径使用；通道缺失由 Dart 降级 false。`canRequestPackageInstalls` 对 Android O 以下直接视为已授权，O+ 调系统 API；`openInstallSettings` 失败返回 false，不改变用户数据或权限状态。
- **平台专属路径保护**：`shader_precompile.dart:113-126`、`super_resolution.dart:18-76` 明确 Windows 白名单，Android 手机不会创建桌面 shader isolate 或超分管线；`video_output.dart:74-90` 的硬件加速设置按 iOS/macOS/Windows 枚举，未扩展到 Android embed 路径。

## 已实施优化

### 1. 暂停弹幕停止 Ticker（P1）

文件：`lib/widgets/danmaku_layer.dart`；基线 `167-172`、`229-245`；工作树 `167-178`、`185-201`、`207-213`、`239-263`。

- **原始逻辑**：初始化始终 `_ticker.start()`；`_onTick` 在 paused 时不推进 clock，但仍每帧执行并写入相同/近似值。
- **原因**：暂停状态没有补间计算需求；手机暂停、锁屏或系统遮罩期间维持常驻帧回调浪费 Dart/UI 调度。
- **触发条件**：`DanmakuLayer` 挂载且 `playing.value == false`，或从 true 切换为 false。
- **额外开销**：基线是每个 VSync 一次 `_onTick`，并读取 playing/base、尝试更新 `ValueNotifier`；弹幕层存在时持续发生。
- **减少工作**：初始 paused 不启动 Ticker；pause 时 stop；resume 时再 start；暂停时直接把 `_clock` 对齐真实 position。
- **行为变化**：暂停不再接收无意义的帧回调；clock 仍停在真实位置；恢复后按真实位置重新补间。初始 paused 也不会等待一帧才显示正确位置。
- **异步竞态**：playing notifier 变化与一帧已排队回调可能交错；`_onPlayingChanged` 立即更新基准，queued tick 看到 paused 只对齐，不推进；resume 时重置 stopped Ticker 的 elapsed 基线，避免负 elapsed。
- **其他平台**：改动是 widget 通用生命周期，不改变 Android/TV/桌面绘制内容；TV 同样在暂停节省回调，播放时保持原 Ticker。
- **用户数据**：不读写用户数据、播放进度、偏好或网络缓存。
- **回归风险**：`Ticker.stop()` 后重新 start 的 elapsed 与暂停前不同；代码显式重置 `_tickNow/_baseAtTick`。替换仍为 true 的 playing listenable 时保留活跃 Ticker elapsed，避免把整段旧 elapsed 当新补间。
- **静态可确认**：初始 paused 不调用 start；pause 调 stop；resume 调 start；clock 赋值仍使用 `_base`；dispose 仍移除 notifier listener。
- **需真机验证**：Android 播放→暂停→等待 5 秒→恢复，确认弹幕不滚动且恢复无跳帧；锁屏/返回前台后确认没有首帧错位；iOS/桌面播放暂停回归一次。

前后复杂度：播放时仍 O(1) 每 tick；暂停从 O(1) 每 VSync 降为 O(1) 每次 position/状态变化（通常近似 0 帧回调）。内存仍为一个 Ticker/clock，无新增缓存。

### 1.1 补间完成后的时钟相位修复（P1 正确性）

文件：`lib/widgets/danmaku_layer.dart`；工作树 `_applyCorrection` `286-305`，修复行为位于 `296-304`；新增回归断言位于 `test/danmaku_layer_test.dart` 的“位置补间完成后保持连续时钟，不丢失补间窗口”用例。该测试未在当前环境运行。

- **原始逻辑**：补间完成（`progress >= 1`）时执行 `_base += correction`，但把 `_baseAtTick` 写成完成时刻 `tickNow`；本帧仍返回 `pos + correction`。
- **为什么错/触发条件**：`_base` 已变为补间目标，而外推时间的起点仍应是补间开始时刻。下一帧若从完成时刻重新起算，会丢掉整个 `_correctionWindow`（约 300ms）的已播放时间；每次播放中小幅 position 更新（偏差不超过 1s）补间结束后的下一帧都可能回跳。修复为 `_baseAtTick = _correctionStartedAtTick`，使下一帧继续 `target + (tick - startedAt) * rate`。
- **行为变化**：补间结束后时钟保持连续前进，不再从 correction target 附近重新开始；用户 seek（大偏差）、暂停和恢复的直接对齐路径不变。
- **`_onPosition` 再次进入补间的自洽性**：补间中收到下一次 position 时，`current = _clock.value` 已含当前补间进度；设 `_base = current`、`_baseAtTick = _tickNow`、`_correction = target - current`、`_correctionStartedAtTick = _tickNow`，新补间在当前输出处连续开始。完成时将 correction 并入 `_base`，仍以新的起点外推，不丢窗口。
- **额外开销/复杂度**：仅改变一个 `Duration` 基准赋值，仍为 O(1) 每 tick，无新增内存或异步任务。
- **异步竞态与其他平台**：位置监听和 Ticker 回调仍在 Flutter isolate 顺序执行；未引入异步操作。逻辑是通用弹幕 widget，Android TV、iOS、桌面输出均保持同一连续性修复，不改变视频管线。
- **用户数据/回归风险**：不读写用户数据。主要风险是未来改变 `_base`/`_correctionStartedAtTick` 语义时破坏不变量；需保持“`_base` 为目标位置、`_baseAtTick` 为补间起点”配对。断言测试专门覆盖完成后的下一帧，旧实现会退回 correction target 附近。
- **静态可确认**：修复后补间完成本帧的返回值与下一帧的 `danmakuClockAt` 连续；`_onPosition` 的重入重建基准也满足同一公式。
- **需真机验证**：Android 手机连续播放时观察每约 500ms position 事件后的弹幕，重点看 300ms 补间结束及下一帧无回跳；同时验证弱网、2x 倍速、连续 seek、暂停/恢复。iOS/桌面做一次播放位置回归，TV 仅需确认通用弹幕层无焦点/渲染异常。

### 2. 弹幕绘制按时间窗口二分（P1）

文件：`lib/widgets/danmaku_layer_painter.dart`；基线 `42-59`；工作树 `42-77`。

- **原始逻辑**：每次 `paint` 从第一个 layout 扫到最后一个 layout，逐条判断 `ms < start || ms > start + travelMs`。
- **原因**：layouts 来自 `DanmakuLayer._ensurePrepared` 的 offsetMs 排序，已经具备二分前提；全量扫描会把整集弹幕数量带入每帧成本。
- **触发条件**：弹幕较多、视频持续播放、clock 约 60fps 更新；手机长集/密集弹幕更明显。
- **额外开销**：基线 O(N) 比较；绝大多数不在当前 travel 窗口的条目只被跳过。
- **减少工作**：对 `start + travelMs` 做 lower-bound 二分，跳过已经结束的条目；从首个候选开始，遇到未来条目即 break，只遍历当前可见时间窗口。
- **行为变化**：可见性条件保持 `ms >= start && ms <= start + travelMs`；绘制顺序仍是原有 offsetMs 顺序。
- **异步竞态**：无异步状态；`layouts` 在 State build 中替换为新列表，Painter 持有当帧不可变引用；clock repaint 只读同一列表。
- **其他平台**：所有平台共享 painter；只减少扫描，不改字体、颜色、轨道或输出模式；TV/桌面同样受益。
- **用户数据**：无数据格式、持久化或网络变化。
- **回归风险**：若未来 `_layouts` 不再按 offsetMs 排序，二分会漏画；当前排序位于基线 `lib/widgets/danmaku_layer.dart:332-334`，应与该不变量一起维护。`travel <= 0` 的旧行为未额外改变（正常调用 travel 为正）。
- **静态可确认**：排序发生在布局生成前；二分条件按结束时间单调；未来 start 触发 break；边界等于 start/end 时仍绘制。
- **需真机验证**：密集弹幕 10 分钟播放、倍速 2x、seek 前后确认无漏画/提前消失；固定顶部/底部弹幕和 travel 边界各验一次；低端 Android 观察拖动/播放流畅度。

前后复杂度：每帧由 O(N) 降至 O(log N + K)，K 是当前 travel 时间窗内布局数；额外空间 O(1)。布局阶段仍按原有 O(C log C) 排序和 TextPainter layout，不改变预排成本。

### 3. 释放已 layout 的 TextPainter（P1）

文件：`lib/widgets/danmaku_layer.dart`；基线 `197-203`；工作树 `207-213`。

- **原始逻辑**：重排时释放旧 `_layouts` 的 painter，但 State dispose 只 dispose ticker/clock。
- **原因**：离开播放页不一定发生下一次 `_ensurePrepared`，TextPainter 及其底层 paragraph 资源可能延迟回收；长集和多次进出播放页放大峰值。
- **触发条件**：弹幕已完成布局后直接销毁 State（路由退出、播放器切集替换 widget、页面重建结束）。
- **额外开销**：基线不主动释放，资源生命周期依赖 GC/底层回收；不是每帧 CPU 问题，但可能增加内存峰值。
- **减少工作**：dispose 逐个调用 `layout.painter.dispose()`，与重排时释放旧布局保持同一所有权规则。
- **行为变化**：仅提前释放已不可见 State 的绘制资源；可见布局、弹幕数据、播放器行为不变。
- **异步竞态**：dispose 后不再有 State build/paint；Ticker 已先 dispose，布局列表仍只由当前 State 拥有；无异步引用被新增。
- **其他平台**：Flutter paragraph 资源管理通用；不改平台判断和桌面/TV 输出。
- **用户数据**：无用户数据影响。
- **回归风险**：若未来异步 painter 共享所有权，直接 dispose 需重新审查；当前 `_ensurePrepared` 每次替换旧 layouts、State 独占 painter，释放是匹配的。
- **静态可确认**：创建的 `_CueLayout.painter` 只进入 `_layouts`；重排和 dispose 两条路径均释放；无重复 dispose，因为重排会替换列表且 dispose 只处理当前列表。
- **需真机验证**：反复进入/退出播放页 20 次，观察内存曲线与是否出现绘制异常；切换弹幕开关/区域后离开页面，确认无 crash。

前后复杂度：dispose 从 O(1) 变为 O(L)，L 为当前 layout 数；这是一次性销毁成本，换取及时释放资源；运行时每帧无变化。

## 未实施与原因

- `PlaybackRecovery` / `PlaybackHealth`：player-core 已处理调用方会话边界；保持无参构造、`reset()`、`next(StreamInfo)` 契约，避免两代理同时改接口。恢复预算的最终语义已直接发送给 player-core 与 lead。
- Android 亮度：`ScreenBrightnessService.set` 每次竖滑事件都进 MethodChannel，原生 `setWindowBrightness` 必须在主线程；可做“单飞保留最新值”但需同时处理 reset 与旧 set 的顺序，不能只在一个平台文件中改而破坏 iOS/测试。
- `EpisodeHeadCache`：已有固定 `maxBytes = 1 MiB`、4 秒超时、官方 UA、ETag/If-Range 校验、请求范围验证、close(force)；并发 Range 合并需要处理取消和源站 ETag 代际，暂不冒险。
- `FocusRingOverlay`：焦点框可见时按帧同步坐标是为 TV 的滚动/Transform/路由动画服务；简单删除续订会留下旧坐标，需设计基于滚动、窗口变化和动画状态的触发方案。
- `shader_precompile` / `super_resolution`：白名单只含 Windows，属于桌面专属，不改 Android 手机路径。
- `video_output` / `device_profile` / `MainActivity`：Android `mediacodec_embed`、SurfaceTexture 兼容名单、Leanback/UiMode TV 判定、ABI 查询均有兼容依据；MethodChannel 回调主线程是亮度/键盘/FlutterRenderer 的正确线程，不以减少调用层数为由改变。

## 回归风险、验证与测试建议

1. 当前环境没有 `dart` / `flutter` / Android SDK、模拟器或 GPU；未执行 `flutter analyze`、`flutter test`、APK 构建，也没有伪造测试/性能数字。已执行 `git diff --check`，通过。
2. 建议先运行 `flutter test test/danmaku_layer_test.dart` 与 `flutter analyze`；重点覆盖暂停初始状态、播放/暂停多次切换、位置跳转、倍速、顶部/底部、长列表排序。
3. 真机 Android 手机：普通流与弱网各播放一集，暂停 5–10 秒、锁屏/前后台、2x 倍速、seek、切集；确认弹幕时钟、无缝切集、Surface 输出和亮度手势无回归。
4. Android TV/盒子：遥控焦点框、输入框键盘、Surface 兼容名单设备、Leanback 自动遥控模式必须单独验；本次弹幕优化不应改变 TV 判定或视频输出。
5. 桌面/iOS：桌面 texture 与超分路径只做冒烟播放；iOS 弹幕层和亮度通道做播放/暂停/退出回归，确保通用 widget 改动未影响其他平台。
6. 内存验证：反复进出播放页、切换弹幕设置和集数；记录 Dart/Skia 内存趋势，不把静态复杂度结论表述成已实测性能数字。

## 协调需求

- **player-core**：按已发送 API 方案修复 `_runRecovery → _boot` 的 reset 边界；恢复重开同一集不得清 backup/refresh 预算，新集/用户主动新会话才 reset。
- **services-download / lead**：已收到 services-download 回执并核对结论：工作树 `lib/providers/download_providers.dart:137–148,150–172,236–261` 的 `_removeFromQueue` 已定义且只负责 UI 行；pending cancel 即时释放 active；running cancel 由 `_run finally` 释放 active/cancelled，`_running--` 后 `_pump` 且防同步重入；`_progress.remove` 仅移 manager 引用，不在 listener 回调 dispose，列表行卸载/改绑由 `ValueListenableBuilder` 处理。本代理未改该文件。
- **player-screen / brightness owner**：若要优化亮度 MethodChannel，需要共同设计单飞“最新值”队列、reset 优先级、异常降级和 iOS 行为，避免旧 set 覆盖退出时 reset。
- **维护排序不变量**：若未来改动 `_ensurePrepared` 不再按 offsetMs 排序，必须同步撤销/调整 Painter 二分。
