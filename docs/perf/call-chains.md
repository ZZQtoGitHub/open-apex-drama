# ApexDrama｜Android 手机端 20 条调用链

依据 `perf/android-mobile` 当前工作树，非 `baseline-2400da1` 的旧行为。定位相对 `lib/`，同一文件多处用逗号分隔。`→` 表示先后，`∥` 表示可重叠；编号列出入口和分支，不代表每步都阻塞。

**计数口径**：默认 SDK 模式、冷键、一次成功执行，按 Dart 调用 SDK 的次数计，不把图片、SDK 内部往返、播放器 Range/重定向算作固定请求。命中缓存或加入同键在途请求，新增次数为 0；Mock 不发真实目录请求。重试、拉流和后台任务另列。以下缩写供跨链相加：

- **E**＝一个剧/季的分集链，冷时 1–50 页，见 §7；**D**＝本集弹幕，关闭并延期或同键合并为 0，否则 1–30 页，见 §8。
- **R**＝一次前台取址，通常 1 次解析；**r**＝一次普通 `resolve`，通常 1 次解析。命中均为 0，退避、全坏流重取见 §19。预取下一集不计入当前集首播的阻塞步骤。
- **W**＝一次满足条件的 WebDAV 同步；未配置或节流时 0，细分见 §15。UI 项描述订阅和 `setState` 的影响范围，不是实测重建次数。

### 1. 应用启动与初始化（进程冷启）
1. `main.dart:44,63,66` `main` — 初始化 binding、错误记录和 MediaKit；窗口插件仅桌面调用，探针构建另走 `runApp`（76）。
2. `main.dart:79,86,87,96` `load* / applySurfaceCompat` — 逐项等偏好，先读播放配置、判设备兼容，再下发输出选择，早于播放器创建。
3. `main.dart:103,111,113,114,130` `applyCached → runApp` — 等磁盘配置，**在 runApp 前发起但不等待**网络刷新与启动统计；`ProviderScope` 包裹 `ApexApp`，随后异步识别电视。
4. `app.dart:13,43,50` `ApexApp.build` → `screens/app_shell.dart:52,240,306` `_buildPageSlots` — 首帧七槽只挂首页，其他首次访问挂载后由 `IndexedStack` 保留。
5. `screens/app_shell.dart:138,145,148,205` `addPostFrameCallback` — 等通道引导结束再发起更新检查和自动同步；镜像测速不阻塞检查。
- 串行/并行：上述偏好逐项 `await` 是现状；引导与更新弹窗必须错开。首页请求、配置刷新、首帧后任务可重叠。
- 网络请求数：`runApp` 不等远端；首页见 §2。后台配置 0–4（`services/runtime_config.dart:70,186`），统计 0–1（`services/telemetry_service.dart:33`），更新 0 或 1 次 API＋0–4 次回退（`services/update_service.dart:94,174`、`services/update_manifest.dart:30`），测速 0–3（`services/update_mirror_probe.dart:72`、`services/update_mirrors.dart:26`），另有 W。
- UI 重建面：主题 notifier 影响 `MaterialApp`；`_index/_visited`、焦点和 `webDavSyncProvider` 影响壳（`screens/app_shell.dart:212,289`）。
- 资源与异步：壳 `dispose` 移除焦点监听、释放导航节点（`screens/app_shell.dart:89`）；挂起的引导、更新回包检查 `mounted`，后台刷新不随 Tab 取消。
- 可复用/可并行机会：同一次启动两处读版本号，见文末候选 A；不要把网络配置刷新改成首帧屏障。

### 2. 首页加载（首挂载、切频道或换一换）
1. `screens/home_screen.dart:69,81,131` `_feedAsync / _shuffleFeed / _retry` — 监听频道＋游标；换页、回首页或本地轮转，重试只失效当前键。
2. `providers/data_providers.dart:290,332,350` `HomeFeedKey → homeFeedProvider → _loadFeed` — 四个固定频道首键保活，其他页走限量窗口。
3. `data/repository/sdk_repositories.dart:79,85` `discoverFeed` — 映射频道后 `discover`；空页、接口异常或未接入时走 `providers/data_providers.dart:391` `_fallback`，仅返回演示首页。
4. `screens/home_screen.dart:265,816` `_RecentUpdatesRow` — 单独监听当日上新，走 `data/repository/sdk_repositories.dart:662` `newReleases`。
- 串行/并行：推荐与上新相互独立；下一页需要上一页游标，未加载完的换页点击不推进。
- 网络请求数：一个新键 1 次推荐；上新行首次取当日 1 次；本地轮转 0，降级不追加真实请求。
- UI 重建面：频道、游标、轮播页码和 feed 状态影响首页；上新响应只通知该行的 Consumer。
- 资源与异步：`screens/home_screen.dart:63` 释放轮播 `PageController`；切 Tab 不等于销毁页面，首键仍可被刷剧页使用。
- 可复用/可并行机会：§13 与首页共享“推荐”空游标键；降级续页不进成功窗口（`providers/data_providers.dart:345`）。

### 3. 分类页面（首次进入、切筛选或加载更多）
1. `screens/category_screen.dart:74,196,224` `initState / _toggle / _selectionsKey` — 恢复体裁，切场景重置分页，键和值分别排序生成稳定字符串。
2. `screens/category_screen.dart:270,282` `build` → `providers/data_providers.dart:212,238` `filterPanelProvider(scene) ∥ filterResultProvider(selectionsKey)` — 面板与首屏分开监听，均禁自动重试。
3. `data/repository/sdk_repositories.dart:390,357` `shortFilterPanel / shortFilter` — 真正走筛选接口，空命中按空页；`screens/category_screen.dart:102` `_loadMore` 直接读仓库续页、按剧 ID 去重。
- 串行/并行：两个 `watch` 互不等待；续页受 `_loadingMore`、游标和 `_pagingGeneration` 约束。
- 网络请求数：新场景面板 1＋新组合筛选 1；同场景新组合只加 1；每次有效续页 1。
- UI 重建面：面板、结果、选项或追加页改变时分类页重建；新面板未到沿用 `_lastGroups`。
- 资源与异步：追加数组在页面；`_resetPaging` 递增代次（`screens/category_screen.dart:92`），过期/退页回包不写 UI，但网络未取消。
- 可复用/可并行机会：首屏 family 非自动释放，重复筛选可复用；组合数没有这里的 TTL 上限，长会话占用需真机验证。

### 4. 搜索与联想（打开、输入、提交、翻页）
1. `screens/search_screen.dart:539,160,176,710` `searchHomeProvider / _onChanged` — 空态读热搜；取消旧 Timer，非空输入稳定 350 ms 后监听 `suggestProvider(prefix)`。
2. `screens/search_screen.dart:237,777` `_submit` → `providers/data_providers.dart:185,194` `searchResultProvider(query)` — 取消联想计时、异步记历史，以词为键创建结果流。
3. `data/repository/sdk_repositories.dart:119,132,218` `searchPage → _searchDetails` — 搜索后过滤无集数项，用去重 ID 批量补封面/类型/多季标志；这一步之后才可能有预览。
4. `data/repository/sdk_repositories.dart:166,170,172` `onPreview → Future.wait` — 仅有待探测合集时先发预览，再并发补季数；全部失败复用原对象，流用 `distinct` 去重。
5. `screens/search_screen.dart:193,206` `_loadMore` — 直接请求最终页，不发预览；检查 `mounted` 和已提交词，再追加去重结果。
- 串行/并行：搜索 → 批量详情 → 0–3 个季数探测并行；翻页需游标。切词不等待旧词。
- 网络请求数：热搜 1、每个实际联想新键 1（`data/repository/sdk_repositories.dart:312,302`）；每个搜索页 1 搜索＋0–1 批量详情＋0–3 多季。
- UI 重建面：草稿、联想词、提交词、加载更多和各 `AsyncValue` 影响搜索页；首屏预览与最终页至多两次数据发射，不是两次搜索。
- 资源与异步：`screens/search_screen.dart:86` 取消 Timer、释放焦点与输入控制器；`providers/data_providers.dart:199,201` 请求完成后关闭 `StreamController`，旧请求可跑完。
- 可复用/可并行机会：季数按合集 ID（缺失用剧 ID）合并在途；已知季数的卡片可复用，勿为所有结果并发探测。

### 5. 榜单（首页点榜单、切一级分类或二级榜）
1. `screens/home_screen.dart:110` `_openRank` — 手机窄屏压入 `RankScreen`，宽布局可切壳内榜单槽。
2. `screens/rank_screen.dart:30,41,43,57` `_pageAsync / _onContentSelected / _onBoardSelected` — 初始双空，切分类清空榜 ID，点具体榜写入两级 ID。
3. `providers/data_providers.dart:146,149` `RankPageKey → rankPageProvider` → `data/repository/sdk_repositories.dart:696,699` `rankPage → shortRank` — 按两个 String 字段的记录值缓存，一次返回菜单和条目。
4. `data/rank_mapper.dart:18` `rankPageFromRanking` → `widgets/rank_menu.dart:61,77` `contentIndex / boardIndex` — 保留两级菜单，优先以服务端回显定位；`screens/rank_screen.dart:177,65` 记住菜单和榜类型，原分类被回退后再点同一请求分类可显式重取。
- 串行/并行：不另发菜单请求；同键加载中不重复触发上述重试。
- 网络请求数：每个冷键 1 榜单，服务端回退本身不加请求；手动重取再 1。
- UI 重建面：`_ids` 与 `AsyncValue<RankPage>` 影响榜单页；等待默认榜时使用历史菜单与占位骨架。
- 资源与异步：本地 Map 跟页面；回退结果可在当前监听中显示，非空请求字段不匹配则不加保活（`providers/data_providers.dart:159`），离开后可重试。
- 可复用/可并行机会：按记录值复用相同请求；不可强行把服务器默认榜与显式榜合并成同一缓存键。

### 6. 短剧详情（点剧卡或切季）
1. `screens/drama_detail_screen.dart:27,75,82,98,105` `openDramaDetail → build` — 先用传入卡片；同时监听详情、历史、当前剧/季分集和收藏态，按最近观看或手选季定位。
2. `providers/data_providers.dart:268` `seriesDetailProvider` → `data/repository/sdk_repositories.dart:427,439` `seriesDetail → _fetchDetail` — 先查缓存、合并同剧在途，未命中再聚合。
3. `data/repository/sdk_repositories.dart:446,448,451,454` `getSeries → seriesRecommend ∥ seasons ∥ _recommendPool` — 取类型后创建三个 Future，再逐个等；季接口异常用空合集。
4. `data/repository/sdk_repositories.dart:519,537,547` `_recommendPool → _fetchPool` — 按类型共享频道候选，最多三页，失败保留已有页；整个详情失败有旧值则回旧值。
- 串行/并行：首轮详情与 §7 分集不互等；详情返回后若选中另一季，会换分集键。候选池需类型，内部游标串行。
- 网络请求数：冷详情 1 详情＋1 推荐＋1 多季＋0–3 频道，另加初始 E；切到不同未缓存季再加 E。命中聚合缓存不重新拉推荐。
- UI 重建面：四个订阅均在详情页；`_selectSeason` 重置临时集号，加载/失败仍可显示原卡片。
- 资源与异步：季条控制器、集号焦点分别在 `screens/drama_detail_screen.dart:434,784` 释放；未等完的聚合可继续填仓库，页面重试只失效 provider。
- 可复用/可并行机会：推荐与多季仅需剧 ID，当前仍在 `getSeries` 后启动，见候选 B。

### 7. 分集信息（详情预取、播放前等待或仓库直读）
1. `screens/drama_detail_screen.dart:98,121` `watch / read(.future)` → `providers/data_providers.dart:257,261` `episodesProvider(seriesId)` — 共用同一季结果，非空才额外保活。
2. `data/repository/sdk_repositories.dart:774,779` `SdkPlaybackRepository.episodes` — 取新鲜列表或共享同键在途；播放器/刷剧直读同一个仓库，不经过该 family。
3. `data/repository/sdk_repositories.dart:819,827` `_fetchEpisodes → listEpisodes` — 每页请求 100 条，按响应顺序映射追加；无更多、空游标或 50 页停止。
4. `data/repository/sdk_repositories.dart:784,793,801` `_keepStale` — 空结果或异常时有旧值则沿用并顺延 TTL；无旧值时空表照返，异常抛出。
- 串行/并行：同季游标依次传递，不猜下一页；不同剧可各自取数。
- 网络请求数：E；`providers/data_providers.dart:253` 对抛错另允许两次 600 ms 后重试，每次可重走分页；仓库直读没有这层重试。
- UI 重建面：详情分集区随页面订阅重建，`_preparingPlayback` 决定按钮禁用；仓库自身不通知控件。
- 资源与异步：在途 Future 完成后按身份从表中移除（`data/repository/sdk_repositories.dart:1075`），离页不打断 SDK 翻页。
- 可复用/可并行机会：详情已有分集时进入播放仍读仓库，通常仅查内存；不要将两次方法调用直接计为两组网络。

### 8. 点击播放到视频起播（详情立即播放或选集）
1. `screens/drama_detail_screen.dart:345,110,121,157` `playAt` — 防连点，等当前季分集；异常时失效同键，空集不跳转，非空才带季、目标集号和 `assumePlayable` 进播放页。
2. `screens/player_screen.dart:65,85,95` `openPlayer` — `Navigator.push` 创建 `PlayerScreen`，返回值要等退页；历史选集号不等于传入秒级续播位置。
3. `screens/player_screen.dart:1301,1423,1379` `initState → _buildPlayer → _boot` — 先挂生命周期和滑动控制器，再建主路、订阅事件并启动；`player/player_environment.dart:255` `createPlayer` 产出 Player、VideoController、探针，Android 默认 embed（`player/video_output.dart:47,62`）。
4. `screens/player_screen.dart:1973,1987,2023,2037` `_boot` — 生成令牌；若旧主路正在销毁，等其完成再接管。撤错误订阅、置加载态，常规路径再读 `repo.episodes`，按集号匹配，找不到取首集；空表报错。Android 快路径见 §10。
5. `screens/player_screen.dart:2101,2103,2108` `_localBundleIfDownloaded → _pickStream` — 本地优先，其次可播的直重试/相邻预取包，否则走 `data/repository/sdk_repositories.dart:908` `resolveForPlayback`；纯不可解码的在线结果显示错误。
6. `screens/player_screen.dart:2139,2150,2153` `endOfFrame` — 普通开流让视频层入树，等帧末再等 350 ms；仅 Android 快路径且旧流和尺寸有效时跳过此段，macOS 帧末有超时兜底。
7. `screens/player_screen.dart:2176,2190,2198,2212` `_listenOpenError → setProperty → open` — 在线先挂错误订阅，按需配置媒体参数与线上 UA，再 `open(play:false)`；本地文件不经 CDN。
8. `screens/player_screen.dart:2239,2242,2247,2255,2277` `setVolume → setRate → seek? → play?` — 仅 `resumeFrom > 0` 走 `screens/player_screen.dart:1884` `_durationWhenLoaded`：已有时长即用，否则最多等 6 秒；已知时长钳位，未知仍按原目标跳转。普通首播默认从零起。
9. `screens/player_screen.dart:2287,2300,2302` `_loadDanmaku ∥ _persistProgress ∥ _prefetchNext` — 先发弹幕任务，再撤加载/连播过渡并发起进度写入和预取；三者均不阻塞返回。下达播放命令不等于已见首帧。
10. `screens/player_screen.dart:3521,3526,3535,3554` `_loadDanmaku / _toggleDanmaku` — Android 手机关弹幕时只记目标，开启补拉；同剧同集只合并在途，代次、剧集和挂载均匹配才接收。
- 串行/并行：先确定 episodeId 再取址，媒体参数必须早于开流；带跳转时必须先等加载信号再 seek，不能把 play 提到 seek 前。§6 的推荐不在此等待链上。
- 网络请求数：从详情点击通常新增分集 0（已取或在途）；直接冷进为 E。当前集解析本地/可复用为 0，否则 R；在线一次 open，实际 CDN 往返不定。随后 D（`data/repository/sdk_repositories.dart:1005,1014` 按游标取）、可选下一集 r。
- UI 重建面：详情按钮保持准备态直至路由返回；播放页加载、错误、尺寸、播放状态、弹幕列表变更触发 `setState`。进度不逐次重建整页（§9）。
- 资源与异步：主路和订阅由页面持有（§18）；`superseded` 结合令牌与 `_ownsMainPlayer`（`screens/player_screen.dart:1534`），丢弃过期操作，不取消已发 SDK 请求。
- 可复用/可并行机会：已有分集和同键解析可复用；Surface 等待与取址目前串行，能否提前等待取决于 Video 挂载时机，需真机验证，不能直接删延时。

### 9. 播放中进度更新（position / playing 事件）
1. `screens/player_screen.dart:1737,1741,1751` `_observeProgress` — 更新弹幕时钟和播停 notifier；位置还驱动清错、写进度、第二路与片头检查，暂停强制写。`_maybeCaptureLastFrame`（1161、1165）只在桌面抓片尾帧，与 Android 提升后的验帧不同。
2. `screens/player_screen.dart:323,1851,1871` `_persistProgress` — **5 秒节流在播放器，不在 WatchStore**。加载、错误、投屏或无有效进度时跳过；force 可越过时间限制，零位置仍需有效时长。
3. `providers/watch_providers.dart:29,34` `upsertWatchProgress` → `data/local/watch_store.dart:334,474` `upsertHistory → _saveHistory` — 合并、写偏好、通知，随后发布 `AsyncData`。
- 串行/并行：每次写先更新节流戳再异步落盘；事件回调不等前一次写完成，强制节点可与旧写交叠。
- 网络请求数：单次记进度 0；可能另触发 §11 预热和 §15 延迟同步，不是每 5 秒一次联网。
- UI 重建面：`screens/player_screen.dart:6771` 局部进度条监听位置；`widgets/danmaku_layer.dart:217,265` 校正时钟、驱动绘制；播停切换才另触发页级刷新（`screens/player_screen.dart:1274`），历史订阅者见 §15。
- 资源与异步：重绑前取消旧订阅；`widgets/danmaku_layer.dart:206` 解除监听、释放 Ticker、文本布局和时钟，已发持久化仍可完成。
- 可复用/可并行机会：`data/local/watch_store.dart:340,487` 已排序且更新表头时复用编码尾部，仍写完整历史字符串；非头部变更须失效。

### 10. 上下集切换（手动、滑动或自然播完）
1. `screens/player_screen.dart:4132,2829,2863` `_commitSwipe → _playNext / _playPrevious` — 投屏优先转给电视；本地拦切档中和越界请求，上一集不走提升。
2. `screens/player_screen.dart:1724,2581,2640` `_listenCompleted → _onStreamCompleted → _beginAutoAdvance` — 播完按定时关闭、自动连播或停留分流；季末另走 `_advanceSeasonAtEnd`（2605），必要时读详情。过渡用 10 秒 Timer 兜底恢复控件，不取消网络。
3. `screens/player_screen.dart:2657,2798,2816,2843` `_onEpisodeCompleted / _playNext` — 自然播完与手动下一集都先看第二路是否就绪；未就绪时 Android 自动连播直接切，iOS 竖屏保留滑动过渡。
4. `screens/player_screen.dart:4570,4605,4616,4646` `_preloadReady → _promotePreload` — 须有备用 Player、Controller 且匹配下一集；递增令牌、写旧进度、移交探针/播放器/控制器，重置健康与恢复额度，替换集号和媒体状态。
5. `screens/player_screen.dart:4664,4667,4675,4701,4708,4718` `_listenCompleted / _listenOpenError / _checkPromotedFrame` — 跳过 `_boot`，重绑完成、进度、尺寸、日志及在线错误，尝试写新进度；Android 手机旧路仍播时先发静音请求，新路恢复音量/倍速，发回零与播放命令（Windows 不回零）。
6. `screens/player_screen.dart:2850,2860,2877,2882` `_boot`（未提升）— 先发旧集强制写再改集号；自动连播或 Android 手动下一集已有暖头走快路径，目标可播才复用 `_episodes`（2033），URL 匹配才用回环地址；上一集普通开流。
- 串行/并行：先确定所有权再绑新路；写进度、旧路静音、提升时的回零均未 `await`，区别于 §8 的续播定位。提升后验帧、弹幕、下集预取与旧路清理可重叠。
- 网络请求数：提升当下分集/解析/重新 open 均 0；未提升按 §8（可复用 E、R）。两路后续均可能 D＋下一集 r；跨季可加 §6 详情和新季 E。
- UI 重建面：手动改 `_episode` 再加载，提升在一次状态切换中更换视频层与集号，控制层、过渡遮罩、弹幕各自更新。
- 资源与异步：`screens/player_screen.dart:4621,4731` 旧路若已在销毁不重复处理，否则延迟 300 ms 后依次停、销毁，再关捕获的旧回环服务；回调可晚于退页。
- 可复用/可并行机会：优先提升，其次暖头＋已出画 Surface，最后常规开流；手动切集旧路能否及时静音、提升后中途报错如何恢复需真机验证。

### 11. 下一集预加载与缓存（Android 正片已开、临近片尾）
1. `screens/player_screen.dart:4226,4239,4254` `_prefetchNext` — 有下一集且允许预取才做普通 `resolve`；正忙只记一次补跑，回包复查剧、集、退出状态，不为预取主动走前台换设备恢复。
2. `screens/player_screen.dart:1746,1747,4346,6585` `_maybePreloadNext → _maybePrefetchAndroidHead` — 每次位置推进先尝试第二路；Android 需前台、预期连播、主路不缓冲、未投屏，片尾 1–30 秒窗口（312、316、6470）。已持暖头不抢开第二路。
3. `screens/player_screen.dart:4404,4420,4435,4460,6514` `_preloadNext` — 复用下一集预解析包，缺失才 `resolve`；以代次和当前状态校验。Android 建第二路 embed，桌面 texture，iOS 不建（`seamlessPreloadEnabledForPlatform`，6503）。
4. `screens/player_screen.dart:4475,4511,4515,4538` `open(play:false) → preloadFirstFrameReady` — 静音设置后开流，每 100 ms 看宽高、时长均正，最多 5 秒；成功转交预加载字段，失败记目标集，未移交的局部资源由 finally 释放。
5. `screens/player_screen.dart:4287,4325,6473,6485` `_maybePrefetchAndroidHead`（替代路径）— 第二路空闲、正播且已解析，剩余 2–30 秒、领先缓冲 ≥2 秒、有效期足够；仅符合条件的渐进式 HTTP(S) 直链尝试暖头。
6. `player/episode_head_cache.dart:46,55,80,116` `prepare → _prepare → _serve` — 限时 4 秒取最多 1 MiB 前缀，校验后绑定本地回环；后续超出前缀的 Range 按需回源。它不是离线文件。
7. `screens/player_screen.dart:4753,4867` `_checkPromotedFrame → _rebuildAfterTextureBlack` — 提升后延迟 1.2 秒且在播、有进度才检查；明确软解或相隔 700 ms 两次黑帧才禁本场第二路并回退，截图失败不判黑。
- 串行/并行：地址先于开流/暖头；第二路和暖头是互斥尝试而非两路并抢，第二路失败后仍可能补暖。后台预热与当前播放重叠。
- 网络请求数：下集一般 r，第二路复用已有包或合并同 ID 在途，否则再走 r；另有一次预加载 open（CDN 不定）或一次前缀 GET，失败后改走暖头时两者可先后发生。
- UI 重建面：预解析只写字段；第二路成功 `setState`，`screens/player_screen.dart:5505` 在主画面后挂预加载 Video；暖头完成只记探针。
- 资源与异步：`screens/player_screen.dart:4275,4579,4595` 清预取、递增预加载代次，已移交的备用路先等 stop 再 dispose；`player/episode_head_cache.dart:188` 关闭客户端/服务端。切流 finally 只关非活动头（`screens/player_screen.dart:2361`）。
- 可复用/可并行机会：沿用同一解析包和探针角色，不要把“有宽高”当成已呈现图像；双路硬解能力、音频争用及切集首帧需真机验证。

### 12. 竖屏、横屏与全屏（点全屏或系统返回）
1. `screens/player_screen.dart:826,3229,3270` `_toggleFullscreen` — Android 手机（短边 <600）通常锁竖屏、`screenRotationTurns=1`、沉浸栏；已物理横屏则不重复旋转。iOS/Android 大屏走系统方向，桌面窗口另分支。
2. `app.dart:43` `ScreenRotationScope` → `player/screen_rotation.dart:72` `ValueListenableBuilder` — 在 Navigator 外层转整棵子树，转置虚拟尺寸，Android 同步旋转安全区，弹层也跟随。
3. `screens/player_screen.dart:3288,5314,860` `_resetScreenRotationIfAny / PopScope / _restorePortraitBeforePop` — 点退全屏直接复位；锁定时拦返回，手机全屏返回先还原方向和系统栏，最多轮询 1.2 秒再等 120 ms，最后 pop。
- 串行/并行：方向恢复先于返回；切换不等待重新取址，不重建 Player。
- 网络请求数：切方向自身 0；主动退全屏 400 ms 后可补一次下集 r（`screens/player_screen.dart:3294`）。
- UI 重建面：`_isFullscreen` 影响播放页，根旋转 notifier 影响布局与 MediaQuery 消费者，不仅是视频区域。
- 资源与异步：沿用控制层计时器；延迟预取检查 `mounted`，`dispose` 再兜底复位旋转和系统栏。
- 可复用/可并行机会：复用既有控制器；不能因退出时短边已跨 600 就省略旋转复位，折叠/侧孔屏需真机验证。

### 13. 上下滑推荐流（进看剧 Tab 或翻页）
1. `screens/app_shell.dart:251` `active` → `screens/watch_feed_screen.dart:1110,1145,1184` `listen / watch / PageView.builder` — 共享推荐首页；首页列表变化作废旧代次，按历史或日期轮转，降级页仅展示封面。
2. `screens/watch_feed_screen.dart:532,555,579,585` `_scheduleEnsureCurrent → _ensureCurrent` — 帧后复查可见、自动播放、失败集合和在途状态；命中已就绪当前路直接复播，否则先退旧路再准备新剧。
3. `screens/watch_feed_screen.dart:762,771,786,797` `_prepareMedia` — 拉分集，取首个可播集（没有则第一集），前台解析，再建 Player、Controller 和探针。
4. `screens/watch_feed_screen.dart:834,860,869,212` `_openMedia → _playCurrent` — 挂 Video 后等帧末＋250 ms，静音暂停开流，控制器最多等首帧 6 秒；音频队列中再查当前剧与可见性。
5. `screens/watch_feed_screen.dart:643,646,652,720` `_preloadNext ∥ _loadMore` — 当前就绪后预开下一部并按需补一页；临近最后两条再取，校验代次/游标，拒收降级页，用 `_feedIds` 增量去重。
6. `screens/watch_feed_screen.dart:898,930,968,274` `_onPageChanged / _pruneActionNodes` — 取消在途、暂停旧剧，给“看全集”请求焦点并帧后复查，仅留当前及相邻节点；匹配已就绪 `_next` 则提升，否则重走准备。
7. `screens/watch_feed_screen.dart:1002,1014,1017,1022,1029,1046` `_openFull` — 以解析到的集数补卡片，置 `_playerOpen` 并等预览暂停后再进 §8；正常返回重查当前剧，定时关闭则保持静默。
- 串行/并行：`screens/watch_feed_screen.dart:193` `_queueAudio` 串行化退役与发声；静音预热和翻页可重叠，不能让两个就绪回调同时开声。
- 网络请求数：推荐首页 0–1、每个新游标 1；当前剧和预开下一部各自最多启动一条 E＋R＋一次 open 的正常链，提升当下不重取该剧，不拉弹幕。
- UI 重建面：feed provider、索引、媒体引用、ready 和分页追加影响流页/相邻卡片；旧代次不覆盖新路。
- 资源与异步：`screens/watch_feed_screen.dart:255,380,475` 销毁移除观察者/键盘并回收节点及媒体；路由覆盖放掉所有路，切 Tab 仅保留已就绪当前路并暂停；在途 SDK 仍可返回。
- 可复用/可并行机会：先复用预开路；冷切时等待旧路释放后才查分集，若重叠只能提前数据获取，不能提前建第二个有声主路，需真机验证。

### 14. 播放器异常恢复（在线 error 或前台进度停滞）
1. `screens/player_screen.dart:1925,1936,1945,1956` `_listenOpenError` — 核对订阅、令牌、主路、销毁与投屏状态后撤一次性监听；回环失败同包直开，其他在线错误进 `_runRecovery`。普通开流透传本轮 `resumeFrom`，提升未传时读现场进度。
2. `screens/player_screen.dart:1459,1472,1487` `_stallTimer → PlaybackHealth.stalled` — 每秒检查，跳过销毁、加载、已报错、投屏及恢复中；仅前台在播或缓冲且未完播、位置不变达 20 秒才触发（`player/playback_health.dart:4,14`），带现场位置和播放意图。
3. `screens/player_screen.dart:2487,2493` `_runRecovery` → `player/playback_recovery.dart:23` `next` — 有备用地址先 backup，随后 refresh，最后 stop；无备用地址跳过第一步，两个动作每个会话各至多一次。
4. `screens/player_screen.dart:2499,2511,2531,2537` `_boot(forcedUrl) / _retryWithoutCache` — 备用地址仍经过 `_boot` 的取包逻辑；刷新先 `invalidate` 本集再 `_boot(isRecovery:true)`。两者重置健康计时，不补恢复额度（2080）。
5. `screens/player_screen.dart:1767,1781` `_maybeClearRecoveredError` — 当前已开剧集重新在播且位置改变可撤遮罩；只有向前超过报错位置才重置额度，回拖不赠送新一轮重试。
6. `screens/player_screen.dart:2219,2312,2339,2550` `open catch / _handleSwitchFailure` — 抛异常与流事件不同：回环抛错直重试、预取包异常可作废缓存、切档另有兜底；普通异常可直接展示错误。
7. `screens/player_screen.dart:1516,1567,1545,1558` `_maybeFallbackDecode → _rebuildWithSoftwareDecode` — 解码日志另触发软解重建，先 `_retireMain` 等旧路释放，校验代次后 `_detachRetiredMain` 再建新路；`_retryFromError`（1917）允许用户主动补建。
- 串行/并行：备用 → 刷新 → 停止是**后续失败事件逐次推进**，不是同时抢请求或一次调用全跑。`_recoveryBusy` 管停滞定时器；错误监听另靠取消与令牌隔离。
- 网络请求数：检测/stop 本身 0；直重试同包不新增解析。backup 通常命中但过期仍可有 R；refresh 通常新增 R。每次重开可能另有 E、一次 open，成功后按 §8 计 D 和下一集 r。
- UI 重建面：重开回加载态；额度耗尽写 `_error/_errorPosition` 并结束过渡，播放进度自行恢复可清错。
- 资源与异步：通常沿用主路，换流撤旧 error 订阅；定时器重建前及退出时取消，监听取消不撤销已开始的恢复或仓库退避。
- 可复用/可并行机会：优先复用当前包和备用 URL；勿在自动重开时重置计数，也不要并发 backup 与 refresh。提升路、坏网与 seek 交叠需真机验证。

### 15. 历史记录与收藏（播放写进度、点收藏或删除）
1. `providers/watch_providers.dart:16,23,63` `watchStoreProvider → HistoryNotifier / FavoritesNotifier` — 两个异步列表共用 `data/local/watch_store.dart:275` `WatchStore.load`；偏好不可用可降级内存，非持久库按需播种。
2. `providers/watch_providers.dart:29,69` `upsertWatchProgress / toggleFavorite` → `data/local/watch_store.dart:334,390` — 历史按剧合并倒序、上限 100；收藏可继承历史进度，删除或复活维护墓碑，落盘后发变更。
3. `providers/watch_providers.dart:93,108` `continueWatchingProvider / isFavoriteProvider` — 分别从历史筛未播完正进度、按剧 ID 判断收藏；不是重新读磁盘。
4. `providers/sync_providers.dart:98,268,278,287` `changes → _onStoreChanged → _triggerChangeSync` — 已配置且按改动模式才防抖 15 秒，最小间隔 2 分钟（`services/webdav_sync_settings.dart:85`），失败冷却 15 分钟；同步后失效两个列表（188、189）。
- 串行/并行：本地写完再发布列表，网络同步不阻塞按钮；同步运行中有后续变更可记待处理，不并发覆盖远端。
- 网络请求数：本地 0；W 每轮 1 GET＋按差异 0–1 PUT，目录缺失可加 MKCOL＋再 PUT，412 至多再两轮（`services/watch_sync_service.dart:59,61,124,178`、`services/webdav_client.dart:162,192`）。
- UI 重建面：详情、追剧及“我的”订阅列表/计数（`screens/following_screen.dart:488,529`、`screens/profile_screen.dart:190`）；播放页收藏图标订阅本剧布尔值（`screens/player_screen.dart:5145`）。
- 资源与异步：Store 广播流由同步控制器订阅；`providers/sync_providers.dart:100` 随 provider 清订阅、生命周期监听和两个 Timer，退详情页不会停全局同步。
- 可复用/可并行机会：复用同一 Store 与表头编码优化；同步写回 `applySyncedData`（`data/local/watch_store.dart:439`）不再广播，避免自触发循环。

### 16. 下载与离线播放（详情批量下载、单集下载或打开成品）
1. `screens/drama_detail_screen.dart:838,856` `_downloadSelectedEpisodes` — 筛出可播集送 `enqueueAll`；`screens/player_screen.dart:3421` `_downloadCurrentEpisode` 通过 `enqueue` 汇入同一管理器。
2. `providers/download_providers.dart:115,136,157,174` `enqueueAll → _pump` — 排除批内和占用中 ID，一次发布新增队列，FIFO 取任务并设 running；防重入，最多并行 2 个 `_run`（95）。
3. `providers/download_providers.dart:181,189,193,201,205` `_run` — 校验剧/集 ID，再前台解析、选可下载单文件流、解析根目录、写元数据；每段 await 后检查取消。HLS、DASH 等不入选（`services/download/download_media.dart:27,70`）。
4. `download/download_paths.dart:53` `resolveRoot` → `services/download/download_store.dart:139,160` `writeMeta` — 自定义目录优先，Android 默认私有目录；同一元数据路径经 `_metaLocks` 顺序读改写，不能用竞争写覆盖集号。
5. `providers/download_providers.dart:216,227` `DownloadTask.run` → `services/download/download_task.dart:77,178,225` `_runPlain / _openStream` — 每任务独立客户端，明文从零流式写 `.part`，累计 1 MiB 做 flush 背压；206 须覆盖完整范围，正文中断不拼备用源，空响应或已知长度不符不发布。
6. `services/download/download_task.dart:132,142,165,283,344` `_runEncrypted / _rangeFetch / _validatedRange` — 先读布局，再按默认 1 MiB 顺序取块、处理并写入；逐段核对范围、长度，仅当前任务首块范围、总长等校验相符才复用探测字节。
7. `services/download/download_task.dart:102,126` `rename / finally` → `providers/download_providers.dart:250,264` `refreshStore → _pump` — 写端完成且未取消才改名，关闭客户端；成功移出队列并失效索引，失败更新错误，最终释放占用并补位。
8. `providers/download_providers.dart:22` `downloadStoreProvider` → `services/download/download_store.dart:20,48,117` `scan / _scanDrama` — 被读取时扫描已知根，认带元数据的剧目录，合并 MP4、忽略半成品，异步清理超过 24 小时的残留。
9. `screens/downloads_screen.dart:166,171` `_play` → `screens/player_screen.dart:2037,2043,2369` `_boot / _localBundleIfDownloaded` — 带 `localEpisodeId` 仍先尝试分集；若分集抛错且本地存在才造占位集，正常拿到列表则按选中集 ID 查已知根，命中用文件 URI。空表与抛错不是同一路。
- 串行/并行：跨集最多两任务；同集从入队到取消收尾结束独占，元数据同路径串行，文件关闭后才改名。管理器无需等索引重扫完成才补位。
- 网络请求数：每个有效下载任务 R；明文一般 1 GET，开流备源可再 1。分块为布局探测次数＋实际数据块请求数－命中复用的首块，各 Range 可再试备源。离线文件命中本集解析/CDN 为 0，但仍可能 E、D 或下集 r，非整页零联网保证。
- UI 重建面：`screens/downloads_screen.dart:41,43,441` 索引、队列和单行进度分开监听；已知长度首个正进度/完成立即通知，中间约 100 ms 采样，未知长度完成前不定进度。
- 资源与异步：`providers/download_providers.dart:144,260,284` 应用级管理器退页不停；排队取消直接解占，运行取消标记并通知 `services/download/download_task.dart:70,112,126` 关闭本任务客户端，待 finally 解占。SDK 解析可继续；取消尽力删半成品，其他失败可能留 `.part`；不持久化任务队列。
- 可复用/可并行机会：复用播放解析缓存、单任务首块；`scan` 目前逐剧逐文件等待，只考虑有界并发并保持归并顺序，见候选 C。

### 17. 前后台切换（失焦、隐藏、恢复）
1. `screens/player_screen.dart:1304,1319,1305,1324` `AppLifecycleListener` — 正片 `onHide` 取消待用暖头并强制记进度，`onShow` 恢复控制层计时/沉浸栏，`onExitRequested` 等写入后允许退出。这里没有统一暂停/恢复主路。
2. `screens/player_screen.dart:1476,4290,4360,4423` `resumed` 检查 — 后台不判前台停滞、不新启 Android 暖头或第二路，正在准备的第二路回查状态；并不等于立即销毁已就绪的备用路。
3. `screens/watch_feed_screen.dart:390,402,424` `didChangeAppLifecycleState → _resumeAfterForeground` — 除 macOS 外首次离开 resumed 记播放意图并暂停；回来仅在原本想播、路由/Tab 可见且非定时关闭时复播或补调度。
4. `providers/sync_providers.dart:99,321,326` `_onAppResumed → _maybeAutoSync` — 独立判断同步模式、上次同步时间与冷却，不等 UI 恢复。
- 串行/并行：先记意图再暂停，连续 inactive/hidden/paused 不覆盖首次记录；本地记进度、刷剧静音、同步检查相互独立。
- 网络请求数：生命周期回调直接媒体请求 0；恢复时若需要重建流页媒体，按 §13 加 E＋R，另可 W；正片已开的 CDN 连接可能继续。
- UI 重建面：控制层显隐按需更新；刷剧可见性字段约束发声，实际开流/就绪才重建，订阅同步状态的壳另更新。
- 资源与异步：正片监听、流页 observer、同步监听分别由页面/Provider 释放；切后台不取消已发 SDK、下载或持久化。
- 可复用/可并行机会：复用已就绪媒体和统一 `_scheduleEnsureCurrent`，不能无条件 `play` 唤醒手动暂停、被覆盖或定时关闭的流。

### 18. 页面退出与资源释放（返回、定时关闭、路由覆盖）
1. `screens/player_screen.dart:5314,5329,2740` `PopScope / _closeForSleepTimer` — 普通返回按 §12 处理；定时关闭先置关闭标志、递增令牌、取消暖头、发起写进度和停播，再退路由，不依赖退场动画完成。
2. `screens/player_screen.dart:1623,1627,1633` `dispose` — 先标 `_disposing`，释放超分运行时、取消停滞 Timer、复位旋转并解除生命周期监听；全屏另恢复方向/系统栏。桌面还处理小窗、置顶和热键。
3. `screens/player_screen.dart:1665,1676` `_persistProgressSafe / cast.dispose` — 异步提交最终本地进度；有投屏时改记电视进度。`services/dlna/cast_controller.dart:270,279` 作废会话、停轮询、异步 Stop 后关传输，并停代理。
4. `screens/player_screen.dart:1679,1684,1687,1688` `removeHandler / cancel / dispose` — 清键盘处理、控件显隐与连播等计时器，释放截图、睡眠计时、滑动动画；改过亮度则异步复位。
5. `screens/player_screen.dart:1694,1695,4579,4595` `_clearPrefetch / _disposePreload` — 放掉待用及活动头、失效预热代次；已移交备用路等 stop 再 dispose，尚未移交的播放器由 `_preloadNext` 的 finally 负责（4562）。
6. `screens/player_screen.dart:1697,1702,1703,1706,1710` `cancel / release` — 撤完成、位置、播放、日志、错误、视频尺寸订阅，释放弹幕 notifier、焦点及探针；`player/player_environment.dart:130` 另撤探针自身订阅。
7. `screens/player_screen.dart:1714,1716,1718` `stop → dispose` — `_mainDisposal` 已存在时避免重复销毁，否则按顺序发命令，**没有等待 stop 完成**；此处没有另调 VideoController 的 dispose。
8. `screens/watch_feed_screen.dart:380,451,255,91` `didPushNext / _releaseFeedPlayers / dispose` — 路由覆盖即放掉三类媒体引用；真正销毁还解绑路由、生命周期、键盘、焦点和 PageController，媒体复用同一个释放 Future。
- 串行/并行：先阻止旧回调接管，再拆监听与播放器；备用路、刷剧路按各自顺序异步收尾，勿将主路“已发命令”误作 native 已释放完毕。
- 网络请求数：单纯本地销毁 0；有投屏传输对象时可加 1 次 Stop，最后进度可能延后触发 W。退回可见的刷剧页还可能重新开流（§13）。
- UI 重建面：退场后不再对已销毁页面 `setState`；保留的详情页、历史消费者和刷剧页仍可能因回包、返回值、路由事件刷新。
- 资源与异步：SDK 分页/退避、弹幕、持久化、300 ms 旧路回收、验帧延迟、在途 open 与应用级下载可晚于退页；`mounted`、令牌、实例身份防旧结果覆盖，并非传输取消。
- 可复用/可并行机会：沿用幂等释放与局部捕获的旧资源；快进快退、息屏定时关闭、从刷剧压入正片后返回须真机查是否残音或多实例。

### 19. 网络与缓存（一个新 family 键到 SDK）
1. `providers/data_providers.dart:44,66,76` `ref.watch(dataModeProvider)` — 选择目录、播放、榜单仓库。目录/播放通常经 `data/repository/sdk_repositories.dart:25` `_guardSdk` 取客户端、记录错误并翻译异常；榜单（696）自行取客户端和翻译。
2. `data/remote/openhongguo_service.dart:110,121,151` `client → _createClient` — 复用可用单例或共享一次创建，等运行配置就绪；客户端策略改变时旧实例延后释放，非每页创建新客户端。
3. `data/repository/sdk_repositories.dart:1075` `_dedupe` — 同表同键返回原 Future，结束只移除自身。详情按剧 ID（40 项/10 分钟），推荐池按类型（10 分钟），分集按季/剧 ID（20 项/10 分钟），分别独立合并（407、519、758、1130）。
4. `data/repository/sdk_repositories.dart:191,197,291` `_seasonKey` — 搜索补季数按合集或剧 ID；成功表、失败表各限 256，成功未设时间 TTL，失败冷却 10 分钟。
5. `data/repository/sdk_repositories.dart:738,871,889,953` `resolve` — 以 episodeId 查最多 128 项 FIFO；有失效时间须余量 >30 秒，无失效时间可续用；只写可播且代次仍匹配的结果。`invalidate`（880）仅清该集并递增 epoch。
6. `data/repository/sdk_repositories.dart:908,918,924,961` `resolveForPlayback → resolve → _resolveWithRetry` — 前台链与普通解析各有在途表；全不可解才再取一次，仍全坏再尝试设备轮换验证（`data/remote/openhongguo_service.dart:287,311` 有 1 分钟冷却）。
- 串行/并行：客户端初始化共享；不相干的键可重叠。一次 r 的可重试错误按 1/3/6 秒等待（`data/repository/sdk_repositories.dart:846`），全坏流分支依赖前一步结果，不能抢跑。
- 网络请求数：provider/仓库命中 0；普通 r 冷键 1–4 次解析；R 常见 1，全坏路径最多两轮 r＋0–1 次轮换验证解析，客户端创建/SDK 内部请求另计。重启 `_boot` 是新一轮，不与这里的上限混算。
- UI 重建面：缓存 Map、在途表不通知控件，只有上层 `AsyncValue`、结果流或页面回调发布变化。
- 资源与异步：仓库跟随数据源实例，SDK 服务单例生命周期更长；`invalidate` 不取消旧 Future，epoch 和身份检查保护新结果。Android 解析日志另入队（`data/repository/sdk_repositories.dart:1055`）。
- 可复用/可并行机会：播放、下载、刷剧前台取址都可加入同集请求；普通预取不绕过仓库。失效 provider 不等于清仓库，计时窗口也不等于自动刷新。

### 20. Riverpod 依赖图（挂载、失效或切换数据模式）
1. `main.dart:115,118` `ProviderScope` → `providers/data_providers.dart:39,42,64,74` `dataModeProvider` — 以下箭头从被依赖项指向订阅者：模式 → catalog / playback / rank 三仓库 → 相应数据 provider → 页面。
2. `providers/data_providers.dart:167,172,185,211,238,268,277,332` `catalogRepositoryProvider` → 热搜（无键）、联想/搜索（String）、面板/结果（场景/排序串）、详情（剧 ID）、上新（日期串）、首页（`HomeFeedKey(channelLabel,cursor)`）。除首页外的这些 family 键均为 String。
3. `providers/data_providers.dart:149,257` `rankRepositoryProvider → rankPageProvider(RankPageKey)`；`playbackRepositoryProvider → episodesProvider(String)`。播放页和下载任务按需 `read` 仓库，不是全程 watch 模式。
4. `providers/watch_providers.dart:23,63,93,108` `watchStoreProvider.future → history / favorites → continueWatching / isFavorite(String)`；`providers/sync_providers.dart:94` 同步也 watch Store。目录推荐只 `read` 历史快照（`providers/data_providers.dart:57`）。
5. `providers/download_providers.dart:22,104,284` `downloadManagerProvider / downloadStoreProvider` — 管理器显式失效磁盘索引；队列和单行进度是 ValueNotifier，不是两个 Riverpod family。
6. `providers/data_providers.dart:86,104,127` `_Window / _retain / _request` — 请求中临时保活，成功且通过条件后另建限时链接；每个容器按类 FIFO 释放，计时从成功保留开始，不是最后一次离开页面开始。
- 串行/并行：依赖变更驱动重新计算；独立 family 可并发，`read` 不建立持续订阅。热搜、面板、筛选、上新未声明自动释放；收藏布尔 family 无额外保活。
- 网络请求数：依赖图本身 0；仅实际执行的叶请求按 §§2–8、13、16、19 计，多个消费者 watch 同一实例不乘次数。
- UI 重建面：模式切换影响订阅对应仓库的页面；只读快照不跟随历史每次写入重新拉详情。主题、旋转与播放时钟由 notifier 另管。
- 资源与异步：额外保活上限/时长：联想 16/30 秒，搜索 8/5 分钟，榜单 16/5 分钟，详情 40/10 分钟，非空分集 20/10 分钟，非降级续页 8/5 分钟；固定频道首页单独保活。`onDispose` 清 Timer，关闭链接不会强制刷新仍在监听的页。
- 可复用/可并行机会：先分清 provider、仓库和页面本地三层所有权；`IndexedStack` 中仍挂载的页可能继续持有监听，不能把保活上限当作全局条目硬上限。

## 静态可确认的并行/复用机会

以下是候选，不是已经实施的改动；收益与副作用均需真机验证。

- **A｜同次启动复用版本号。** `screens/app_shell.dart:140,173,200` 引导读 `PackageInfo.fromPlatform`，结束后检查更新再读一次，两处都只用当前版本。可传递本次成功值，不跨启动缓存；首次失败仍须允许更新检查独立重试，保留引导选择通道、清更新缓存、检查更新的顺序。插件是否已缓存、是否有刷新语义需核实；对比冷启通道调用数，覆盖首次引导、推迟、换通道及首次取版本失败。
- **B｜提前按剧 ID 请求推荐和多季。** `data/repository/sdk_repositories.dart:446,448,451,454` 当前等 `getSeries` 后才同时启动另外三项；前两项仅需 seriesId，只有类型池必须等 contentType。须维持同键合并、季接口失败降级、推荐失败与旧详情回退，提前接住并发异常。详情失败时可能多发两次请求；对比成功/下架/限流样本的请求数、聚合耗时与未处理异常。
- **C｜限并发扫描下载目录。** `services/download/download_store.dart:27,31,97` 每遇一剧就等 `_scanDrama`，每个 MP4 逐个等 stat。不同目录的读取相互独立，可小批量并发采集、按原枚举顺序归并；保持同集先扫优先（276、280）、标题排序、缺元数据跳过、坏元数据降级及原有 I/O 错误传播。并发可能挤占下载写盘；用双根重复集、损坏元数据、扫描中删除及并行下载比较索引、耗时与卡帧。

## 行号锚点复核清单

- 页面与请求：`main.dart:44` main；`screens/app_shell.dart:240` 页面槽；`providers/data_providers.dart:127` 保活；`data/repository/sdk_repositories.dart:439,774,908` 聚合、分集、前台解析。
- 播放与刷剧：`screens/player_screen.dart:1623,1973,2487,4404,4605` 销毁、开流、恢复、预热、提升；`screens/watch_feed_screen.dart:555,720,898` 当前路、分页、换页。
- 持久化：`data/local/watch_store.dart:334` 历史；`providers/download_providers.dart:115,157,181` 队列；`services/download/download_task.dart:77` 写盘；`services/download/download_store.dart:20` 扫描。源码变动后按函数名重新定位。

## 读这份文档的正确方式

- **先看数据依赖。** 游标依次传递、分集定位后才能取址、媒体与输出就绪后才能开流、续播定位后才发声、文件关闭后才发布成品。先创建多个 Future 再依次等待，仍然是并行发起。
- **再看所有权。** 切 Tab、被路由覆盖、退后台和 dispose 是四种事件。最易回归的是旧回调夺回播放器、提升后漏绑监听、切集残音、误清新缓存、自动重试时错误重置恢复额度，以及取消收尾前重复写同一文件。
- **最后看测量。** 用一次操作的剧/集、游标、预热命中和恢复轮次拆账。`open` 返回、报告尺寸、实际出画、声音可听各是不同节点；本图给出代码证据，不提供未经实测的时延、内存或帧率结论。
