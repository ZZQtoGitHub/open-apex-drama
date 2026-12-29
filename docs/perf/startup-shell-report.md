# ApexDrama Android 手机启动壳性能复核报告

- **所有权**：startup-shell 子代理；本报告只覆盖 `lib/main.dart`、`lib/app.dart`、`lib/screens/app_shell.dart`、一级页懒挂载以及本次协调到的 `lib/screens/drama_detail_screen.dart` 批量下载调用点。
- **基线**：`baseline-2400da1`（`2400da13fcf3a71550c1455988eadf07c54e0a0c`，v1.11.0+210）。源码行号均标注“基线”或“工作树”；工作树可能同时包含其他代理对非本所有权文件的改动，本代理未修改这些文件。
- **验证边界**：当前环境没有 Dart/Flutter/Android 工具链；未编译、未构建 APK、未伪造启动耗时或帧率。结论分为源码可确认、合理推断和需 Android 真机验证。

## 总结与优先级

| 优先级 | 文件:行号（基线 → 工作树） | 结论 | 触发条件 |
| --- | --- | --- | --- |
| P0 | 无 | 未发现会让 Android 手机启动失败或黑屏的新增问题。 | — |
| P1 | `lib/screens/app_shell.dart:240-265`（基线）→ `lib/screens/app_shell.dart:305-309`、`lib/screens/app_shell.dart:48-59`、`lib/screens/app_shell.dart:211-278`（工作树） | **已实施**：`IndexedStack` 仍保留 7 个固定槽位，但启动只挂首页，其他页首次访问才创建；已访问页继续保活。 | 首次启动；导航到分类/看剧/榜单/最近更新/追剧/我的；宽窄布局切换。
| P1 | `lib/app_state/appearance.dart:11-19`（基线）→ `lib/app_state/appearance.dart:11-25`（工作树） | **已实施可靠性修复**：外观偏好读取异常时回退 `ThemeMode.system`，不再让 `main.dart:79` 的启动 await 阻断 `runApp`。正常存储值解析和数据格式不变。 | SharedPreferences 未注册、损坏或原生读取异常；测试壳/Android 本地存储异常。
| P1 | `lib/main.dart:100-104`（基线）→ `lib/main.dart:100-114`（工作树） | **已实施可靠性修复**：`RuntimeConfig.applyCached()` 失败时保留内置默认值继续 `runApp`；后台 `RuntimeConfig.load()` 通过边界捕获，避免未处理 Future。正常缓存/网络路径不变。 | SharedPreferences 通道异常、损坏缓存或后台刷新异常。
| P2 | `lib/main.dart:44-123`（基线/工作树） | 启动前偏好恢复和 surface-compat 下发仍是串行 await。发现它们是可疑等待，但没有并行化：偏好在页面/播放器使用前必须一致，surface compat 必须在任何播放器创建前完成；桌面 `windowManager` gating 与 `MediaKit` 降级不可碰。 | Android 冷启动；首次 SharedPreferences/原生通道调用。
| P3 | `lib/screens/drama_detail_screen.dart:837-864`（基线）→ `lib/screens/drama_detail_screen.dart:837-865`（工作树） | **已实施协调项**：批量下载先收集可播放分集，再一次 `enqueueAll`，保留原顺序和 SnackBar 数量。 | 详情页选择多集后批量下载；等待 `DownloadManager.enqueueAll` 在 providers-download 落地。

## P1：一级页按需初始化、访问后保活（已实施）

### 原始逻辑、原因和触发条件

基线 `lib/screens/app_shell.dart:240-265` 在每次 `AppShell.build` 构造 `HomeScreen`、`CategoryScreen`、`WatchFeedScreen`、`RankScreen`、`RecentUpdatesScreen`、`FollowingScreen`、`ProfileScreen` 七个一级页，并将它们全部传给 `IndexedStack`。Flutter 会为所有子项建立 Element/State 并执行初次 build，即使当前移动端手机只显示首页。隐藏页随后会各自 `ref.watch` 数据 provider；例如 `CategoryScreen`、`RankScreen`、`RecentUpdatesScreen`、`ProfileScreen` 和 `FollowingScreen` 都有首屏 provider 监听，`WatchFeedScreen` 还会监听推荐流 provider。`WatchFeedScreen.active` 只阻止自动播放/解析，不能阻止该页建立和 provider watch，因此原逻辑仍会做不可见页初始化与请求准备。

在工作树 `lib/screens/app_shell.dart:48-59` 用 `_visited` 表示已挂载页，初始只有索引 0 为 true。`lib/screens/app_shell.dart:211-234` 的 `_selectTab`、`_openFollowing`、`_openCategory` 在切换或首页快捷入口时先把对应索引标记为已访问；`lib/screens/app_shell.dart:236-278` 的 `_buildPageSlots` 维持 0..6 固定顺序，未访问槽位用 `const SizedBox.shrink()`，访问后才创建对应页面；`lib/screens/app_shell.dart:305-309` 仍用相同 `_contentKey` 的 `IndexedStack` 展示。手机默认窄窗不会预先创建桌面专属榜单/最近更新页，桌面侧栏点到时才创建。

### 12 问审查

1. **原始逻辑**：七页全部作为 `IndexedStack.children`，即使 `index == 0` 仍建立其余六页。
2. **原因**：启动构建工作、首屏 provider 监听和不可见页的初次布局被一次性支付；`active` 仅覆盖看剧自动播放，覆盖不了其他页。
3. **触发条件**：每次 `AppShell` 首次 build；以及 AppShell 焦点、主题、导航状态变化时重新构造七个 Widget 对象。Android 手机首屏最明显。
4. **额外开销**：七个页面的 State/Element/build、不可见页 provider watch、`ProfileScreen` 的 `PackageInfo.fromPlatform` 等初始化；`WatchFeedScreen` 的 provider 监听和非播放 UI 构建。无运行时基准，不能给出伪造的毫秒或内存数字。
5. **减少工作**：初始只创建首页；其余页首次导航时创建一次。固定槽位和 `IndexedStack` 保留，已创建页面不销毁，因此后续切换仍保留滚动、焦点、本地分页/筛选状态。隐藏页第一次访问后仍会随父级 rebuild 接收正常 Widget 更新，这是保活策略而非永久冻结。
6. **行为变化**：首次进入其他一级页由“已在后台构建”变成“当前导航这一帧构建”。页面本身的 loading/skeleton、错误/重试、provider 契约未改；移动底部导航和桌面侧栏索引不变。首页宽窗快捷入口仍调用 `_selectTab(3/4)`，现在会按需创建榜单/最近更新，而窄窗仍按原逻辑 push 页面。
7. **异步竞态**：未新增异步操作。页面只在导航 `setState` 后挂载，现有页面内部的 Future/取消代数/`mounted` 保护保持原样。看剧页首次挂载时 `active` 依据当前 `_index` 与遥控焦点计算；切离后仍通过新 Widget 的 `active=false` 更新，已有 `WatchFeedScreen` 的生命周期保护继续生效。
8. **其他平台**：Windows/macOS/Linux 宽窗仍拥有 7 个导航槽位，区别仅为按访问挂载；TV/盒子仍按输入模式、焦点和同一索引工作；iOS/Android 平板仅按宽度断点选择导航，不改变断点值。未修改平台服务、播放器和桌面窗口代码。
9. **用户数据**：不改 SharedPreferences、观看记录、下载、WebDAV 或 provider 数据格式；只改变页面 State 何时首次创建。访问后 State 与原 IndexedStack 一样保留。
10. **回归风险**：低到中。固定槽位保证索引和 State 不漂移，但首次访问页的首帧布局/焦点请求时序可能与“后台已初始化”不同；若未来外部深链要求非 0 初始 tab，需在设置初始 index 时同步标记 `_visited`。当前源码 `lib/app.dart:42-50` 仅 `home: const AppShell()`，未发现 deep-link/initial-tab 入口。
11. **静态可确认**：`lib/screens/home_screen.dart:110-128` 首页宽窗入口仍调用注入回调；`lib/screens/app_shell.dart:319` 返回键仍使用 `_index` 和同一 `_navNodes`；`lib/app.dart:18-50` 主题、MaterialApp builder、`home: const AppShell()` 未改；`lib/screens/app_shell.dart:285-289` `ref.watch(webDavSyncProvider)` 仍在壳 build 中，启动常驻同步行为未被懒挂载移除。
12. **需真机验证**：Android 手机冷启动首帧、首次点分类/看剧/追剧/我的的视觉闪烁与焦点落点；返回键和系统返回；反复切换后首页/分类滚动位置；看剧首次进入、离开再回到 active 播放/暂停；折叠屏跨 720 断点和 Android 平板宽窄切换；Android TV/盒子遥控焦点环与返回逐级收敛。

### 首次进入、白屏、状态与焦点专项核查

- `_visited[0] == true`，因此首页首帧路径与原逻辑同一页面，不依赖额外 post-frame 延迟，不会因懒挂载主动制造启动白屏。
- 首次切换在同一个 `_selectTab` `setState` 中同时写 `_visited[index] = true` 和 `_index = index`，目标页与索引同步出现；未访问槽位仅是隐藏零尺寸 `SizedBox.shrink`，不会遮住当前页。
- 已访问槽位不移动索引；`IndexedStack` 和 `_contentKey` 仍在原位置，页面 State、ScrollController、FocusNode、筛选/分页字段均由原页面继续持有。
- `_handleBack` 仍只处理遥控/键鼠输入：内容区 → 当前导航节点 → 首页 → `SystemNavigator.pop()`；触屏手机仍直接交系统。当前没有外部深链或初始 tab 入口需要额外预热槽位。
- `WatchFeedScreen` 首次进入时才建立 `homeFeedProvider(_feedKey)` 监听；`active` 为当前 index 2 且非遥控导航焦点时 true，和原本切到看剧后的 active 语义一致。离开看剧时父壳更新 `active=false`，不会因页面从未初始化而丢失取消/释放逻辑。

## P1：外观偏好启动异常降级（已实施）

### 12 问审查

1. **原始逻辑**：基线 `lib/app_state/appearance.dart:11-19` 直接 await `SharedPreferences.getInstance()` 并读取字符串，没有异常边界；`lib/main.dart:79` 在 `runApp` 前直接 await `loadAppearance()`。
2. **原因**：SharedPreferences 插件未注册、原生存储损坏或读取异常会把 Future 错误传回 `main`，阻止 UI 进入 `runApp`；其它启动偏好加载器已有各自 catch，外观加载是遗漏。
3. **触发条件**：Android 本地偏好通道不可用/抛错，或测试/裁剪壳未注册 SharedPreferences 插件；正常存储读取不触发 catch。
4. **额外开销**：正常路径只多一个同步 try/catch 边界；异常路径写入内存默认 `ThemeMode.system`，不做重试或额外 I/O。
5. **减少工作**：异常场景不再中止整个启动链，继续执行后续偏好恢复、`runApp` 和现有默认主题路径。
6. **行为变化**：只有无法读取外观时才从“启动失败”变为“使用系统主题启动”；可读的 `light`/`dark`/其它值行为与格式完全不变。
7. **异步竞态**：无新增异步操作；catch 在同一个 `loadAppearance` Future 内完成，后续 `main.dart` 顺序不变。
8. **其他平台**：所有平台共享同一 app_state 函数；桌面/iOS 正常读取路径不变，插件异常时同样安全回退。
9. **用户数据**：不写入、不清除、不迁移 SharedPreferences；一次读取失败不会覆盖磁盘值，下次成功读取仍可恢复用户主题。
10. **回归风险**：低。唯一可见变化是异常读取时不再黑屏/停在启动前；默认回退与 `appearanceMode` 初始值一致。
11. **静态可确认**：工作树 `lib/app_state/appearance.dart:11-25` 的 try/catch 覆盖 `getInstance`、`getString` 和解析赋值，catch 明确 `appearanceMode.value = ThemeMode.system`；`main.dart:79` 调用点无需改契约。
12. **需真机验证**：Android 清除/损坏应用偏好、插件通道异常和冷启动场景；确认仍能进入首页且系统主题正确，正常 light/dark 偏好仍能恢复。

## P1：RuntimeConfig 启动边界兜底（已实施）

### 12 问审查

1. **原始逻辑**：基线 `lib/main.dart:100-104` 在 SDK 可用时直接 `await RuntimeConfig.applyCached()`，随后 `unawaited(RuntimeConfig.load())`；`lib/services/runtime_config.dart:126-145` 的缓存读取与 `:191-197` 的后台读取前置 `SharedPreferences.getInstance()` 不覆盖所有异常。
2. **原因**：偏好通道异常会把缓存 Future 错误传回 `main`，阻断 `runApp`；后台刷新前置异常也可能成为未处理 Future，污染全局错误诊断。
3. **触发条件**：Android 本地存储通道异常、损坏/不可读偏好，或后台刷新执行期间插件异常；正常缓存和网络请求不改变。
4. **额外开销**：正常路径只增加同步 try/catch 和一个 `_loadRuntimeConfigInBackground` async 边界；不增加网络请求、字段或默认值。
5. **减少工作**：异常路径从“中止启动/未处理 Future”变为“使用 `RuntimeConfig` 现有内置默认值继续启动”，后台失败仅记录固定诊断事件。
6. **行为变化**：缓存无法读取时本次会话继续使用原有内置 signer/channel 默认值；若后台刷新成功，后续创建的 SDK 客户端仍可读到刷新后的 notifier。正常成功缓存、网络刷新和配置字段解析完全不变。
7. **异步竞态**：`applyCached` 仍在 `runApp` 前等待；只在异常时放行默认值。后台调用由 `_loadRuntimeConfigInBackground` 捕获，未新增并发调用或取消逻辑。
8. **其他平台**：仅 main.dart 公共启动边界变化；Linux `sdkAvailable` gating、Windows/macOS windowManager、MediaKit 初始化和 iOS 行为均未改。
9. **用户数据**：不写入、删除或迁移任何 RuntimeConfig/SharedPreferences 数据；只在异常时跳过本次缓存应用，保留磁盘值供后续恢复。
10. **回归风险**：低到中。若缓存读取临时失败，SDK 可能在首个客户端创建前仍使用内置默认 signer；这与此前启动失败相比是有意的可用性优先取舍，正常成功路径无变化。
11. **静态可确认**：工作树 `lib/main.dart:102-109` try/catch 包围 `applyCached` 并记录 `runtime_config_cache_failed`；`:113-114` 改走 `_loadRuntimeConfigInBackground`；`:139-145` helper 捕获 `RuntimeConfig.load` 并记录 `runtime_config_load_failed`。未修改 `RuntimeConfig` 字段、默认值、签名或数据格式。
12. **需真机验证**：模拟/注入 Android SharedPreferences 通道异常后确认仍进入首页；验证正常缓存 signer/channel 仍在首个 SDK 客户端创建前可用；后台刷新失败只进诊断事件而不触发全局未处理错误。

## P2：启动链复核（未改，保留兼容性）

`lib/main.dart:44-146`（基线/工作树）关键顺序：`WidgetsFlutterBinding.ensureInitialized()`；桌面平台才 `await windowManager.ensureInitialized()`（:62-64，Android 调用会触发 MissingPluginException 并造成 v1.1.0 黑屏）；`MediaKit.ensureInitialized()` try/catch（:65-73，失败只记录并放行 UI）；性能探针提前分支（:74-77）；随后串行 `loadAppearance`、`loadProfile`、`loadPlaybackPrefs`、`loadBossKeyPrefs`、surface compat 自动探测及 `applySurfaceCompat`、其余偏好恢复（:79-96）；SDK 可用时 `RuntimeConfig.applyCached()` 失败被边界捕获（:100-109），后台刷新通过 `_loadRuntimeConfigInBackground`（:111、:140-145）捕获异常；Telemetry 记录后 `runApp`（:113-127）；Android TV 探测放在 `runApp` 后（:128-130）。

源码上可见的等待是多个偏好函数逐个 `await`，以及 Android surface-compat 的两次原生通道调用。不能简单用 `Future.wait`：这些函数共享 `SharedPreferences` 单例但有写入/异常降级语义，且 surface compat 必须在任何播放器创建前下发；Android 手机首屏不应为了“并行”引入播放器输出竞态。所有 `load*` 函数均已有内部 catch，`loadAppearance` 已在工作树 `lib/app_state/appearance.dart:11-25` 补齐系统主题回退；`RuntimeConfig` 的 main 边界也已在 `lib/main.dart:102-114` 捕获缓存/后台异常。MediaKit 与桌面 windowManager 的 gating 是事故修复，不能移除。由于没有真机启动 trace，本轮不宣称串行等待是确定 P1，也未并行化启动契约；后续若要优化，应先用真机测量各 await 的实际耗时，并设计“播放器创建前的 surface compat ready gate”。

`lib/screens/app_shell.dart:285-289` 的 `ref.watch(webDavSyncProvider)` 继续在 AppShell build 中触发 WebDAV controller 常驻初始化；这是产品要求（启动挂监听与每日检查），不能因页面懒加载移到 Following 页。

## P3：详情页批量下载合并入队（已实施协调项）

### 12 问审查

1. **原始逻辑**：基线 `lib/screens/drama_detail_screen.dart:845-855` 在 `_downloadSelectedEpisodes` 循环里对每个可播放分集调用 `manager.enqueue(widget.drama, episode)` 并递增 `queued`。
2. **原因**：批量操作会重复触发队列更新/通知；每个调用的业务处理仍需保留，但可以把批内合并通知交给 DownloadManager。
3. **触发条件**：用户在详情页勾选多集并点击批量下载；单集长按 `lib/screens/drama_detail_screen.dart:813-835` 未改。
4. **额外开销**：基线每集进入一次 enqueue 调用；本改动在详情页分配一个有界（用户勾选数量）`List<EpisodeInfo>`，一次调用 `enqueueAll`，具体任务执行/状态通知由 providers-download 实现负责。
5. **减少工作**：详情页只向 manager 发送一次批次请求；保留 `_downloadSelected` 的迭代顺序、越界判断和 `episode.playable` 判断。
6. **行为变化**：用户可见提示仍为 `已加入下载 $queued 集`，`queued == selected.length`；不改变单集入口、下载格式或任务数据。
7. **异步竞态**：详情页调用点本身无新增 await；enqueueAll 需按 services-download 约定跳过重复/活动/取消收尾中的 id，并以一次批合并通知、随后沿用逐项 running/failed 状态。调用方在 providers 方法落地前会暂时无法通过静态分析，这是已知协调状态。
8. **其他平台**：详情页是公共 Dart 页面；仅改变队列批次入口，平台下载实现继续由原 manager 处理，不触碰 Android/桌面下载路径。
9. **用户数据**：不改下载 ID、路径、文件格式、持久化或任务状态契约。
10. **回归风险**：中低，依赖 `DownloadManager.enqueueAll(Drama drama, Iterable<EpisodeInfo> episodes)` 签名和语义准确落地；若 providers 端未合入，`manager.enqueueAll` 会产生编译错误。选集为空时仍发一次空批次，具体 manager 应无副作用并保持原 SnackBar 文案。
11. **静态可确认**：工作树 `lib/screens/drama_detail_screen.dart:845-857` 已是 `selected.add(episode)` → `manager.enqueueAll(widget.drama, selected)` → `queued = selected.length`；单集 `manager.enqueue(widget.drama, episode)` 仍在 :831，未改。
12. **需真机/集成验证**：真实 DownloadManager 下批量选集顺序、重复任务跳过、活动任务保护、失败状态展示、取消收尾竞态、跨 Android/桌面下载路径；至少跑 providers/download widget/unit tests 后再合入。

## 未处理项与原因

- **未把 main.dart 多个 await 并行化或移到 runApp 后**：surface compat 原生设置必须早于播放器，偏好值需在 UI/播放器读取前一致；windowManager/MediaKit 还有已知平台异常历史。需要真实 trace 和 ready gate 设计，不能仅凭源码做激进改动。
- **RuntimeConfig 服务内部仍无 catch**：本代理已在 `lib/main.dart:102-114` 包裹启动缓存与后台刷新边界，未修改不在所有权内的 `lib/services/runtime_config.dart`；若未来该服务在其他调用点被直接 await，调用方仍需自行决定异常策略。
- **未改 `watch_feed_screen.dart` 的 active/lifecycle 协议**：当前 AppShell 仍通过同名 `active` 参数更新，调用兼容；该文件不在本代理所有权且已有复杂的播放器取消/后台/定时关闭保护。
- **未对首页/分类内部 setState、provider select、图片解码尺寸做跨文件重构**：本轮静态审查未找到比一级页全量预构建更确定且低风险的 Android 手机收益；页面细节改动需分页面真机 profiling。
- **未改 `lib/app.dart`**：MaterialApp 主题、折叠桥接、旋转和 FocusRing 均是跨平台公共壳，当前没有可证明的启动收益可抵消回归风险。

## 回归风险与建议验证清单

1. 在 Android 手机真实包上冷启动，确认首帧首页无额外白屏；记录首次启动与已缓存启动的 trace（至少覆盖 SharedPreferences、surface compat、`runApp`、首页首帧）。
2. 首次依次进入分类、看剧、榜单/最近更新（宽窗）、追剧、我的；确认每页只在首次进入请求，返回后滚动/筛选/焦点保持。
3. 看剧页：首次进入能自动播放；回首页再回看剧不重复创建不必要播放器；遥控/键盘焦点停在导航时暂停，触屏返回不被导航焦点逻辑拦截。
4. 详情页批量下载：选集顺序、不可播放/越界过滤、重复/活动任务、失败/取消恢复；确认 SnackBar 数量与实际 accepted 任务语义符合产品约定。
5. 运行 `flutter analyze` 与受影响测试（至少 `test/desktop_side_nav_test.dart`、`test/feed_route_cancel_test.dart`、详情/下载相关测试）；本环境缺 Flutter，当前未运行。

## 协调需求

- `services-download`：合入 `DownloadManager.enqueueAll(Drama drama, Iterable<EpisodeInfo> episodes)` 后核对 `lib/screens/drama_detail_screen.dart:856` 调用签名；确保空批次、重复/活动/取消收尾中的 id 与一次通知语义明确。
- `lead`：集成前复核与其他代理对 `lib/screens/watch_feed_screen.dart`、`lib/widgets/danmaku_layer.dart` 等工作树改动无冲突；本代理未修改这些文件。
- 若产品需要外部深链或通知点击直接打开非首页一级 tab，请在 `AppShell` 增加带初始 index 的契约，并在初始化时同步 `_visited[initialIndex] = true`；当前 `lib/app.dart:50` 仅以 `const AppShell()` 作为 home，无该入口。
