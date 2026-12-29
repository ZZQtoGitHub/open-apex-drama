# ApexDrama Android 手机性能优化 · 集成代码独立复审

**结论：可进入 PR / CI，当前没有未修的 P0/P1 源码阻塞项。** 首轮独立复审发现 4 个 P1：缺主路时重试无效、预载提升后缺错误订阅、销毁中换集可能沿用旧进度、下载区间缺少完整性校验。复核并行补丁后，四条具体反例均在源码上被拦截，不再阻塞。另有 25 个 P2/P3 仍开放，包括待验证的风险而非 25 个已经复现的缺陷。**没有运行过 CI 或真机，不构成直接合并或发布结论。** 逐项状态见 [风险登记表](risk-register.md)。

- 树 / 任务：`tree-4357f91920cae1ea / core-audit`。基线 `baseline-2400da1` = `2400da13fcf3a71550c1455988eadf07c54e0a0c`（v1.11.0+210）；对象是 `perf/android-mobile` **未提交工作树，无独立复核 commit**，HEAD 仍为基线。复核时 Git 跟踪差异 27 份（24 份 lib + 3 份测试），另读新增日志队列、三份 provider/data 测试及模块报告。方法为逐文件对照基线，反查真实调用方、跨 `await` 的对象和代次、错误/取消出口，结合 codec、断言与反例复核。模块自述仅作比对，不作验证证据。
- 复核快照（`read` 的总行数，按仓库内唯一文件名列示）：`player_screen.dart` 8126，`data_providers.dart` 407，`watch_store.dart` 596，`sdk_repositories.dart` 1139，`resolve_log_queue.dart` 69，`download_providers.dart` 285，`download_task.dart` 386，`download_store.dart` 300，`downloads_screen.dart` 490，`app_shell.dart` 363，`watch_feed_screen.dart` 1274，`danmaku_layer.dart` 434，`danmaku_layer_painter.dart` 87。下文行号从 1 起算，指复核版；“首轮”描述补丁前的行为，不表示复核版仍有该缺陷。若工作树继续变化，应按符号重新定位。
- **证明**＝源码可直接证明分支或不变量；**推断**＝源码可合理推断，依赖特定时序或外部返回；**待真机**＝必须真机或 CI 验证。复审只用静态源码、消费点检索和 Git 对照；无 Flutter、Dart、Android 工具链，未运行分析、测试、构建或性能采样。下面的反例是静态推演，数值是配置、构造输入或断言，不是实测。

## 1. 播放页：恢复预算正确不等于所有恢复入口可达

本节 `P` 指 `lib/screens/player_screen.dart`；其余文件单列。已核对进入、切档、切集、预载提升、报错、切季与投屏接回。

### R01 · 原 P1 · 证明：空 Player 时的手动重试（既有，已修）

**链路。** `lib/screens/player_screen.dart:1377-1384,1423-1439` 首建捕获初始化失败，在 `createPlayer` 返回后才赋值。另三条路径先退役再创建：`lib/screens/player_screen.dart:1558-1563,1579-1609` 软解、`lib/screens/player_screen.dart:2453-2479` 切档、`lib/screens/player_screen.dart:4874-4906` 提升后回退。错误 UI `lib/screens/player_screen.dart:5633-5634` 现调 `lib/screens/player_screen.dart:1897-1921`，最终进入 `lib/screens/player_screen.dart:1973-1999,2076-2081`。

**首轮反例。** ① 首建抛错但后续工厂可以成功。② 页面 `mounted`、提示存在、`_player == null`。③ 原按钮直调 `_boot()`，空值检查立即返回，根本到不了重置预算的分支。普通网络错误有现存 Player，不能用它的成功重试否定此问题。

**最小安全修法及复核。** 已新增 `_retryFromError`，检查挂载、退出、定时关闭和 loading；没有实例才 `_tryBuildMain`，失败保留错误可再点，成功再普通启动。保留 `_boot` 的空值保护，避免迟到回调自动建路。`test/player_stall_recovery_test.dart:207-232` 注入连续两次失败、第三次成功并断言只开一路；还需 CI 实跑及覆盖切档重建失败。

### R02 · 原 P1 · 证明：预载提升后缺在线错误监听（既有，已修）

**链路。** `lib/screens/player_screen.dart:4416-4438,4458-4478,4507-4545` 创建备用路，Android 暂停开流，核对尺寸、时长后移交。`lib/screens/player_screen.dart:2656-2664,2842-2846,4570-4575` 的自动/手动下一集绕过 `_boot`，直接到 `lib/screens/player_screen.dart:4605-4624,4645-4676,4699-4718`。现与普通启动 `lib/screens/player_screen.dart:2173-2185` 共用 `lib/screens/player_screen.dart:1923-1964` 的在线错误监听，进入 `lib/screens/player_screen.dart:2485-2545` 的备用→刷新→停止链。

**首轮反例。** ① 提升取消了旧 error 监听，只重挂 completed、进度、log。② 新路发非解码类网络 error，不发 completed，随后 `playing=false, buffering=false`。③ `lib/screens/player_screen.dart:1459-1479` 传 `active=false`，`lib/player/playback_health.dart:14-27` 只重置观测；黑帧检查也要求播放且有进度（P:4753-4775）。`lib/player/player_environment.dart:82-123` 的探针只记账，P:1500-1530 只处理特定解码日志。故旧链路即便有新额度也没有恢复入口。

**最小安全修法及复核。** 已在提升后恢复音量/播放前挂 `_listenOpenError`，校验订阅、实例、代次、未销毁和非投屏，先撤自身再恢复。提升在线流取当前进度，排除本地文件，未误走暖头分支。`test/player_stall_recovery_test.dart:263-274` 只构造普通在线流双 error；P:895-899 对注入 `platformPlayerFactory` 的测试关闭双路，因此仍要强制真实提升后断网，并覆盖暂停时的用户意图（R06）。

### R03 · 原 P1 · 时序推断，修正可证明：重建时换集（已修）

**链路。** `lib/screens/player_screen.dart:1500-1530,1567-1589` 的软解降级与 `lib/screens/player_screen.dart:4753-4793,4867-4885` 的黑帧回退先捕获流、进度和播停状态，现共享 `lib/screens/player_screen.dart:1534-1564` 退役协议。普通切集、选集、选季来自 `lib/screens/player_screen.dart:2829-2882,3487-3498,3564-3587`，目标进入 `lib/screens/player_screen.dart:1983-1999,2065-2081,2244-2259` 接管、找集和 seek。

**首轮反例。** ① A 播到 45s，X 销毁尚未返回。② 用户切无预载 B，启动代次变更但 X 仍相同。③ 原重建只查实例，返回后创建 Y，以 A 的位置和播停态再次 `_boot(isRecovery:true)`。④ 新 token 反而淘汰 B 的普通启动；选中 B 的流却会 seek 到 45s，还可能跳过预算重置。`_pickStream` 按新 bundle 的档位匹配（P:2400-2407），故不是“必然播放 A 的 URL”。基线已有复用窗口，本次预算规则使其有额外后果。

**最小安全修法及复核。** 不能只在销毁后检查 token 并返回，那样新启动仍会拿到已销毁的 X。现 `_retireMain` 在取消订阅后先查 token 和 owner；尚未销毁时，新 `_boot` 可补挂 completed。若已启动销毁，后来的 `_boot` 等同一 `_mainDisposal`，最后仅最新代次能 `_detachRetiredMain`、建路并按自己的位置启动。退页和提升不重复销毁（P:1712-1719,4620-4622）。`test/player_stall_recovery_test.dart:234-261` 使用可控销毁栅栏、旧进度 19s，检查只接管一次、无旧 seek 且仍可连播。原生销毁抛错被吞或一直不返回仍需验证，并未证明底层必定释放。

### 恢复预算、清错和异步边界（R05–R09）

**证明。** `lib/player/playback_recovery.dart:14-33` 有备用则用一次备用，再一次刷新，否则停止；无备用直接刷新。P:1973-1987,2065-2081 不是一进函数就重置：拿到有效分集后，普通启动才 `_recovery.reset()`，每次到达该处均 `_health.reset()`。分集阶段就失败不在本轮消耗备用或刷新。手动重试（P:1917-1921）、上下集（P:2860,2882）、选集（P:3497）、换季（P:3587）、用户切档及其一次兜底（P:2474-2479,2577）、投屏接回不同集（`lib/screens/player_cast_part.dart:181-187`）都未把用户入口标成 recovery。P:4616,4645-4662 的提升在交接新集前递增令牌并重置两套状态，不会自然继承上一集的额度。

| P 中 `isRecovery:true` 位置 | 谁调用、保留什么 |
|---|---|
| 1584-1589 | 硬解失败改软件解码，保留原目标进度与播停态；同集不补额度。 |
| 1945-1954 | 暖头播放异步报错，带同一 bundle 改直连。已起播时取当前进度，加载中用零。 |
| 2216-2224 | 暖头 `open` 抛错，改直连；未传恢复位置/暂停参数，采用默认值。P:2110-2113 的 `directRetryBundle == null` 条件避免再用暖头。 |
| 2493-2505 | `_recovery.next` 已标记 backup，指定备用 URL 重开，不重置。 |
| 2531-2545 | 刷新或预取失效时作废当前 ID 再取址，保留预算。P:2309-2317,2337-2346 也能进入，故不能把“决策一次 refresh”解释成“底层只请求一次”。 |
| 4880-4885 | 预载提升后黑帧/软解回退，重建同集，不补额度。 |

- **证明**：P:1741-1748,1767-1787 要求错误存在、非加载、同剧同集、正在播放未完成、正位置且与出错位不同。`_errorPosition == null` 时 `position > Duration.zero` 即可补额，不是“永远清不掉”。回退也清遮罩、重置健康，但不补额度；之后 `_error == null`，自然前进也不再补额。向前 seek 与自然推进没有区分。若按连续故障而非按会话计数，需独立判断稳定进展，不能简单每帧 reset。普通 error 传原 `resumeFrom/playWhenReady`（P:1956-1961,2175-2184），不同于停滞与提升取实时进度（P:1487-1493,4666-4674）；提升仍传 `true`，用户暂停后报错应单测。
- **证明**：P:2023,2037-2059,2100-2106,2150-2157,2189-2228,2239-2287,2304-2308,2333-2336 的分集、取址、帧等待、属性、open、音量、倍速、duration、seek、播停与 catch 主要回写前有 token/owner 保护；取消不了已发到 native 的命令。P:2605-2615 跨季另查路由、代次、定时与 completed。P:4416-4438,4475-4490,4507-4567 的 Android 预载逐步查代次，未移交资源在 finally 回收。不能推及全部路径：`lib/screens/player_cast_part.dart:189-202` 同集接回 await seek 后没有再核对主路，仍可能对旧路发 play。
- **证明 / 待真机**：P:1737-1763 将位置写入 `_danmakuClock`，不再每个 position 都为刷新时间而整页 `setState`；清错、视频尺寸改变、预载就绪等仍可重建。P:5771-5778,6764-6797 时长事件重建时间轴，位置只刷新时间、进度与语义，分母与总时长标签来自同一快照，零时长回零、比例钳在 0–1。换播放器的 `ObjectKey` 重取其当前时长，不存在一套独立遗留 max。相同 Player 换流时能否先送新 duration 仍要测；桌面小窗 P:5067-5107 另有快照。`test/player_progress_drag_test.dart:110-148` 用非 const 配置身份和 30s/120s→30s/60s 的语义断言，不覆盖提升后跨实例切换。
- **证明 / 推断**：P:820-829,3521-3559 手机判定为 Android、非 Web、最短边小于 600；关弹幕只登记 `(seriesId,episodeId)`，同目标只合并在途返回，异步结果查 mounted、generation 及两个 ID，旧 finally 不清新 pending。P:2018 解析前置空 ID，旧结果此时抵达会丢弃；新路成功后 P:2287 可重新发起。**已显示列表**不是同一保护：P:4186-4204,5549-5567 只按开关和非空绘制，P:3530-3532 才清旧 cues，慢切集或失败时可能短暂显示旧内容。提升只有 `info != null` 才启动加载（P:4720-4722）。建议给显示列表附属主键。
- **待真机**：P:4416-4424,6503-6517 预载 Android 路径含 TV/平板；P:4699-4718 只有手机先请求旧路静音，异步不等待，P:4729-4736 延迟 300ms 后停旧路，不能静态证明完全无双音。`test/player_stall_recovery_test.dart:276-361` 涵盖连续错误、手动重试、普通连播、手机弹幕合并与大屏主动加载；应再测后台/定时/投屏切入。

## 2. Provider、搜索与 SDK（R10、R11、R15–R21）

### 生命周期与消费点

- **证明**：`lib/providers/data_providers.dart:84-143` 的容器内 Set 按插入顺序保存释放回调；新项超过限制，先取 `entries.first` 再单独调用，不是在遍历中修改集合。回调取消 timer、移除自己、关闭这份 link；不是 `invalidate`。有活跃监听的页面仍活着，监听中的键可以占 FIFO 名额，TTL 从成功开始，不是最后离开或最近命中时重新算。`_request` 在等待前持临时 link，成功 `ref.mounted && keepIf` 才加保活，finally 对仍有效的 ref 关临时 link，销毁回调移除计时器和集合项。显式失效仍可替换构建；不完成的 Future 不受成功窗口约束。
- **证明**：`lib/providers/data_providers.dart:149-164,247-274` 榜单以两个字符串的 record 作值键，错榜不保活。`lib/screens/rank_screen.dart:43-66,86-105,145-162` 只给一级回退做了同键重取；`lib/widgets/rank_tab_bar.dart:67-78` 点二级 B 仍可能命中 `_ids == next`。分集仅非空留窗，抛错才按两次 600ms 的策略重试；空列表不是错误，`lib/screens/drama_detail_screen.dart:95-105,119-154` 当前仍 watch，重复点击可能只再读同一空值。异常分支 `ref.invalidate` 先于 mounted 检查，应调换顺序。`lib/data/repository/sdk_repositories.dart:773-817` 若有旧列表，仓库可在失败/空值时退旧，provider 看到的会是非空成功。
- **证明**：`lib/providers/watch_providers.dart:105-117` 是纯派生的 autoDispose。全仓业务 `isFavoriteProvider` 仅 `lib/screens/drama_detail_screen.dart:105` 和 P:5145 使用 `watch`，未发现依赖其无监听存活的一次性读取。P:3505-3517 的只读详情使用另一个 provider，受 `_request` 在途保护。
- **证明**：`lib/providers/data_providers.dart:290-306,332-346,350-405` 中四个固定频道的空 cursor 常驻，包含首屏 fallback；翻页成功额外保留 8 键 / 5 分钟。审查期间已加入 `keepIf: !feed.isFallback`，早期“失败翻页必定额外保活五分钟”的结论撤销。`test/perf/providers_data/window_test.dart:102-170` 涵盖 TTL 期间仍有监听、只读详情、推荐首屏与翻页分离、降级页**无人监听并 pump 后**释放。`lib/screens/home_screen.dart:67-69,80-98` 也可能仍 watch 相同翻页键，不能把不保活理解成强制刷新，见第 5 节。

### 搜索顺序、在途表和迁移边界

- **证明**：`lib/data/repository/sdk_repositories.dart:112-185` 先取摘要、筛剧、等批量详情；有候选才同步调用 `onPreview(preview)`，随后等待探测再完成 Future。`lib/providers/data_providers.dart:183-202` 每次构建独立单订阅 controller，先 add 预览、最终 Future 的 then 再 add 结果或错误、结束 close，`distinct()` 可抑制复用同对象的重复页；非 SDK 走一次 `asStream`。同一构建不会因探测快慢发生“最终页先到、预览覆盖”。不保证每条事件都对应一个可见渲染帧，也未取消退页后的 SDK 请求。
- **证明**：全仓 `searchResultProvider` 业务消费仅 `lib/screens/search_screen.dart:775-820` 的 `ref.watch`、`AsyncValue<SearchPage>.when` 和错误 `invalidate`；没有业务 `AsyncValue.data` 构造依赖、`valueOrNull`、`ref.listen` 或 `.future` 等最终页的旧调用。`test/perf/providers_data/repository_test.dart:114-144` 明确 `listen` 等补齐，`.future` 可先得到预览。UI 的 `data:` 合并 `_more` 属另一条链；`lib/screens/search_screen.dart:193-234` 直接调用仓库分页，A→B→A 旧响应仅按 query 检查，错误/清 loading 甚至只看 mounted，建议加分页代次。
- **证明 / 推断**：两次 build 都遍历同一个局部 `dramas`，每项产出一项；当前 UI 创建自己的拼接列表，不会修改 `previous.items[index]`。但 `lib/data/repository/repositories.dart:93-103` 的 `final List` 可变，若后来预览回调原地排序或删项就不再安全。更现实的反例是 R17：成功缓存 FIFO 已满，A 最早、B 要探测；预览中 A 有值，B 成功在 `lib/data/repository/sdk_repositories.dart:275-280` 挤掉 A，终页 `:136-155,296-297` 重查全局表时 A 退到 0。修复只需本页保留已知季数，不必扩大缓存。
- **证明**：`lib/data/repository/sdk_repositories.dart:189-201,230-288` 成功和失败各 256 键，失败冷却 10 分钟，单页最多 3 个不同候选。FIFO 只删这两张表，不删 `_seasonInFlight`，在途键无全局并发上限。`:426-437,519-535,1075-1093` 详情、池和季数共用 `_dedupe`；完成时 `identical(inFlight[key], created)` 才移除，回调不返回被移除的 Future，既不自等待也不误删新请求。`:880-885,908-946,974-979` 失效升 epoch，普通/轮换结果都校验写回；旧调用者仍可拿到自己的返回值，调用方必须自行判旧。`test/perf/providers_data/repository_test.dart:146-170` 有并发池和轮换迟到案例。

### Android 日志队列

**证明**：`lib/data/local/resolve_log_queue.dart:10-42` 限待写 32 行、每行截 1024 个 UTF-16 单元后可加省略号，另有一个在写批次。满时 `_dropped++` 一次；有普通行先移最老普通，全关键时新普通直接放弃。新关键时以新类别为初始集合逆扫，保留各类最新一条，淘汰最老的冗余行，不一定和新行同类；32 个位置、3 个关键类别，必有重复，不会 `removeAt(-1)`。若未来改容量或种类，需显式保护。`test/perf/providers_data/store_log_test.dart:69-103` 中 35 条关键与 1 条后到普通争 32 位，预期丢 4，另测失败后续写。

**证明 / 推断**：`:44-68` 清队列和计数后再 await；异常吞掉会丢整批及其中的累计计数，不会永远占住写者；**挂起不返回**则相反，`idle` 只表示所取那轮 drain，不能保证未来写入或成功落盘。是有损排队而非对生产者施加等待；文件没有轮转。`lib/data/repository/sdk_repositories.dart:985-995,1036-1066` 取址失败/重试有类别，弹幕等一般异常默认 ordinary，仍有控制台输出。异步仅 `Platform.isAndroid`，含 TV；桌面和 iOS 仍同步写诊断，不涉及观看记录。

## 3. 观看历史：对照 codec 和断言，没有发现表头拼接缺陷（R30）

**证明。** `lib/data/local/watch_store.dart:116-150,238-261,275-291,303-315` 中本地键仍是 `watch.history.v1`，`load()` 实际调用 `_decodeList`，不是 WebDAV 的 `_decodeEntries`。快照字段仍经同一 `toJson/fromJson`；公开列表是不可修改副本。`:551-555` 全量是按列表顺序编码各条对象；`:576-596` 读 List、Map、再构造快照，坏 JSON 或类型错误回空。不能仅以“能 jsonDecode”判断兼容，还应逐项对照完整编码和反序列化。

| 输入或操作 | 源码可直接推出的结果 |
|---|---|
| 空、1 条、2 条、更多 | `:474-490` 非快路径或少于 2 条直接全量。以 A、B、C 代表完整 JSON 对象：尾 `[B]` 去掉首字符是 `B]`；`'[$first,$tail'` 因此为 `[A,B]`，多条是 `[A,B,C]`。多加一个 `]` 才会破坏格式。首尾对象均经 JSON 编码，标题内引号、括号、换行不参与结构分割。 |
| 首次写旧库、更新非首项、插入超限 | `:258-261,334-352` 默认未确认有序；即便第一次命中下标 0 也必须按时间倒排并截 100，随后才可快写。快写不增长度，不会绕过新增时裁剪。 |
| 表头时间前移、迟到或并列 | `:197-213,466-472` 取较新时间，时间相等选 incoming；同集保更大进度、异集按较新记录。合并后时间不减，已有倒序不被破坏。并列不保证其他记录稳定排序，但满足原比较器。 |
| 生成尾缓存后删除、清空、复活 | `:353-385,474-483` 实际删除和清空走默认 `_saveHistory()`，第一次 await 前清尾；无操作不必清。删除保序，清空后首次插入重新全排。复活删墓碑，必要时另存并通知。 |
| 云同步替换、截断后再快写 | `:439-462` 复制、排序、截断，再走默认保存清尾，不发本地变更事件。`lib/services/watch_sync_document.dart:23,52-86,90-115,133-154` 用 store 快照按 ID 另组 schema 1 对象并逐项解码，不上传本地拼接串；排序语义与本地时间序不同但不冲突。 |

**测试对照，未运行。** `test/watch_store_test.dart:42-65` 断言倒序及非首项去重置顶，`:67-96` 断言同集零进度不覆盖、换集不继承，`:98-108` 断言 110 条保留最新 100，`:110-131` 检查删除、清空与重载，`:133-175` 检查单条 12 字段及 JSON 往返，`:177-185` 检查损坏降级。新增 `test/perf/providers_data/store_log_test.dart:8-67` 把带转义标题、101 条无序旧数据、连续快写、插入/删除、同步替换为两条、清空复活与全量编码字符串逐次对照。还应补较旧时间携带较高进度、时间相等、同步后重新 load，以及异步写错误。当前仍每次写完整字符串，不是事务；不同调用完成顺序、进程中断和平台写失败只能通过故障注入/真机确认。

## 4. 下载：吞吐优化不能放宽成品判定

### R04 · 原 P1 · 证明：206 局部文件误提交（既有，已修）

**链路。** `lib/screens/drama_detail_screen.dart:838-864` → `lib/providers/download_providers.dart:115-142,157-194,205-227` → `lib/services/download/download_task.dart:87-111,178-222,225-265,283-372`。刷新及展示见 `lib/providers/download_providers.dart:241-250` 和 `lib/services/download/download_store.dart:48-56,90-104`。下次播放 `lib/screens/player_screen.dart:2098-2106,2158-2159,2173-2185,2366-2395` 只要本地成品存在就优先用，并跳过联网错误恢复。

**首轮反例。** ① 请求 `bytes=0-`，响应 206，`Content-Range: bytes 0-99/*`，只发长视频的前 100 字节即正常结束。② 只解析斜线后的数字，`*` 转整数失败，`total` 留在 0；即使加了非空和已知总长检查，这个响应仍会放行。③ rename 成 mp4，管理器补 1、移行刷新；下次本地优先，可能反复打开坏片。分块另有等长但起点错误、总长前后不一致的情形。无总长的 **200 整包** 与 **206 区间** 不能等同。

**最小安全修法及复核。** `lib/services/download/download_task.dart:337-372` 现统一校验恰有一个区间头、数字起止和总长、起点匹配、终点等于预期并在 EOF 截断、如有 `Content-Length` 则等于段长。`:234-262` 明文 206 必须从 0 覆盖至末尾，缺头、星号、前缀不再放行；合法 200 仍允许未声明总长。`:194-222` 拒绝溢出、空体和已知总长短体，开始写后断流不拼接备源。`:300-327` 每块都校验起点、末尾、实长与跨块总长；仅首个有效响应确定 `_rangeTotal`，不会拿段长当总长。`:137-168,319-326` 复用进一步要求请求从 0 到 `chunkSize-1`、响应头精确匹配规范字符串、消费位置为 0、布局总长和首块长度吻合；合法但书写不同的头只会导致重取，不复用。

**剩余验证。** `test/download/download_task_test.dart:36-55,82-139` 的本地服务构造规范区间，覆盖成功下载和分块；不能由此推断异常响应已通过测试。CI 应覆盖缺头、星号、错误起点、短体、空体、跨块总长改变、200 未知长度和主备切换，断言失败无新成品、无成功提示、下一项继续。真机核对 CDN 是否对开放尾端请求做短分段；严格拒绝可能转为显式下载失败，而不是安全续传。

### 队列、资源和完成语义（R22–R26）

- **证明**：`lib/providers/download_providers.dart:86-108,115-142` 以 episodeId 为全局键，插入顺序 Map 同批去重，现有 active（包括取消收尾）不再接受，先登记再发布一次批量列表，后续每个 running/失败仍有通知。`:144-179` 待运行取消从 FIFO 删并释放，运行项仅标取消；`_pumping` 防同步 listener 重入。取出 ID 到 `_run` 之间若收到取消，任务起始即检查；`:181-194,251-265` `_running++` 在首个 await 前、所有早退/错误/正常返回均走一次 finally 减计并补泵，不存在单凭 `cancel()` 正常返回就永久占槽。若 `task.run()` 在取消后正常结束，`:241-250` 跳过补 1，仍移行刷新；rename 已发出时无法保证撤销已提交文件。
- **证明 / 推断**：`:193-224` 取址、找根、写 meta 后查取消，尚未创建 task 时若 Future 不归来，两个槽仍能被占满。`lib/services/download/download_task.dart:69-74,267-281` 可强关本任务 client，连接/响应头有超时，活跃响应体没有单独无进展 deadline；不可用提前释放相同 ID 写锁代替可取消等待。`:235-252,295-315` 不接受的头会取消响应订阅，头合法但实收空体则在 EOF 判错，分块可尝试备源，最终 `:125-128` 强关 client，没有空体分支必泄漏的证据。
- **证明**：`:97-128,188-222` 成功 rename 前查取消，取消、rename 文件异常、明文 `DownloadUnsupported` 尽力删 part；其他异常包括部分写端异常、加密路径普通失败仍可能留 part。`lib/services/download/download_store.dart:90-97,116-125` 跳过临时文件并尝试清理超过 24h 的残留。`lib/providers/download_providers.dart:225-244` 已知总长首个正值、达到总量或 100ms 即推，成功未取消再补 1，未知总长也有末值；`ValueNotifier` 相同值可合并，且移行前不保证出现完整渲染帧。字节进度为 1 也可能早于 flush/rename，不能当作已提交。
- **推断**：`lib/services/download/download_store.dart:139-168,202-231` 用独立 completer 在 finally 释放同路径 meta 写锁，不传播前一写入异常。但“写完 meta 到建 part”间 `deleteEpisode` 可删最后一集及目录，新任务随后 `lib/services/download/download_task.dart:91-95` 重建目录却未重写 meta，扫描 `:53-56`（下载存储）跳过。`lib/screens/downloads_screen.dart:135-164` 提前捕获剧 ID 与管理器，成功即刷新，`refreshStore` 在 `lib/providers/download_providers.dart:104-108` 已查 `_ref.mounted`；多根部分删除失败仍跳过刷新。批量 UI 的选中数也不一定是接收数。

## 5. 壳、刷剧与焦点（R10–R14、R29）

- **证明**：`lib/screens/app_shell.dart:34-78,212-280,305-356` 用固定七槽，初始 `_index=0` 且仅首项 true；所有实际设置 `_index` 的入口含个人页快捷跳转都同步写 `_visited`，宽窗榜单/更新也走 `_selectTab`。`lib/screens/home_screen.dart:104-128` 窄布局直接 push；`lib/app.dart:20-50` 未见直接注入非零索引的深链。断点重排仍用同一 `_contentKey`。`lib/screens/app_shell.dart:115-128,250-253,286-290` 保留触摸返回交系统、遥控收焦点/回首页、刷剧 active 条件及独立 WebDAV 监听。未发现正式启动能选中空槽；热重载保留旧 State 不等于冷启动，未来增加路由恢复需补齐 visited。宽窗 3/4 缩窄后底栏没有对应项（`lib/widgets/app_bottom_nav.dart:40-74,90-97`），须验证遥控返回。
- **证明 / 推断**：`lib/screens/watch_feed_screen.dart:108-133,606-620,720-759` 的 `_pending` 身份保护、`mounted + generation + requestCursor` 和同代 finally 能拦旧续体，Set 同时去已有与批内重复，fallback 不混入真实流。反例：旧页请求 c 在飞；`:1076-1104` 换批仅作废首屏；新首屏游标又叫 c；新代通过相同 `HomeFeedKey` 读到旧 Future，**新续体**自带新 generation 和 c，因此可以接收旧页。游标若全局稳定属复用，若仅批内有效则串批；需 SDK 契约或带不同批次 ID 的替身验证。首屏“推荐”应继续共享，分页按需隔离。
- **推断**：`:1110-1155` 以 items 列表身份变化触发重置；先 `_index=0` 再下一帧仅在 `page.round()!=0` 时跳转。复用同一 List 但更换 cursor、刷新时拖动到 0.4、重置后旧回调抵达都不在此保证内。`:898-944` 部分读取前查范围，但最终 `_feed[index]` 未查。建议回调首行核对索引，post-frame 捕获代次，并复核用户是否已开始新手势。`:644-664,739-758` 全重复但新游标只推进一次，无更多可翻页面时可能需要显式重试或有限空页跳过。
- **待真机**：`:274-291,918-938,1184-1209` 在帧尾保留 ±1，过远节点 `hasFocus` 时先 unfocus 后 dispose；这不是“原页面已卸载”的证明。`lib/widgets/watch_feed_page.dart:38-40,190` 将外部节点交给按钮。非 active 前后都可能排到请求焦点的回调，快速滑动转 Tab、遥控确认、页面保活与刷新短列表要在断言模式覆盖。没有静态证据宣称必崩。最稳妥是子页自行持有/释放节点，父页只查已挂载节点，帧尾再判当前路由、索引、active。

## 6. 弹幕绘制与时钟（R27–R28）

**证明**：`lib/widgets/danmaku_layer.dart:132-134,166-178,217-263` 首帧用真实位置，暂停不启 ticker；停止、重新启动均将 elapsed 基线归零，替换仍在播放的 playing 源则保留现有 tick。暂停定位或偏差大于 1s 直接对齐，恰为 1s 仍走纠偏。审查中发现的完成帧回跳已在末次快照 `:286-308` 改为保留 `_correctionStartedAtTick`：若起点 10s、纠偏 +0.1s、1x，300ms 帧为 10.4s，下一帧 316ms 应为 10.416s；这只是期望推演，需 CI 校验。`:181-203` 只替换 position 对象时仍没把 `_baseAtTick` 同步到当前 tick，活跃时可能叠加旧 elapsed；常规播放页复用同一个 notifier，风险低。

**证明**：`:205-214,337-363,383-385,415-417,429-432` 分别覆盖整体销毁、布局更替、零宽与无空轨的 painter 释放。`lib/widgets/danmaku_layer_painter.dart:38-76` 在按 offset 升序且共用 travel 的前提下二分首个 `end >= ms`，随后遇 `start > ms` 停，首帧、正反跳转不依赖上次索引。首尾均含等号，固定轨道分配 `lib/widgets/danmaku_layer.dart:396-401` 却允许恰好相差 travel 的两条复用同轨，因此交界毫秒双画。滚动 `:403-411` 只算上一条尾部离开入口的时间，长后条走得更快，仍可在出口追尾。这是既有轨道规则，不是二分漏算；建议固定区间统一为左闭右开，滚动同时约束出口间距。

## 7. 其他集成文件与跨平台影响

| 工作树位置 | 证明与验证边界 |
|---|---|
| `lib/app_state/appearance.dart:11-23`；`lib/main.dart:59-114,128-146` | 主题/运行时缓存异常有降级，桌面窗口插件仍按平台 gate。多项偏好仍按序 await；后台刷新调用在 runApp 之前发起但没有等待，不宜声称所有初始化都移到首帧后。 |
| `lib/services/runtime_config.dart:218-263` | 共用一次解析结果、按字段取值，坏响应可换源；配置多字段逐次保存，不是原子更新。核验脏缓存及 SDK 首次创建的顺序。 |
| `lib/providers/sync_providers.dart:171-210,215-235` | 同步和测试连接分别独占 client，finally 关闭。同步后 await 保存再 invalidate，容器销毁途中仍需验证 ref 有效性；AppShell 常驻不等于所有测试容器永不销毁。 |
| `lib/services/dlna/cast_controller_poll.dart:197-222`；`lib/screens/player_cast_part.dart:155-203` | 自动下一集、断流出错先 return，进入 ended 才关 timer；核验接收端停止后恢复、切集、退页及接回本地，不改平台发现/权限。 |
| `lib/services/update_service.dart:119-169,470-502`；`lib/services/update_mirror_probe.dart:62-89,177-236` | 检查命中缓存后无需再次选 ABI；探测看缓存后再取 ABI，独占客户端结束时关闭。应覆盖 armv7/arm64、稳定/预发布和镜像失败，不能从消除一次调用推出更新包选择必然无误。 |
| `lib/services/update_download_race.dart:215-270`；`lib/services/update_stall_watch.dart:17-50` | 失败也取消响应订阅后关闭 sink；Stopwatch 记录最后进展，Timer 只补剩余间隔，非总时限。测试注入虚拟时间时应保证 Timer 与单调钟同源；验证停顿后迟到数据、慢而有进展和清理异常。 |

**影响面**：共享 Dart 路径包含壳懒挂载、provider 生命周期、搜索双阶段、下载、历史、弹幕时钟、播放主路守卫与恢复，Windows/Linux/macOS/iOS/Android TV 均可能观察到时序变化。Android 手机专属弹幕延迟和旧路静音使用屏幕尺寸启发式；Android 日志、预载的部分守卫不是仅手机。双路 gate 在 P:6503-6507 含 Android 与三个桌面，不含 iOS。不能用手机结果替代桌面小窗/键盘、TV 焦点或 iOS 基本播放检查。

## 8. 剩余风险与下一轮优先级

共 30 项。首轮 4 个 P1 和 1 个 P2 已有源码修正，尚待回归；余下 16 个 P2、9 个 P3 均不阻塞当前代码进入 CI。独立发现不只包括原四个 P1，还包括普通开流与提升的恢复位置不同、已显示弹幕与请求的归属分离、同游标跨代复用、同页季数退化、目录删除与 meta 写入竞态等。登记表逐条给出触发条件和证据级别。

| 范围 | 级别及状态 | 是否阻塞 |
|---|---|---|
| R05–R09 | P2 开放：补额语义、恢复位置、旧弹幕、时长事件、音频交接 | 否；R08/R09 要看平台事件次序 |
| R10–R14 | P2 开放：分页跨代、共享降级、刷新、焦点、无新增页 | 否；R11 已排除失败翻页额外保活，活动监听仍在 |
| R15–R17、R19 | P2 开放：二级榜重试、空分集、季数退化、旧翻页 | 否；优先修可直接构造的错值 |
| R18、R20–R21 | P3 开放：可变预览、在途上限、有损日志 | 否；当前 UI 不原地修改预览 |
| R22–R23 | P2 开放：下载无限等待、目录生命周期 | 否；依赖挂起或特定文件操作交错 |
| R24–R26 | P3 开放：接受计数、末值与提交、部分删除刷新 | 否 |
| R27 | P2 源码已修：纠偏回跳；`test/danmaku_layer_test.dart:218-256` 新断言待运行 | 否 |
| R28–R30 | P3 开放：弹幕轨道边界、窄窗焦点、非事务写 | 否 |

**下一轮最值得做的 5 项**（按影响面、后果和修改风险排序，不是测得的发生率）：

1. **R06 普通流恢复位置与手动暂停。** 直接影响用户续看。已进入播放后使用实时位置，同时单独记用户播停意图；不能把断流导致的 `playing=false` 当作主动暂停。以 45s 报错、暂停后报错、尚未开始 seek 三组输入验收。
2. **R12 刷剧刷新后的旧索引。** 最坏会访问越界，入口保护成本低。先检查下标，再处理焦点/音频；回零回调核对新代次与手势。长列表滚动中换成单条列表，断言无越界且页面与播放 ID 相同。
3. **R22 下载无进展上限。** 两个槽同时不返回会牵连整个队列。先为正文增加无进展超时，再按阶段支持取消；验证两路先停后取消时第三项能启动，原写者结束前同 ID 不得重入。
4. **R23 目录删除与写入互斥。** 文件已存在但扫不到会浪费空间和下载流量。将建立占位和检查是否可删置于同一目录锁，避免整次网络请求持锁。交错删除最后一集与新集写入，冷扫必须能找到新成品。
5. **R17 搜索预览季数倒退。** 无需增加全局缓存或改变 provider 类型。保存本页已确认值，后续只增补；构造 256 个成功键、最老 A 与新 B 同页，断言 B 补齐后 A 不退为零。

## 合并建议

### 可以合并（仅指拆分后的静态判断，仍须 CI）

- 历史表头编码与失效、仓库同键在途移除和 epoch 回填保护、无监听保活上限、收藏派生回收、搜索预览顺序和同键流隔离。
- 壳固定槽懒挂载、进度局部刷新、已修正的纠偏基线、二分窗口和 painter 释放；下载批量登记、并发计数与取消收尾可保留。不要把这些判断扩展到未验证的设备体验。

### 需先修（当前 0 个源码阻塞项）

首轮 R01–R04 不再列为未修。若提交遗漏对应补丁，或 CI / 设备验证仍能复现空主路无法重试、提升后无恢复、跨集带旧进度、局部文件误提交，应恢复为阻塞。R27 已改为保留纠偏起点，不再按旧版回跳立项。P2/P3 不替代 CI 门禁，也不据此宣称无回归。

### 需真机验证（含 CI 门禁）

- CI 先做静态分析、全量单元/组件测试；新增可控工厂、错误流、dispose 栅栏、HTTP fixture、游标同值异代、满表季数、弹幕纠偏边界、历史重载场景。仓库 `AGENTS.md:137-146` 的大改动 PR、CI 全绿、merge commit 规则适用。
- Android 手机至少覆盖低端/主流设备、前后台、断网恢复、连续切集与切档、暖头或提升、弹幕开关、长刷、投屏与双任务取消。核对实际主路数量、最终进度、成品可播、首屏/切集时间和帧耗时分布；与基线使用相同设备、片源、网络和构建模式，不用模拟数值代替结果。
- Android TV 测遥控焦点和离屏声音；Windows/macOS 测小窗、键盘和预载；Linux 测窗口与更新；iOS 测普通播放、切后台、搜索与懒挂载。以上均是待办验证，不是已通过清单。
