# 推荐流（watch-feed）Android 手机性能复核

## 所有权与范围

- **所有权**：`lib/screens/watch_feed_screen.dart`、`lib/widgets/watch_feed_page.dart`、`lib/widgets/carousel_key_handler.dart`（本次仅修改前者）；报告由 watch-feed 子代理维护。
- **基线**：`baseline-2400da1=2400da13fcf3a71550c1455988eadf07c54e0a0c`（v1.11.0+210），基线行号以 `git show baseline-2400da1:<path>` 为准；工作树行号见本报告所列区间。
- **平台边界**：只对推荐流公共 Dart 逻辑做低风险优化。播放器、数据仓库、provider 契约和数据格式未改；Android 手机收益主要来自长时间触屏翻页后的内存/工作量下降，键盘、遥控器、桌面滚轮、其他平台路径保留。

## 审查结论与优先级清单

| 级别 | 文件:行号（基线 → 工作树） | 结论、依据与触发条件 |
|---|---|---|
| P0 | `lib/screens/watch_feed_screen.dart:834-896`（基线 787-848，逻辑未改） | `_openMedia` 的每个关键 await 后都有作废/挂载检查，首帧最多 6 秒；`_ownsAudio` 在起播前再次校验可见性，未发现可静态证明的过期声音回归。需真机验证切页/退后台时的 native player 行为。 |
| P1 | `lib/screens/watch_feed_screen.dart:719-760`（基线 683-712） | **已实施**：基线 `_loadMore` 每次从 `_feed` 重建 ID Set，且无请求世代，旧分页回包可追加到 shuffle/刷新后的新批次，finally 还能清掉新请求的 `_loadingMore`。增量 `_feedIds`、`_feedGeneration`、请求 cursor 校验及同页去重消除这些工作和竞态。触发：真实推荐流接近尾部、快速换一批/刷新、分页返回重复 ID。 |
| P1 | `lib/screens/watch_feed_screen.dart:274-297, 917-932, 1076-1105, 1110-1140`（基线 133-135、851-875、1015-1041、1045-1067） | **已实施**：基线 `_actionNodes` 只在 dispose 才释放，长时间翻页会按访问页数保留 FocusNode。当前翻页主动创建并 requestFocus，post-frame 仅保留当前页及相邻页（最多 3 个），shuffle/provider reset 同步清理；保留无障碍按钮、外接键盘/遥控 focus 语义。 |
| P1 | `lib/screens/watch_feed_screen.dart:609-612`（基线 573-575） | **已实施**：旧 `_ensureCurrent` 的 await 续体会无条件 `_pending = null`，可能摘掉新一轮的取消句柄；改为 `identical` 保护。触发：上一部首帧等待期间快速连续翻页或重新进入 Tab。 |
| P2 | `lib/screens/watch_feed_screen.dart:638-703`（基线 615-680，逻辑未改） | `_preloadNext` 只预热一部，token/active 检查与 `_retire` 具备；但 Android 真机仍需验证快速滑动时 `media_kit` surface 创建/回收、首帧等待与音轨释放是否抖动。 |
| P2 | `lib/screens/watch_feed_screen.dart:179-190, 364-461`（基线同区间，逻辑未改） | 路由覆盖释放 current/next/pending，Tab inactive 对就绪 current 仅 pause、对在途/预加载释放；`WidgetsBindingObserver` 和 `HardwareKeyboard` 在 init/dispose 成对。应用进入后台时在途解析可能继续到 open，但 `_playCurrent` 的 `_canPlay` 复查阻止后台起播；是否应进一步取消网络请求需真机/产品策略确认，未冒险改行为。 |
| P2 | `lib/widgets/watch_feed_page.dart:50-227`（基线同区间，未改） | PageView builder 按需创建页；单页 build 有 tags 过滤、渐变与 StreamBuilder。视频仅 current/next 挂 controller，封面未就绪时覆盖。图片解码尺寸由 `PosterArtwork` 统一处理，需真机内存/大图验证；本任务未改变公共图片策略。 |
| P3 | `lib/screens/watch_feed_screen.dart:1088-1135, 1155-1189`（基线 1043-1135） | build 中 provider listen/watch、首屏轮转和每页闭包/FocusNode 分配是可见的确定性工作，但规模为单页/邻页，避免无依据的 memoization；`setState` 仅在媒体状态、索引、分页状态变化时触发，未发现值得承担行为风险的进一步改法。 |

## 已实施优化逐项 12 问

### 候选 3：分页增量去重与旧请求隔离

1. **原始逻辑**：基线 `lib/screens/watch_feed_screen.dart:683-712` 的 `_loadMore` 在每个分页响应后执行 `_feed.map(...).toSet()`，过滤后通过 `<..._feed, ...more>` 重建列表。
2. **原因**：已加载页数越多，扫描与 Set 分配随累计 feed 线性增长；同时 shuffle/provider refresh 会清 `_loadingMore`，旧请求仅检查 `mounted`，回包可能污染新批次。
3. **触发条件**：真实接口 `hasMore` 且游标非空，滑到末尾/首屏预取触发 `_loadMore`；刷新或“换一批”与请求并发时触发旧回包竞态。
4. **额外开销**：原始每次分页为 O(F + P) 扫描/分配（F 为已加载数，P 为本页数），并可能额外创建重复项；改后 ID 判断平均 O(P)，保留一次追加列表分配 O(F + P)。世代/cursor 是 O(1) 标量。
5. **减少工作**：`_feedIds` 与 `_replaceFeed` 同步维护累计 ID；分页只遍历新页，`Set.add` 同时拒绝跨页和同页重复 ID；`_feedGeneration` 与 `requestCursor` 拒收旧批次。
6. **行为变化**：有效真实分页内容和顺序保持；同一页重复 ID 现在只保留首个；`next.isFallback` 被视为失败，不把演示 mock 混入真实 feed，保留游标以便后续重试。
7. **异步竞态**：响应应用前校验 `mounted`、世代和请求游标；finally 仅在相同世代清 `_loadingMore`，旧请求不会解锁新请求或修改新 feed。世代在 shuffle/provider 首页替换处递增。
8. **其他平台**：逻辑是共享 Dart；不改变平台分支、播放器或 provider 契约。桌面/TV/平板也获得相同一致性保护，无专属行为被删除。
9. **用户数据**：不改 SharedPreferences、观看记录、收藏或远端数据；`saveFeedLastSeriesId` 路径不变。
10. **回归风险**：游标服务端若返回 fallback 但同时携带合法下一页，现会暂缓而重试；这是避免数据源混合的保守选择。若服务端 ID 为空/重复，列表可能更快耗尽，但会按游标继续而不崩溃。
11. **静态可确认**：基线每次重建 ID Set、无世代校验和 finally 无身份判断可由源码确认；工作树 `719-760` 已有增量 Set、fallback 隔离、世代/cursor 校验。
12. **需真机验证**：真实 CDN 分页重复/失败时的重试节奏；快速滑到尾部后换一批；弱网下旧响应是否完全不改变当前列表/播放器。

### 候选 4：FocusNode 按需保留与回收

1. **原始逻辑**：基线 `lib/screens/watch_feed_screen.dart:133-135, 1134` 的 `_actionNodes` Map 按页 `putIfAbsent`，直到整页 `dispose` 才释放。
2. **原因**：PageView 访问数可随长时间触屏滚动增长，虽然每个节点很小，但焦点附件/框架对象永久保留并增加树维护压力。
3. **触发条件**：Android 手机用户持续上滑几十/几百页；也适用于桌面/TV 外接键盘或遥控器反复翻页。
4. **额外开销**：原始节点数量 O(V)（V 为访问页数），dispose 时才批量回收；改后稳定在当前页及邻页，最多约 3 个节点，翻页时为 O(M) prune（M 为当前 Map，实际小常数）。
5. **减少工作**：每次翻页 post-frame 按当前 index prune，dispose 离开窗口节点；shuffle/provider refresh 同步 prune。当前页若此前尚未构建则主动创建并 requestFocus，避免原逻辑 `null` 时焦点不落到当前按钮。
6. **行为变化**：触屏视觉/点击无变化；当前页“看全集”按钮、无障碍语义、外接键盘/遥控确定键继续作用于当前剧；旧页不再保留可恢复的 FocusNode 实例。
7. **异步竞态**：prune 回调读取最新 `_index`，快速连续翻页的旧 post-frame 回调不会按过期 index 错误保留/释放；只在 `mounted` 时运行。节点所有权仍在页面 state，整页销毁时统一 dispose。
8. **其他平台**：共享 Dart 逻辑；桌面滚轮/方向键仍走现有 `_stepPage` 与 `requestFocus`，不依赖 Android-only 分支；无键盘的 Android 触屏不受影响。
9. **用户数据**：不改持久化数据、路由或播放状态。
10. **回归风险**：PageView 可能在 post-frame 时仍短暂缓存相邻页；保留当前±1 覆盖默认邻页窗口，且节点重建可重新附着。若平台自定义缓存范围超过一页，需真机/TV 遥控验证焦点移动。
11. **静态可确认**：基线 Map 仅在整页 dispose 清理；工作树 `274-297` 明确保留窗口，`917-932` 翻页主动聚焦并调度回收，`1076-1105/1110-1140` 覆盖两条 feed reset。
12. **需真机验证**：Android 长距离上滑后内存/GC；Android 外接键盘；TV/盒子遥控器前后翻页与确定键；屏幕旋转/路由返回期间 FocusNode attachment 是否有 Flutter assertion。

### 额外竞态修复：pending 句柄身份保护

- 基线 `lib/screens/watch_feed_screen.dart:573-575` 在 `_openMedia` 完成后无条件清 `_pending`；旧请求晚于新请求完成时可清除新请求句柄。
- 工作树 `609-612` 仅在 `identical(_pending, media)` 时清理。未改播放器打开时序、取消和 dispose 契约。

## 未处理与原因

- 未改 `lib/data/`、`lib/providers/`、`lib/services/`、`player_screen.dart` 或播放器实现：它们不在本代理所有权内；分页 provider 契约已足够支持世代隔离。
- 未把 FocusNode 完全下沉到 `WatchFeedPage`：保留现有 `actionFocusNode` 接口和遥控/键盘行为，采用窗口化回收是更小、可审查的改动。
- 未取消应用后台的所有在途网络解析：当前 `_canPlay`/`_ownsAudio` 已挡住后台 `play()`，彻底取消会改变回前台恢复路径，需产品策略和真机验证后再动。
- 未做播放器/图片解码参数改造：需要 Android 真机纹理、内存和 native media_kit 数据才能证明收益，静态源码不足以安全决定。

## 回归风险、验证建议与协调需求

### 回归风险

- 低：分页世代和增量 ID Set 只扩展状态一致性检查；真实数据顺序与 cursor 继续沿用 provider 返回。
- 中：FocusNode post-frame dispose 依赖 PageView 默认相邻页缓存，需覆盖长距离快速翻页、外接键盘和遥控器。
- 中：fallback 分页不再混入当前真实 feed，弱网时用户可能看到原列表保持不变并在下一次滑动重试，而不是短暂增加 mock 项。

### 真机 / 测试建议

1. Android 手机真实 feed 连续上滑至少 100 页，观察 Dart heap/GC 与 `_actionNodes`（可临时调试打印，不进入生产）是否稳定在当前邻页窗口。
2. 分页请求在弱网挂起期间连续点击“换一批”、重新进入 Tab、路由覆盖/返回，确认旧回包不追加旧剧、无重复音轨、无 `setState after dispose`。
3. 构造服务端重复 ID、空页、`isFallback=true` 分页响应，确认真实列表不混 demo，游标失败后下一次触发可重试。
4. Android 外接键盘与 Android TV/盒子遥控器：前后翻页、确定、快速连续按键、返回播放页后再回流；确认焦点始终当前页且无 Flutter FocusNode assertion。
5. 应用退后台/来电/通知栏，等待在途 open 返回，再回前台；确认无后台起播、回前台只恢复原本有声状态。
6. 运行 CI 既有 `flutter analyze`、相关 watch feed widget tests；本工作环境无 Dart/Flutter 工具链，未伪造测试结果。

### 协调需求

- **无必需代码协调**：本改动不要求其他代理修改接口或共享文件。
- 如 lead 计划改 `homeFeedProvider` 的分页缓存释放策略，请保留 `HomeFeed.isFallback`、游标语义及 `.future` 可等待行为；本屏已按 cursor+世代防止旧响应污染。
- 如播放器代理改写 `_loadToken` 或 `_pending` 生命周期，请保留本文件 `identical(_pending, media)` 保护和 `_canPlay`/`_ownsAudio` 的可见性复查。
