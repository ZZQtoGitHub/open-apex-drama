# Android 手机集成复审 · 风险登记表

基线 `baseline-2400da1`（v1.11.0+210），对象为 `perf/android-mobile` 审查时工作树。行号从 1 起，仓库相对路径。`证明`＝源码可直接证明条件成立后的分支结果；`推断`＝源码可合理推断，仍依赖外部时序或数据契约；`待真机`＝必须真机/CI 验证。均不是运行结果。

**复核快照**：无独立 commit，HEAD 为 `2400da13fcf3a71550c1455988eadf07c54e0a0c`，复核的是其上未提交工作树（27 份跟踪差异及新增文件）。`read` 核对总行数：`player_screen.dart` 8126，`data_providers.dart` 407，`watch_store.dart` 596，`sdk_repositories.dart` 1139，`resolve_log_queue.dart` 69，`download_providers.dart` 285，`download_task.dart` 386，`download_store.dart` 300，`downloads_screen.dart` 490，`app_shell.dart` 363，`watch_feed_screen.dart` 1274，`danmaku_layer.dart` 434，`danmaku_layer_painter.dart` 87。未运行 Dart / Flutter 分析、测试、构建或真机测量。

**合并判定：当前 0 个未关闭的 P0/P1。** 首轮 4 个 P1（R01–R04）原本阻塞合并，复查并行补丁后，具体反例在源码层已被拦截；保留原严重级供追踪，**不是运行验证通过**。若缺少相应补丁或回归测试证明仍有问题，则重新阻塞。P2/P3 为非阻塞风险，仍须过 PR / CI 门禁。`独立` 指复审从代码推演出的具体反例，并非把各模块报告列的验证事项改名；`既有` 指基线已有同类缺口，不把它记作本次新引入。

### 状态索引

| 状态 | 级别 | 数量 | ID | 阻塞合并 |
|---|---|---:|---|---|
| 源码已修，待回归 | 原 P1 | 4 | R01、R02、R03、R04 | 否，补丁遗漏或复现则重开 |
| 源码已修，待回归 | P2 | 1 | R27 | 否 |
| 未闭环 | P2 | 16 | R05、R06、R07、R08、R09、R10、R11、R12、R13、R14、R15、R16、R17、R19、R22、R23 | 否 |
| 未闭环 | P3 | 9 | R18、R20、R21、R24、R25、R26、R28、R29、R30 | 否 |

下轮建议顺序：**R06 → R12 → R22 → R23 → R17**，排序依据和验收场景见 [核心复审第 8 节](core-audit.md#8-剩余风险与下一轮优先级)。

### 条目（保留首轮编号与原严重级）

| ID | 严重级(P0-P3) | 文件:行号 | 问题 | 触发条件 | 证据级别(证明/推断/待真机) | 建议动作 |
|---|---|---|---|---|---|---|
| R01 | P1 | `lib/screens/player_screen.dart:1377-1384,1423-1436,1897-1921,5633-5634` | **独立·既有·已修**：空 Player 原使「重试」直返；现先重建，与恢复额度无关 | 首建、切档或降级重建在赋值前抛错 | 证明 | CI 验证连续失败后手动成功，确认不自动循环、不产生双路 |
| R02 | P1 | `lib/screens/player_screen.dart:1459-1479,1923-1964,2173-2185,4645-4674` | **独立·既有·已修**：提升后原缺在线错误监听；现与普通启动共用一次性订阅 | 新主路报错且不再 playing/buffering，非 completed | 证明 | 补实际双路提升后中断；断言从实时进度恢复且旧订阅失效 |
| R03 | P1 | `lib/screens/player_screen.dart:1545-1589,1983-1999,2829-2860,4867-4885` | **独立·已修**：重建原只认实例，会把旧进度带入新集；现有代次、共享销毁和接管 | 等 cancel/dispose 时切集，新路复用旧 Player | 证明 | 覆盖 cancel 前后、两次连续换集、提升、定时退出及原生销毁异常 |
| R04 | P1 | `lib/services/download/download_task.dart:93-111,188-222,234-262,300-327,337-372` | **独立·既有·已修**：明文未知总长 206 与分块错位原可写成品；现统一校验区间及实长 | `bytes 0-99/*` 后正常 EOF；请求第二块却返回等长第一块 | 证明 | 以异常响应验证失败不提交，合法整包 200 和严格 206 仍可用 |
| R05 | P2 | `lib/screens/player_screen.dart:1767-1787,2516-2524` | 错误时回拖清遮罩不恢复额度，随后前进也不再进入清错分支；反向地，向前 seek 一次可补额度 | 失败时 30s→10s→11s，或直接跳到 40s | 证明 | 明确“同集累计”还是“连续失败”策略；需要自动补额时以独立的自然播放进展判定 |
| R06 | P2 | `lib/screens/player_screen.dart:1487-1493,1956-1961,2175-2184,2493-2515,4666-4674` | **独立·既有**：普通开流错误恢复用初始进度和播停意图；提升用实时进度但仍传 true | 已播一段后报错，或用户已手动暂停 | 证明 | 已起播取实时进度并独立追踪用户播停意图；区分手动暂停和因错误停止 |
| R07 | P2 | `lib/screens/player_screen.dart:2017-2029,2287,3521-3550,5549-5566` | **独立**：旧请求回包受保护，但旧弹幕列表在新集开流成功之前仍可参与绘制 | A 已有弹幕，换 B 时慢解析、失败或新流已 open 尚未 play | 推断 | 为已显示 cues 也绑定剧集键；切目标即隐藏，保留同集在途合并 |
| R08 | P2 | `lib/screens/player_screen.dart:1737-1748,5067-5080,5771-5778,6764-6797` | 主栏换实例有 key；同实例换流仍依赖 duration 和 position 事件先后，小窗另有独立 StreamBuilder | 新 position 先到，时长未清零/未刷新 | 待真机 | 测同路 A→B 不同时长、发过时长再提升、桌面小窗、拖动换流；必要时按媒体代次清快照 |
| R09 | P2 | `lib/screens/player_screen.dart:4416-4424,4699-4718,4729-4736,6503-6517` | 旧路静音不等待，停销毁延后；Android 预载守卫也覆盖电视/平板 | 手动切集时旧路仍响、平台静音迟到或失败 | 待真机 | 录双路音频交接、Surface、锁屏/投屏；低端手机与 Android TV 分开验 |
| R10 | P2 | `lib/providers/data_providers.dart:290-306,332-346`；`lib/screens/watch_feed_screen.dart:724-739,1080-1096,1114-1131` | **独立**：代次只保护旧续体；新代同 cursor 仍能取得旧代的成功缓存或在途 Future | 换批后服务端复用游标且它依赖批次 | 推断 | 先确认游标契约；若依赖批次，首屏共享、分页键加批次标识，测同 cursor 交错 |
| R11 | P2 | `lib/screens/home_screen.dart:67-69,130-132`；`lib/providers/data_providers.dart:335-346`；`lib/screens/watch_feed_screen.dart:736-739` | **独立**：非首页 fallback 已不额外保活，但首页 Tab 正监听同翻页键时仍可复用失败页 | 首页“推荐”翻到 c 降级，切刷剧恰请求 c；或固定首屏降级 | 推断 | 区分监听与保活；提供显式重试，或仅作废已知失败的对应键 |
| R12 | P2 | `lib/screens/watch_feed_screen.dart:898-944,1114-1153` | **独立**：重置和 post-frame 回零间可收到旧页回调；只用列表身份判变化，部分访问无下标保护 | 长列表拖动途中刷新成短列表，或复用同 List 仅改变游标 | 推断 | 回调入口校验范围/代次；回零前复核代次和拖动；覆盖非整数页偏移 |
| R13 | P2 | `lib/screens/watch_feed_screen.dart:274-291,918-938,1207-1209`；`lib/widgets/watch_feed_page.dart:190` | 节点按距离销毁而非按挂载关系；非 active 也先请求焦点，下一帧会再请求 | 快速甩页后立刻切 Tab、遥控导航或页面仍被保活 | 待真机 | 请求前复核 active、当前路由与页；节点由子页持有或确认 detach 后回收，开断言压测 |
| R14 | P2 | `lib/screens/watch_feed_screen.dart:644-664,739-758,940-944` | **独立**：只有重复且同 cursor 才判尾；无新增但游标推进后没有立即继续取页 | 已到最后一条，下一页全重复或只有一条首屏且预取失败 | 推断 | 有限次数跳过无新增页，检测游标环；末页保留可点击重试 |
| R15 | P2 | `lib/screens/rank_screen.dart:43-66,86-105,145-162`；`lib/providers/data_providers.dart:158-162` | **独立**：一级错榜可重取，二级同键直接返回；不保活不等于当前 watch 已消失 | 请求同分类的 B 榜，服务端回落 A，再点仍可见的 B | 证明 | 对照实际 boardId，非 loading 且错榜时显式重取 |
| R16 | P2 | `lib/providers/data_providers.dart:253-265`；`lib/screens/drama_detail_screen.dart:119-154` | 空分集是成功值，当前页再点可能仍空；失败分支先用 ref 再查 mounted | 空列表临时恢复，或等待期间退页后抛错 | 推断 | 区分未开播和临时空；明确重试入口，先检查 context.mounted 再 invalidate |
| R17 | P2 | `lib/data/repository/sdk_repositories.dart:136-155,166-185,250-253,275-280,296-297` | **独立**：同一页预览已知的季数能在最终页退到 0 | 成功表满 256，A 最老且在预览；探测同页新 B 挤掉 A | 证明 | 本页保留已知值，仅把本次确认的季数补进去；补满表测试 |
| R18 | P3 | `lib/data/repository/sdk_repositories.dart:136-143,167-185`；`lib/data/repository/repositories.dart:93-103` | `final List` 不是不可变列表，新预览回调可改内部列表，最终按原索引复用 | 将来消费者在 onPreview 后排序、删项；现有 UI 无此操作 | 推断 | 暴露不可变列表或保留独立内部快照 |
| R19 | P2 | `lib/screens/search_screen.dart:193-234,775-815` | **独立·既有**：分页只比词；旧请求的失败和 finally 只看 mounted | A→B→A 或切模式，旧翻页最后结束 | 推断 | 为翻页加会话号；成功、错误提示及清 loading 均核对同一请求 |
| R20 | P3 | `lib/providers/data_providers.dart:104-143,183-202`；`lib/data/repository/sdk_repositories.dart:191-201` | FIFO 只限制成功保活，不限制未完成的不同词及合集探测 | SDK 慢且连续换词/切页面；未完成请求无完成时限 | 推断 | 观察并发在途、慢请求超时和离页回收，不将窗口容量宣传为总内存上限 |
| R21 | P3 | `lib/data/local/resolve_log_queue.dart:20-60`；`lib/data/repository/sdk_repositories.dart:1037-1057` | 丢弃计数不含失败批，挂起 append 使 idle 悬挂；普通级异常可被淘汰 | 临时目录满、异常或慢盘持续积压 | 证明 | 统计写失败与容量丢弃分开，限制文件大小，诊断等待设期限，不阻塞播放 |
| R22 | P2 | `lib/providers/download_providers.dart:144-155,181-224,259-265`；`lib/services/download/download_task.dart:260-280,305-315` | 占槽到 finally 正确，但取址/文件系统久不返回或两路响应体停顿时不前进 | 两个任务均停在无法被当前 cancel 终止的等待，或无人取消 | 推断 | 分阶段设超时/取消信号；未确认写端结束前不得释放同 ID 写锁 |
| R23 | P2 | `lib/services/download/download_store.dart:53-56,139-168,202-231`；`lib/providers/download_providers.dart:205-227` | **独立·既有**：写 meta 与删除最后一集未共享目录生命周期；可能有成品却无索引 | 新集已写 meta 尚未建 part，另一操作见目录无片后删除 | 推断 | 同目录下原子登记在途写者、创建预留文件；删除前在同一锁内复查 |
| R24 | P3 | `lib/screens/drama_detail_screen.dart:838-864`；`lib/providers/download_providers.dart:115-142` | 批量提示用选中可播项数，忽略队列实际拒绝数 | 已在队列、取消收尾中或重复 ID 再批选 | 证明 | enqueueAll 返回 accepted 数，据实提示 |
| R25 | P3 | `lib/providers/download_providers.dart:225-250`；`lib/services/download/download_task.dart:97-125,195-216` | 已知总长可在提交前到 1；最后一次通知不保证渲染；部分异常保留 part | flush/rename 失败，取消与 rename 并发或写端关闭异常 | 证明 | 区分传输与提交；明确晚取消语义，测试磁盘满与残留清理 |
| R26 | P3 | `lib/screens/downloads_screen.dart:135-164` | **独立**：多根删除部分成功后遇错提前返回，跳过索引刷新 | 首根成功，后续根占用或权限不足 | 证明 | 尝试过删除即在 finally 刷新，同时提示部分失败 |
| R27 | P2 | `lib/widgets/danmaku_layer.dart:231-237,265-308`；`test/danmaku_layer_test.dart:218-256` | **独立·既有·已修**：原纠偏完成会丢掉补间时间；现保留纠偏起点 | 非零微漂移完整跑完 300ms 纠偏窗口 | 证明 | CI 跑新增下一帧连续性测试，补倍速、重复纠偏和暂停恢复 |
| R28 | P3 | `lib/widgets/danmaku_layer.dart:181-203,396-411`；`lib/widgets/danmaku_layer_painter.dart:44-76` | 仅换 position 仍沿用旧 tick；固定轨道交界双画、滚动短后长可能追尾 | 活跃时只换时钟源；相差恰好 travel；后条更宽更快 | 证明 | 换源同时重置基线；固定轨道统一半开区间，滚动还要检查出口间距 |
| R29 | P3 | `lib/screens/app_shell.dart:115-128,212-280,305-356`；`lib/widgets/app_bottom_nav.dart:40-74` | 已在宽窗榜单/最近更新时缩窄，页仍在，但底栏无对应项 | 桌面/折叠屏跨 720 断点再按遥控返回 | 待真机 | 验证焦点可达和返回策略；热重载切结构后冷启复测，不判定为线上白屏 |
| R30 | P3 | `lib/data/local/watch_store.dart:334-359,439-462,474-490`；`lib/providers/sync_providers.dart:171-210` | v1 拼接无错；完整字符串写入与多键同步仍非事务，错误/退页未由快路径解决 | 连续强制写、同步覆盖、插件写失败或销毁容器 | 待真机 | 交错写后冷读核对历史、墓碑、通知及 ref 生命周期；不以单次 setString 推断事务性 |

完整复现链、基线归因、最小处理与验证顺序见 [核心复审](core-audit.md)。
