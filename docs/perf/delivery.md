# ApexDrama Android 手机性能优化｜交付总览

## 1. 交付边界与结论

**当前可进入 PR / CI 验证，尚未达到合并或发布条件。** 本轮延后未访问页面的初始化，限制无监听缓存的保留范围，减少进度刷新、弹幕绘制和存储读写中的重复工作；同时修正播放器重试与交接、下载取消和不完整文件提交。没有真机性能数据。

- 基线：`baseline-2400da1^{commit}` = `2400da13fcf3a71550c1455988eadf07c54e0a0c`（v1.11.0+210）。分支 `perf/android-mobile`，交付对象是基线之上的未提交工作树，不能只看 `HEAD`。
- **交付工作树：已跟踪 28 个文件（24 个 lib 生产 + 4 个 test），1840 insertions / 744 deletions**；加下列新增文件共 **33 个 Dart 文件**。文档与未跟踪文件不计入上述 Git 增删行数。
- [静态一致性复核](static-consistency-review.md)时：已跟踪 **27 个文件（24 个 lib + 3 个 test），1839 insertions / 743 deletions**；加未跟踪 5 个 Dart 文件，共复核 32 个。结论：**阻断 0 / 高风险 0 / 建议 1**。两次统计的差异仅为按建议更正 `test/ui_layout_check_test.dart:1267` 的榜单键示例注释，未改断言。
- 未跟踪新增生产文件：`lib/data/local/resolve_log_queue.dart`（69 行）。新增测试：`test/download/download_range_validation_test.dart`（181 行）、`test/perf/providers_data/repository_test.dart`（171 行）、`test/perf/providers_data/store_log_test.dart`（104 行）、`test/perf/providers_data/window_test.dart`（171 行）。移交时须连同文档一起保留，单独导出 `git diff` 会漏掉它们。
- [独立复审 §8](core-audit.md#8-剩余风险与下一轮优先级)与[风险登记表](risk-register.md)：30 条登记；原 P1 的 R01–R04、P2 的 R27 已在源码修正，待回归。当前未修 P0/P1 = 0，未闭环 **16 个 P2 + 9 个 P3**，不是 25 个已复现故障。
- 环境缺 Dart、Flutter 和 Android 工具链。仅做源码、接口、差异与文本检查；**未执行 `flutter analyze`、`flutter test`、`flutter build`，未运行模拟器或真机测量**。下列数值均为源码配置、复杂度或文件统计，不能换算成耗时、帧率、内存或功耗改善。
- 目标是 Android 手机。`lib/screens/player_screen.dart:821-829` 用非 Web、Android、窗口短边 `<600` 判断手机，本次用于弹幕延后/合并与提升旧路静音；不是硬件识别。Android 日志及预加载的部分守卫也覆盖平板、TV。共享 Dart 的生命周期、缓存、存储、UI 和恢复逻辑在各端作等价调整，时序仍需回归。未改原生代码、依赖、渲染模式或平台准入。
- 第二路预加载：`seamlessPreloadEnabledForPlatform` 允许 Android、Windows、macOS、Linux，iOS 单路；Android 用 embed，桌面用 texture。Android 第二路静音并以 `play: false` 开流，等待首帧宽、高、时长均为正，5 秒超时则回退暖片头或常规开流，不提升未就绪实例（`lib/screens/player_screen.dart:4458-4476,4507-4555,6503-6535`）。

## 2. 已实施优化与回归边界

以下源码路径相对 `lib/`，行号指交付工作树，逗号分隔同文件的不同位置。收益只列控制流直接支持的变化；R 编号查[风险登记表](risk-register.md)。

### 启动、数据与观看流

| 模块：基线 → 修改 | 源码依据 | 收益类型 | 风险或保留成本 |
|---|---|---|---|
| AppShell：七页一起挂载 → `_visited` 只开首页，导航和快捷入口标记后按槽创建，`IndexedStack` 保活已访页，WebDAV 仍常驻 | `screens/app_shell.dart:46-60,212-278,286-309` | 减少首帧隐藏页构建和订阅 | 首次切页才付初始化成本；跨宽窄断点焦点 R29 |
| 偏好与配置：异常可中止启动或产生未处理 Future → 外观退回系统主题，`applyCached` 异常沿用内置值，后台刷新独立捕错 | `app_state/appearance.dart:11-23`；`main.dart:79-114,140-145` | 修复启动失败路径 | 暂用默认值；偏好和 Surface 兼容仍有序等待，网络刷新在 `runApp` 前发起但不等待 |
| Provider：长会话积累 family 键 → 联想、搜索、榜单、详情、分集及推荐页 `autoDispose`，在途临时保活，合格结果按容器、按族 FIFO + TTL；收藏布尔值只随监听存活 | `providers/data_providers.dart:86-143,149-201,257-274,332-346`；`providers/watch_providers.dart:108-117` | 减少无监听冷键驻留 | TTL 从成功起算；不强刷活动监听、不限制未完成请求，超窗可重取，R16、R20 |
| 榜单：List 身份键 → `RankPageKey` 用两个字符串按值比较；错榜不入窗口，一级回退可显式重取 | `providers/data_providers.dart:146-164`；`screens/rank_screen.dart:30-66` | 减少等值请求与状态副本 | 二级同键重试仍可能直接返回，R15 |
| 搜索：首屏等待最慢季数 → 批量详情后有候选才发预览，随后补齐；同合集合并在途，每页最多探测 3 个不同键，成功/失败表各限 256 键 | `providers/data_providers.dart:183-202`；`data/repository/sdk_repositories.dart:112-201,230-297` | 缩短首屏等待链，减少重复探测 | `.future` 可先得预览；可能多一次构建，满表退值、可变列表、旧分页见 R17–R19 |
| 首页：降级翻页可能被复用 → `keepIf: !feed.isFallback`，无人监听且释放后同 cursor 可重取，刷剧不把演示页追加进真实列表 | `providers/data_providers.dart:332-346`；`data/mappers.dart:13-18`；`screens/watch_feed_screen.dart:724-745` | 避免降级续页占用成功窗口 | 四个固定频道首屏仍常驻，含 fallback；活动监听或同游标在途仍可复用，R10、R11 |
| SDK 仓库：同类型推荐池重复冷拉、满表刷新误逐出 → 按类型合并在途，仅新增分集键才淘汰，逐条追加分集 | `data/repository/sdk_repositories.dart:519-547,806-839,1075-1093` | 减少重复请求和临时列表 | 同时打开的剧可能共享一次池失败 |
| 取址：旧轮换结果可覆盖新缓存、Android 同步刷临时日志 → 按集校验 epoch 后才回填，`ResolveLogQueue` 串行异步分批写，待写限 32 行 | `data/repository/sdk_repositories.dart:880-885,908-946,1042-1066`；`data/local/resolve_log_queue.dart:10-67` | 修复迟到回填，移除同步刷盘等待 | 旧调用仍得原结果，页面仍须判旧；日志可截断、丢批，R21 |
| `WatchStore`：每次全表排序、逐条编码 → 已确认倒序且命中表头才跳过排序，复用 JSON 尾串；非表头变更、删除、清空和同步替换使缓存失效 | `data/local/watch_store.dart:334-385,439-462,474-490` | 减少连续进度写的排序及编码 | 仍完整写 v1 字符串并保留墓碑和通知；不提供事务保证，R30 |
| 刷剧分页：每页重建全量 ID 集、旧响应可污染新批 → `_feedIds` 增量去重，响应校验挂载、代次和 cursor，仅同代可清 loading | `screens/watch_feed_screen.dart:116-123,294-297,720-759,1080-1155` | 减少历史扫描，修复旧续体竞态 | 仍复制追加列表；同游标跨批、旧页回调和无新增页见 R10、R12、R14 |
| 刷剧资源：旧开流可能清掉新的 `_pending`、节点随页累积 → 按对象身份清句柄；帧后保留当前页及相邻页的 `FocusNode`，回收其余节点，换批同样清理 | `screens/watch_feed_screen.dart:274-292,605-612,918-931,1104,1139` | 修复取消句柄竞态，减少焦点对象驻留 | 距离不代表已卸载，快速切 Tab、遥控聚焦须验，R13 |

### 播放器与弹幕

| 模块：基线 → 修改 | 源码依据 | 收益类型 | 风险或保留成本 |
|---|---|---|---|
| 恢复预算：自动重开也重置 → 有效分集确定后，普通启动（含换集、主动切档、手动重试）重置额度，自动 `_boot(isRecovery: true)` 只重置健康计时；直接提升另重置两者 | `screens/player_screen.dart:2072-2081,2487-2545,4645-4647`；`player/playback_recovery.dart:14-33` | 阻断持续失败反复重开；两次重置间最多一次备用、一次刷新，再停止 | 额度不是底层 SDK 请求上限；清错时仅位置超过报错点才补额，回拖不补，前跳可能补，见 `screens/player_screen.dart:1767-1786`、R05 |
| 错误页：无 Player 就直接返回 → `_retryFromError` 检查状态，缺实例才 `_tryBuildMain`，成功再 `_boot` | `screens/player_screen.dart:1898-1921,5634` | 修复重试死路，R01 | 连续创建失败仍需手动重试，须测快速退页 |
| 在线错误：提升后没有开流错误订阅 → 普通启动、提升共用一次性 `_listenOpenError`；校验订阅、代次、主路、销毁与投屏状态 | `screens/player_screen.dart:1925-1964,2173-2185,4664-4674` | 补齐恢复入口，阻止旧订阅接管，R02 | 普通开流仍传初始位置，提升取实时位置但传播放意图 true，R06 |
| 销毁中重建：旧任务可能带旧进度接管新集 → `_bootToken` 和实例双校验；`_retireMain` 共享 `_mainDisposal`，最新一代等待后才摘旧建新，退出和提升不重复销毁 | `screens/player_screen.dart:1534-1589,1712-1720,1983-1999,2453-2459,4616-4624,4874-4885` | 修复换集、切档、软解或黑帧回退竞态，R03 | 不能撤回已发原生命令；销毁抛错或不返回须实测 |
| 下集预热：退页后可能补跑，备用路与暖头竞争 → 预解析前后判旧，Android 主路缓冲或已有暖头不启第二路；预载逐段核代次，失效回收；不支持的暖头流不反复选流 | `screens/player_screen.dart:4226-4271,4287-4328,4382-4424,4507-4567,4579-4599` | 减少无效取址、建路与选流 | 可能缩短预热时间；后台不等于销毁所有已就绪资源 |
| 手动提升：旧主路延迟释放时可能仍在播 → 手机对未播完且在播的旧路先请求静音，保留原延迟停播、销毁 | `screens/player_screen.dart:4699-4738` | 缩小双路出声的竞态窗口 | 不等待静音完成，不能保证无残音，R09 |
| 进度 UI：位置更新连带构造操作栏 → `_buildTimeline` 复用 `_danmakuClock`，时长标签作为 child，选集等控件移出位置监听 | `screens/player_screen.dart:323,1737-1755,1851-1871,5771-5778,6764-6813` | 减少高频重建，少一处位置流订阅 | 同实例换流的时长事件顺序 R08；不改变 5 秒节流及强制保存 |
| 下载按钮：同次构建反复读队列和索引 → `_downloadStateOf` 一次返回文案与状态，紧凑布局只预启索引 | `screens/player_screen.dart:3397-3406,5236-5239` | 减少重复查找 | 冷索引仍可能未就绪 |
| 弹幕请求：关闭也抓取，同集重开可重复发起 → 手机关时延后、开时补拉，同剧同集仅合并在途，回包核剧集和代次 | `screens/player_screen.dart:3521-3559` | 减少无用请求，隔离过期回包 | 首次开启可能等待；旧显示列表另有 R07 |
| 弹幕时钟：暂停仍跑 Ticker、补间结束丢相位 → 暂停停表、恢复重设基准，纠偏结束保留 `_correctionStartedAtTick` | `widgets/danmaku_layer.dart:166-178,240-263,286-308` | 减少空帧回调，修复下一帧回跳，R27 | 只替换位置源的时基仍需检查，R28 |
| 弹幕绘制：每帧扫描全量、离页未主动释放文字布局 → 按 offset 二分首个仍可见项，遇未来项停止；销毁时逐个释放 `TextPainter` | `widgets/danmaku_layer.dart:206-214,363,429-432`；`widgets/danmaku_layer_painter.dart:38-76` | 减少逐帧比较，及时释放绘制资源 | 依赖有序布局和共用 travel；预排成本仍在，轨道交界见 R28 |

**区分退役和退页**：重建时 `_retireMain` 派发的 `_disposeForRebuild` 只 `await player.dispose()`，不先发 `stop`。页面 `dispose()` 仅在 `_mainDisposal == null` 时依次发出 `stop`、`dispose`，不等待前者完成；退役已在进行时不再向旧路重复发命令（`screens/player_screen.dart:1537-1555,1712-1720`）。

### 下载、存储与后台服务

编号对应[下载与服务报告](services-download-report.md)第一、二节；分集下载进度采样和更新包停滞计时不是同一条链。

| 模块：基线 → 修改 | 源码依据 | 收益类型 | 风险或保留成本 |
|---|---|---|---|
| D1：逐集入队多次复制、列表移首 → `enqueueAll` 按序去重，一次发布新增项；两槽 FIFO 用 `Queue.removeFirst`，`_pump` 防同步重入 | `screens/drama_detail_screen.dart:838-857`；`providers/download_providers.dart:84-95,110-142,157-179` | 减少快照复制与通知 | running、失败仍逐项发布；提示数不一定是接收数，R24 |
| D1/D3：取消只置位或遗留占用 → 排队项即释，运行项强关本任务客户端，阶段间查取消，`finally` 释放 ID、槽位再调度 | `providers/download_providers.dart:144-155,181-224,259-265`；`services/download/download_task.dart:69-74,99-128` | 修复占用残留及同 ID 双写竞态 | 取址、磁盘等待未必可中断，已发 rename 不回滚，R22、R25 |
| D2：每块转发并长期保留进度对象 → 已知长度首个正值和到量直发，中间至少间隔 100ms，成功未取消补 1，终态移除引用 | `providers/download_providers.dart:225-265` | 减少 UI 通知和长期引用 | 字节到量不等于已提交成品，R25 |
| D3/D7：明文末尾才等待写端，正常 EOF 即可能提交短包 → 累计至少 1 MiB 等待 flush；206 必须从 0 完整覆盖已知总长，拒空、超量和已知短体，写正文后不拼备用源 | `services/download/download_task.dart:93-128,178-264,337-372` | 减少写端堆积，阻止坏文件提交，R04 | 慢盘吞吐待测；未知长度仅允许正常结束的非空整包 200，不能证明内容正确 |
| D4：布局探测与下载重取首块，异常分块可不前进或错位 → 逐块核 206 起止、实长、跨块总长；仅同任务、规范头且与布局和首块长度匹配才复用 | `services/download/download_task.dart:132-174,283-327,337-372` | 避免重复首块请求，修复异常区间，R04 | 严格拒收可能暴露 CDN 差异；等长错误内容不在区间校验能力内 |
| D5：锁表清理比较不同 Future，失败传给后继 → 同路径 `Completer` 只传释放信号，链尾按身份清理 | `services/download/download_store.dart:139-168` | 减少锁表驻留，恢复失败后续写 | 不覆盖删目录与新建文件的交错，R23 |
| D6：重复查 meta、截 ID、复制映射，折叠仍排序，删除目标可漂移 → 扫描复用局部结果，展开才排序；卡片按剧 ID 绑定，删除前捕获 ID 和管理器 | `services/download/download_store.dart:48-114`；`screens/downloads_screen.dart:112-163,193-195,251-258` | 减少扫描与排序，修复重排误删风险 | 仍扫描文件；多根部分删除后可能漏刷新，R26 |
| S1：更新拒绝响应仍读完整正文 → 探针、清单关闭独占客户端，安装包竞速只取消失败响应 | `services/update_mirror_probe.dart:194-201,236`；`services/update_service.dart:483-486,502`；`services/update_download_race.dart:188-192` | 减少无效读取和回退等待 | 部分连接不能复用，不得抢关共享客户端 |
| S2：更新包每块重建 Timer → `StallWatch.touch` 重置单调钟，唤醒时按剩余空闲时长重排 | `services/update_stall_watch.dart:17-49` | 减少计时器分配 | 只限无进展时长，系统休眠与虚拟时钟须验 |
| S3：读缓存前查 ABI → 更新检查命中先返回，重选资产才查 | `services/update_service.dart:119-145` | 减少 Android 平台通道调用 | 需核验缓存过期、通道切换和不同 ABI 选包 |
| S4：配置按字段重复解析 → `_decodeConfig` 每个响应解码一次，共用结果 | `services/runtime_config.dart:211-229,249-264` | 减少 JSON 解析和分配 | 强刷和后台刷新仍可能乱序 |
| S5：WebDAV 同步或测试后未显式关闭 → `_withClient` 各自持有连接，整轮结束在 `finally` 关闭 | `providers/sync_providers.dart:82-83,174-181,215-236`；`services/webdav_sync_settings.dart:83-85` | 及时释放连接 | 保留 15 秒防抖、2 分钟最小间隔和失败后 15 分钟冷却；超时关闭不代表服务端回滚 |
| S6：投屏 ended 后周期空转 → 进入 ended 时取消并清空轮询 Timer，重新起播再调度 | `services/dlna/cast_controller_poll.dart:86-91,201-222` | 减少空回调，不是减少 SOAP 请求 | ended 仍保留恢复所需对象，须验重播与退出 |

### 算法复杂度与重复工作量

以下仅比较对应步骤，不是整条业务链或设备性能的倍数：

- 刷剧分页：已有 F 条、本页 P 条，ID 去重由每页 O(F + P) 改为均摊 O(P)；追加列表仍复制 O(F + P) 个引用（`screens/watch_feed_screen.dart:740-754`）。
- 弹幕绘制：N 条已排布局、窗口内 K 条，每帧由 O(N) 改为 O(log N + K)；布局阶段仍排序和测量文字（`widgets/danmaku_layer_painter.dart:42-76`）。
- 批量入队：原队长 Q，批内 B 个唯一新增项，槽满时入队快照复制由 Θ(BQ + B²) 改为均摊 O(Q + B)，入队发布从 2B 次变成 1 次；后续运行态更新另计（`providers/download_providers.dart:115-142`）。
- 连续观看：有序表头且尾串已缓存时，本次只编码 1 个快照而非全表，最终写入仍与完整 JSON 字符数成正比（`data/local/watch_store.dart:334-355,474-490`）。

## 3. 优先级与复审口径

模块评级描述**基线问题和实施顺序**，独立复审按具体反例另行评级，不能相加。例如下载完整性在模块报告列 P0，独立复审补充的 R04 是原 P1。

| 级别 | 本轮处理与证据 |
|---|---|
| P0 | 限制自动恢复循环，保护主路异步重建，阻止异常 206 不前进或误提交。见[播放核心 §2、§3 A/B/J](player-core-report.md)、[下载 D4/D7](services-download-report.md)。 |
| P1 | [启动壳](startup-shell-report.md)懒挂载和异常回退；[数据 A–C、F/G](providers-data-report.md)缓存、搜索与取址；[刷剧](watch-feed-report.md)去重及所有权；[播放核心 C–F](player-core-report.md)和[弹幕基础设施](player-infra-report.md)高频路径；[下载 D1–D6、更新 S1/S2](services-download-report.md)调度和资源收尾。独立复审 R01–R04 已修。 |
| P2 | [数据 D/E](providers-data-report.md)表头和推荐池、[播放 D/G](player-core-report.md)暖头及下载状态、[下载 D6、服务 S3–S6](services-download-report.md)扫描和后台工作；[独立复审 §6](core-audit.md)的 R27 已修。 |
| P3 | [启动壳 P3](startup-shell-report.md)将详情批选合并为一次调用（管理器端按 D1 评级）；低频弹层、诊断和桌面专属路径未因手机目标重写。 |

## 4. 未闭环风险与下轮顺序

按[独立复审 §8](core-audit.md#8-剩余风险与下一轮优先级)的影响与改动风险排序，不代表发生率。各项触发条件、证据等级与源码位置见[风险登记表](risk-register.md)。

| 顺序 | 未处理原因 → 下一步及验收 |
|---|---|
| 1 · R06 | 普通流恢复仍沿用初始位置，不能从断流后的 `playing=false` 推断用户暂停 → 独立记录用户意图，起播后读实时位置；覆盖播中、手动暂停、初始 seek 前报错。 |
| 2 · R12 | 请求代次挡不住刷新后的旧页回调，回零还可能与拖动交错 → 入口先查下标，帧后复核代次和手势；长列表在拖动中换成单条，不越界且画面与播放 ID 一致。 |
| 3 · R22 | 取址、磁盘或响应体停滞仍可占满两槽，提前解占会引入双写 → 定义分阶段取消及无进展超时；双路挂起取消后第三项可启动，旧写端退出前禁止同 ID 重入。 |
| 4 · R23 | meta 写锁不含最后一集删除，写完 meta 到建立 `.part` 有空窗 → 同一目录锁内登记写者并复查可删条件；交错删除后冷扫仍能找到新成品。 |
| 5 · R17 | 预览与终页重读同一有界季数表，新增键可能挤掉本页旧值 → 保留本页已知值，只补新结果；满 256 键时最老 A 与新 B 同页，B 补齐后 A 不退零。 |

- 其余 **P2**：R05、R07–R09 需明确补额语义、显示列表归属并观察原生时长与音频交接；R10、R11、R13、R14 需确认游标契约、活动监听、焦点挂载与空页重试；R15、R16、R19 需补二级榜、空分集和搜索分页的重试/代次用例。
- **P3**：R18、R20、R21 涉及预览可变性、在途并发与诊断丢失，需明确接口和容量策略；R24–R26 需约定批量提示、提交终态与部分删除刷新；R28–R30 需覆盖弹幕换源和轨道、宽窄焦点、历史与同步非事务写入。
- 暂不并行化首帧偏好与 Surface 设置，不缩短播放器等待、不调硬解或预热窗口、不删强制存盘与同步合并。先取得同机 trace、设备事件顺序和故障注入证据；[调用链末尾 A–C](call-chains.md)的版本号复用、详情并发、目录并发扫描也只是候选。

## 5. 交付物索引

按模块追查单项改动时，参照[播放核心 §3](player-core-report.md)的「12 问」口径：①原逻辑、②成因、③触发、④开销、⑤减少的工作、⑥行为差异、⑦竞态、⑧跨平台、⑨用户数据、⑩回归风险、⑪静态证据、⑫待验证项。复审状态以[风险登记表](risk-register.md)为准，模块报告中的阶段行号按符号回查。

| 交付要求 | 文档与章节 |
|---|---|
| 01 实际优化后的项目源码 | `perf/android-mobile` 工作树的 `lib/`、`test/`，含未跟踪文件；本文 §1 清单及 §6 核对命令 |
| 02 Android 手机端核心架构说明 | [架构 §1–8](architecture.md)：分层、状态、业务边界与平台差异；本文 §1 设备判据 |
| 03 核心业务调用链 | [调用链 §1–20](call-chains.md)：执行顺序、请求、重建、资源与复用 |
| 04 性能问题发现清单 | 本文 §3；[启动壳「总结与优先级」](startup-shell-report.md)、[数据「范围和证据索引」](providers-data-report.md)、[播放核心 §2](player-core-report.md)、[播放基础设施 P0–P3](player-infra-report.md)、[刷剧优先级清单](watch-feed-report.md)、[下载与服务第一、二节](services-download-report.md) |
| 05 已完成的优化清单 | 本文 §2 三张模块表；[独立复审 §1、§4、§6](core-audit.md)的 R01–R04、R27 修正 |
| 06 每项优化的源码依据 | 本文 §2「源码依据」列；[调用链「行号锚点复核清单」](call-chains.md)及[一致性复核「接口与测试交叉核对」](static-consistency-review.md) |
| 07 修改前后的逻辑对比 | 本文 §2「基线 → 修改」列；[播放核心 §3 A–J](player-core-report.md)、[数据 A–G](providers-data-report.md)、[下载 D1–D7、服务 S1–S6](services-download-report.md)的原逻辑与行为变化 |
| 08 算法复杂度或重复工作量变化 | 本文 §2「算法复杂度与重复工作量」；[刷剧候选 3、4](watch-feed-report.md)、[弹幕优化 1–3](player-infra-report.md)、[下载 D1–D6](services-download-report.md) |
| 09 未处理问题及其原因 | 本文 §4、[独立复审 §8](core-audit.md#8-剩余风险与下一轮优先级)及各模块报告未处理项 |
| 10 潜在回归风险 | 本文 §2 末列、[风险登记表 R01–R30](risk-register.md)及[下载与服务第四节风险矩阵](services-download-report.md) |
| 11 后续真机验证建议 | 本文 §7；[播放核心 §5](player-core-report.md)、[独立复审「需真机验证」](core-audit.md)及[一致性复核「未能静态确认项」](static-consistency-review.md) |
| 12 可供后续会话继续维护的项目知识索引 | [导航「核心模块查找表」「按任务进入」](index.md)、本文 §6 的阅读顺序、约束和复查命令 |

## 6. 后续会话维护入口

先读 [AGENTS.md](../../AGENTS.md)、[模块导航](index.md)和[风险状态索引](risk-register.md#状态索引)。按任务选读：

- 启动/壳 → [启动壳](startup-shell-report.md)；搜索、榜单、详情、仓库或历史 → [数据报告](providers-data-report.md)；刷剧 → [推荐流](watch-feed-report.md)。再按[调用链](call-chains.md)反查消费者和失效点，不能让 UI 直连 SDK。
- 播放/切集 → [播放核心 §3 A–J](player-core-report.md)及[独立复审 §1](core-audit.md)；输出、设备、弹幕 → [播放基础设施](player-infra-report.md)。保留桌面窗口门禁、MediaKit 降级、播放器创建前的 Surface 设置、CDN UA、取址缓存与开流后等待时长再 seek。
- 下载/删除 → [下载 D1–D7](services-download-report.md)及[独立复审 §4](core-audit.md)；更新、配置、同步、投屏 → [服务 S1–S6](services-download-report.md)。下载剧/集 ID 必须过 `DownloadIds.isSafeId`，不绕过路径检查、`.part` 与原子改名。保留更新 URL 白名单、平台资产名与 `IntegrityGate`：有权威 SHA-256 必须匹配，否则须两家独立来源摘要一致。
- [仓库门禁](../../AGENTS.md#分支与-pr-门禁)：本轮增删合计超过 400 行，禁止直推 `master`，须单分支 PR、CI 全绿、merge commit，不 squash。正式 Android 包沿用固定 release 签名和分 ABI 构建，不能回退 debug 签名或用 Mock 包验收。**本次不安装工具链、不推送远程、不发版。**

```bash
git branch --show-current
git rev-parse --short 'baseline-2400da1^{commit}'
git diff --stat baseline-2400da1
git status --short --untracked-files=all
git diff --check baseline-2400da1
git diff baseline-2400da1 -- lib/screens/player_screen.dart
```

`git diff --check` 不覆盖未跟踪文件；新增源码和测试另查。行号漂移时按函数名定位，跨文件改动复查 SDK/Mock、调用方和测试替身。

## 7. 待验证清单（均未执行）

仅在已有工具链的环境或经授权的 CI 执行。[CI 配置](../../.github/workflows/ci.yml#L19-L41)固定 Flutter 3.47.9。设备对照固定机型、网络、片源、档位、构建模式和冷热缓存，基线与工作树分别重复采样，记录分布及失败样本，不采集播放地址或认证信息。

- [ ] **静态分析**：解析依赖后运行 `flutter analyze`，要求零问题；重点核 Riverpod family、重试与流类型、`ref` 生命周期、Git 依赖导出、测试替身和组件参数。
- [ ] **单元 / 组件**：`flutter test test/perf/providers_data` 验值键、TTL、预览、epoch、历史编码和日志；`flutter test test/download` 验异常区间、保留旧成品与首块复用。运行 `test/player_stall_recovery_test.dart`、`test/player_progress_drag_test.dart`、`test/danmaku_layer_test.dart`，覆盖重试上限、销毁接管、拖动与纠偏连续性；最后 `flutter test` 全量回归布局、刷剧、同步、更新和投屏。假播放器不能代替真实双路提升。
- [ ] **构建与启动**：在合规签名环境验证 `flutter build apk --release --split-per-abi`。低端、主流 Android 手机分别测冷/热首帧、首屏可交互、首访各 Tab、滚动保留；损坏偏好或离线仍可进首页。
- [ ] **切集与起播**：分开记录点击、取址、open、首个可见帧与出声；对照冷开、暖头、真实第二路提升、手动/自动切集、切档、回拖和本地优先。核对音轨、弹幕归属、实例和纹理释放。
- [ ] **弱网**：有/无备用连续失败、提升后断流、暂停后报错、停滞和手动重试；区分恢复器动作与 SDK 实际请求，核对位置、意图和停止条件。刷剧弱网换批、同 cursor 乱序、长列表换短列表均查旧回包与越界。
- [ ] **后台与退出**：锁屏、来电、定时关闭、投屏接回、快速退页；核对正片强制保存、预热门禁、刷剧无后台误播、手动暂停不被唤醒、WebDAV 冲突重试及连接收尾。
- [ ] **下载**：批量去重、双槽停滞和取消重加、低空间、断流、错误 206、整包 200、主备切换、删末集与同目录写入交错；检查成品字节、可播性、索引、半成品与离线重启。
- [ ] **弹幕与兼容**：密集弹幕、暂停/恢复、倍速、纠偏完成下一帧、连续 seek、反复进退，记录 UI/raster 帧耗时和内存趋势。另测折叠屏断点、TV 遥控、桌面小窗与键盘、iOS 单路播放；更新核验 ABI、坏镜像、摘要不匹配及慢速持续收包。

若 R01–R04 任一补丁遗漏或场景复现，恢复为阻塞项；验证结论按设备、构建和复现步骤回填风险登记表，不用静态审查替代运行证据。
