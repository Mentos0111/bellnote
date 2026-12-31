# 鸿蒙纯逻辑 `.ets` 实跑核对（`run_ets_checks.ps1`）

## 它替你干什么

鸿蒙端没有可直接执行的 ArkTS 单测目录；以前只有 Python 镜像（把规则再抄一遍）和 hvigor 编译。这个命令把 2027-01-01 独立审查员临时用过的手法固化下来：**把仓库真实 `.ets` 复制到临时目录、只改 import 路径、用 Node 24 的类型剥离直接执行真实函数，并逐条断言**。

它只能证明“这些纯函数在 Node/JS 语义下的行为与用例一致”：**不是 ArkTS 单测、不编译 ArkTS、不跑界面、不读系统日历/偏好、不上真机**。接受它，是因为它比镜像多一层“跑的是真实源码”的证据；它替代不了真机验收。

## 用法（一条命令）

在仓库根目录（或任意目录用完整路径）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File harmony\scripts\run_ets_checks.ps1
```

可选参数：

- `-NodePath <node.exe>`：指定 Node 24+。默认按顺序找：`D:\deepseek-harness\_tmp\ohos-sign\clt26full\command-line-tools\tool\node\node.exe`（2027-01-01 核对的 v24.14.1）→ 环境变量 `BN_NODE` → PATH 上的 `node`。只接受 v24 及以上（类型剥离从 v24 起默认开启）。
- `-RepoRoot <path>`：指定仓库根目录；默认按脚本位置向上推两级，不依赖当前目录。
- `-KeepTemp`：保留本次临时目录供排查，用完自己删。

**退出码**：`0` = 全部模块都执行且全部 PASS；`1` = 有断言失败 / 模块跑不动 / 临时目录清理失败；`2` = 找不到 Node 24+ 或内部执行器缺失。

## 覆盖哪些模块（2027-01-01 共 330 条）

| 模块（仓库真实源文件） | 条数 | 覆盖内容 |
|---|---|---|
| `harmony/entry/src/main/ets/parser/QuickParse.ets` | 29 | 与镜像 `quickparse_crossday_logic_check.py` 同用例的 29 条解析（跨天 4 条 + 旧回归 25 条），每条用例算 1 个 PASS。多行用例（镜像的 `parseFirstLine`）鸿蒙没有该函数，由执行器按镜像同规则拆行后逐行调用真实 `quickParse`。镜像第 30 条提示词用例在 `TodoAiExtractor.ets`，不在本命令范围。 |
| `harmony/entry/src/main/ets/data/HomeEvents.ets` | 47 | `mergeHome`（并集 / 按 id 去重 / managed 优先 / 按 startMillis 升序）、`mergeManaged`（own 优先、非正与非数字 eventId 跳过、loaded 缺项只跳过、升序）、`fromEventInfo`（floor 分钟、至少 1 分钟：90 秒 / 0 / 负时长、保留 repeat/allDay）、`timeText`（全天 / HH:mm）、`durationText`（N 天 / N 分、重复后缀）、`allDayDays` 边界（0 / 5 / 1440 / 1441 / 2880 / 负值）、纳入后首页出现且 managed 优先。 |
| `harmony/entry/src/main/ets/model/ReconcileSettings.ets` | 54 | 导出常量与默认值（三个偏好键、默认 30、下限 15、后台下限 20、预设列表）、`normalizeReconcileInterval`（30 / 15 / 14 / 0 / -5 / 1440 / 30.9 / 20 / NaN / Infinity / 非数字 / bool）、`reconcileIntervalOptions`（预设原样、补入 20 / 17 / 2880、去重升序）、`reconcileIntervalLabel`（15～2880、100、1500、2160）、`reconcileWorkMinutes` 与 `reconcileWorkCycleMs`（全部预设及 15 / 14 / 20，实际后台周期 ≥20 分钟）。 |
| `harmony/entry/src/main/ets/model/ReconcileNotifyModel.ets` | 28 | 通知 ID、标题、正文拼装（首行「清单 N 条 · 日历 M 条」、前 5 条〔缺/改/多/删〕与全角空格、恰 5 条不加剩余行、6 / 10 条的剩余行且只列前 5、末行「点这里去补齐或清理」）、`shouldRunScheduledReconcile` 4 种组合、`shouldNotifyReconcile` 6 种（开关 / 权限 / 本轮成功 / 差异数 >0）。 |
| `harmony/entry/src/main/ets/sync/SyncModels.ets` | 14 | 校验放开 `bellnote+allDay`（仍禁日历专属字段）、bellnote 全天墓碑保留 allDay、`forLedger` 带 allDay、全天日期口径；用空常量桩顶替 `@kit.*`，不跑加解密。 |
| `harmony/entry/src/main/ets/sync/SpaceDoc.ets` | 14 | 能力位 `allDaySync` 编解码往返、旧文档缺第 7 列按旧版 false、旧版在场时暂缓发送 bellnote+allDay（定时版本照发）、旧版发布者自报缺列降级、`touchLocal` 自报；附鸿蒙主链路源码接线核对。 |
| `harmony/entry/src/main/ets/sync/SyncCodec.ets` | 14 | bellnote+allDay 快照编 v2 并往返保留 allDay、定点 bellnote 仍编 v1、过滤后旧版解码不会遇 bad-kind；附 `SyncMath`/`SpaceDoc`/`SyncModels` 真实源文件。 |
| `harmony/entry/src/main/ets/model/UiState.ets` | 11 | 真实 `UiState` 实例：`editAllDay` 是布尔字段且默认 false、既有默认界面状态不回归、`editAllDay=true` 写入后复制到新实例仍为 true；`editOriginalDurationText` 默认空且写入后随重建保留；再从 `Index.ets` 真实源码静态抽取 `stashUi`/`restoreUi` 的赋值对驱动真实 `UiState`（编辑已有全天事件 stash→restore 后仍为 true、原始时长文本仍为 2880，修复前此条红）；核对 `openEditExisting` 取 `item.allDay`、`openEditNew` 复位 false、保存路径两处传 `this.editAllDay`、返回/保存后/删除后清 false。**ArkUI 页面不执行，接线是源码静态抽取**。 |
| `harmony/entry/src/main/ets/data/PendingReplaceModel.ets` | 25 | 真实纯逻辑：`parsePendingRaw` 三态（`[]`/空串/缺省 → 成功空列表；合法数组保留原记录；坏 JSON、`{}`、`null`、数字等 → `ok=false` 不当空）、`pendingReconcileList`（读失败 → null 放弃本轮）、`filterPendingList`/`appendPendingList` 不改入参、`commitPendingRemoval`/`commitPendingAppend` 读失败**不调用 save**且返回 false、save 失败不吞。再从 `CalendarStore.ets` 真实源码静态断言接线：`loadPending` 改用三态、`reconcilePending` 守卫在删事件/写盘之前、`removePending`/`updateCalendarTodo` 走带守卫的写回且失败返回 `CAL_WRITE_UNVERIFIED`、3 个调用点都在、错误日志不含 title/note。**`CalendarStore` 依赖 `@kit.*` 不 import 执行，接线是静态断言**。 |
| `harmony/entry/src/main/ets/model/TodoModel.ets` | 16 | 真实纯逻辑：`resolveEditDuration` 编辑已有且输入文本与原始时长文本一致（未改）→ 保留原时长（多日全天 2880/4320、普通定时 30/1440、原值低于 5 也保留）；明确改过或新建 → 仍夹在 5..1440、非数字回落 60；全天整天口径 `allDayWholeDays`/`allDayWholeDayMinutes`（2 天=2880、3 天=4320）。再从 `Index.ets` 真实源码静态断言接线：`openEditExisting` 记录 `item.durationMinutes` 文本、`openEditNew` 清空、`saveEditInner` 调用 `resolveEditDuration` 且不再硬夹、返回/保存后/删除后清空、`stashUi`/`restoreUi` 带上字段。**ArkUI 页面不执行，接线是源码静态抽取**。 |
| `harmony/entry/src/main/ets/model/NtfyMergeModel.ets` | 10 | 真实纯逻辑：`ntfyUpdateRepeat` 命中已有待办时沿用已有重复（每周/每月/每年/不重复、空值回落「不重复」）；`ntfyContentSame` 按实际要写入的标题/开始时间/时长/备注/重复值比较（重复项同内容跳过、改备注/时长/开始时间才更新、已有不重复同内容跳过）。再从 `NtfyReceive.ets` 真实源码静态断言接线：更新 item 用 `ntfyUpdateRepeat(existing.repeat)`、新建分支仍写「不重复」、`same` 调 `ntfyContentSame` 且不再要求已有项是「不重复」。**NtfyReceive 服务不执行，接线是源码静态断言**。 |
| `harmony/entry/src/main/ets/data/TodoLedger.ets` | 39 | 真实执行 `loadLedger`/`saveLedger`/`recordLedgerNew`/`ledgerAfterUpdate`（`@kit.ArkData` 偏好换成可替换假实现）：旧账本缺 `allDay` → 未知（`allDayKnown=false`）不再当权威 false、明确 false/true 保持已知、坏类型（字符串/数字/null）仍整份失败、坏 JSON/非数组/读失败 → null、未知行写盘不落 `allDay`（保持旧格式）且明确 false 行显式写 false。真实执行 `ReconcileModel.ets` 的 `describeChange`/`compare`/`backfillAllDayFromCalendar`/`repairAllDayForCalendar`：allDay 参与差异、按 eventId 回填（不按标题猜）、事件缺失/读失败不改写保持未知、全天只升不降（不用旧 false 覆盖日历 true）、修复后账本一致。`ReconcileEngine.ets` 的回填位置（后台只读不落盘、前台保存失败返回 ledger）、`applyMissing`/`applyChanged` 未知 allDay 保守跳过、`applyExtra` 不按 allDay 分支，以及 `CalendarStore.ets` 读取 keys 含 `isAllDay`、更新全天只升不降，均为**源码静态断言，不执行 ArkTS/系统日历**。 |
| `harmony/entry/src/main/ets/data/TodoPendingModel.ets` | 7 | 真实执行 `isTodoItemLike`：pending item 的 `allDay` 缺省（旧记录）兼容、true/false 通过、字符串/数字/null/对象/数组拒绝，其它必填字段坏类型仍拒绝；`TodoOps.ets` 整份 pending 校验失败 `return null`、三态读取不变的接线是**源码静态断言**。 |
| `harmony/entry/src/main/ets/data/TargetCalendarModel.ets` | 15 | 真实执行 `parseTargetCalendarPref`：旧值 `-1` 判非法（fail-closed）、`0`/字符串 `"0"` 为未设置、正数保留、其它负数/小数/NaN/布尔/null/undefined/空串拒绝。`CalendarStore.ets` 走纯解析/读失败 fail-closed/缺省 0/写正数路径，以及 4d 体检 `HealthInspector.ets` 按真实目标偏好与可访问日历列表判定（偏好失败 UNKNOWN、列表失败 UNKNOWN、目标丢失 WARN 提示重选、仅真实目标在场才 OK、文案取真实日历名）和 `OnboardingPage.ets` 展示真实选中日历名/读失败/目标丢失如实提示，均为**源码静态断言，不执行 ArkUI/系统日历**。 |
| `harmony/entry/src/main/ets/sync/GuardModel.ets` | 7 | 真实执行 `guardTodoContent`（重建 `TodoContent`）：`allDay=true/false` 复制、旧记录缺字段按 false、坏值（字符串/数字/null）按 false 不抛、其它字段照旧、kind 仍 bellnote；`SyncGuard.ets` 改用纯重建函数、仍只由 `ledger.conflicts()` 得出拦截 id、没有新增落账路径，为**源码静态断言**。 |

合计 **330 条**；各模块条数以命令实际输出为准，用例增删时同步更新本节。

## 怎么保证跑的是仓库真实 `.ets`

- 每次运行都打印读到的源文件相对路径、`sha256` 前 16 位、行数、导入改写处数；源文件不存在直接失败。
- 临时副本只改 import 路径（去掉 `.ets` 扩展名并指向临时目录里的 `.ts`）：`QuickParse.ets`、`HomeEvents.ets`、`ReconcileNotifyModel.ets`、`TodoPendingModel.ets`（`TodoModel`）、`GuardModel.ets`（`SyncModels`）各 1 处；`TodoModel.ets`、`NtfyMergeModel.ets`、`TargetCalendarModel.ets` 原样复制 0 处；`ReconcileModel.ets` 2 处（`Theme` 换成空常量桩、`TodoModel` 指向临时副本）；`UiState.ets`、`PendingReplaceModel.ets` 无 import、原样复制 0 处；`SyncModels.ets` 的 `@kit.*` 换成常量桩。改写次数不符合预期（比如源码头变了）会直接报「import 改写失败」，不会静默跑旧路径。
- `ReconcileModel.ets` 只在 `diffInk` / `diffColor` 里用 `T`，本命令不调用那两个函数，所以 `Theme` 用空对象常量桩；通知正文用到的 `diffBadge` 是真实 `ReconcileModel.ets` 里的函数。
- 断言全部在 `ets_checks.mjs` 里；临时副本里没有任何用例。

## 不覆盖什么（如实列）

- **不是 ArkTS 单测**：不经过 ArkTS 编译器、不验类型、不验 ArkUI / 资源 / 系统 API。
- 不覆盖任何页面 / 服务 / 存储 / 权限 / 通知发送 / WorkScheduler 调度 / 跨进程锁逻辑；`PendingReplaceModel.ets` 只真跑纯判定，`CalendarStore.ets` 的偏好读写与 pending/目标日历接线是源码静态断言，不执行 ArkTS；`NtfyMergeModel.ets` 只真跑重复保留/same 纯判定，`NtfyReceive.ets` 的接线是源码静态断言。`TodoPendingModel.ets` 只真跑 pending item 校验；`TodoOps.ets` 整份拒绝接线、`HealthInspector.ets` 体检判定、`OnboardingPage.ets` 引导展示均为源码静态断言，不执行 ArkUI/系统日历。`GuardModel.ets` 只真跑 `versions_json` 内容重建；`SyncGuard.ets` 的偏好读取/`SyncLedger.conflicts()` 接线是源码静态断言，不执行同步落账/真机。
- `UiState.ets` 模块只真实执行纯类 `UiState`；`Index.ets` 的 `stashUi`/`restoreUi` 接线是对真实源码的字符串/正则抽取，不执行 ArkUI 页面，**不等于真机旋转已验证**。
- 不覆盖 `ReconcileModel` / `TodoLedger` 的其他非目标函数（如 `applyTodoToEntry` 的 pending 收尾边界）；不覆盖 `HomeEvents` 之外的 `TodoModel` 分组 / 格式化；不覆盖 Python 镜像里 B1 / B2 的调度与锁用例（它们镜像的不是这四个文件里的函数）；不覆盖 `TodoAiExtractor` 提示词。
- 不覆盖真机（本次无设备，`hdc` 为空）。
- 日期期望按执行机器的本地时间构造，与镜像一致（目标环境为中国时区、无夏令时）。
- 不联网、不装依赖、不读日历 / 偏好；只读仓库 `.ets`、只写 `_tmp\` 临时目录。

## 临时目录怎么处理

- 每次在仓库 `_tmp\ets_checks_<进程号>_<时间戳>\` 下建临时目录，结束时 Node 在 `finally` 里删除；`run_ets_checks.ps1` 再核对 `_tmp` 下 `ets_checks_*` 本次残留为 0 个（不为 0 会尝试清理并把退出码置 1）。
- 不碰 `_tmp` 下其他目录；若 `_tmp` 原本不存在且运行后为空，会顺手删掉 `_tmp`。
- 想保留排查加 `-KeepTemp`，脚本会打印保留的目录路径，用完手动删。
- `run_ets_checks.ps1` 保存为 **UTF-8 with BOM**（Windows PowerShell 5.1 不认无 BOM 的 UTF-8 中文）；`ets_checks.mjs` 是 UTF-8。

## 失败时怎么看

- `FAIL [模块] 用例名 | ...`：断言失败，会给出 `actual=` / `expected=`（字符串带引号，对象用 inspect）。
- `跑不动：导入失败：...`：临时副本 import 失败（源码 import 变了、Node 版本太低、写法不是可擦除类型等）；`依赖 X 导入失败` 是连带失败。跑不动的模块**不计 PASS**，退出码 1。
- `import 改写失败：... 出现 N 次（期望 1 次）`：源码头变了，去 `ets_checks.mjs` 的 `MODULES` / `sources` 更新对应 `from` 字符串。
- `源文件不存在：...`：`-RepoRoot` 指错了或文件被删。
- 退出码 2：看 `跳过 ...（版本 ... 不是 Node 24+）`；找不到 Node 时用 `-NodePath` 或 `BN_NODE` 指定。

## 红 → 绿自检（不改仓库源码）

把执行器复制一份到 `_tmp`，只把副本里 QuickParse 的一条期望值改坏，再临时目录里跑；坏值只存在于那份临时副本，跑完删掉。以下 PowerShell 可直接粘贴（在仓库根目录）：

```powershell
$repo = (Get-Location).Path
$node = 'D:\deepseek-harness\_tmp\ohos-sign\clt26full\command-line-tools\tool\node\node.exe'
$demo = Join-Path $repo '_tmp\ets_red_demo'
New-Item -ItemType Directory -Force -Path $demo | Out-Null
$text = Get-Content -Raw -Encoding UTF8 harmony\scripts\ets_checks.mjs
Set-Content -Encoding UTF8 (Join-Path $demo 'ets_checks.mjs') $text.Replace("'去图书馆'", "'故意改坏'")
& $node (Join-Path $demo 'ets_checks.mjs') --repo $repo --tmp-root (Join-Path $repo '_tmp')
$LASTEXITCODE   # 预期 1
Remove-Item -Recurse -Force $demo

powershell -NoProfile -ExecutionPolicy Bypass -File harmony\scripts\run_ets_checks.ps1
$LASTEXITCODE   # 预期 0
```

预期红：`[QuickParse.ets] FAIL 28/29`、`FAIL [QuickParse.ets] 跨天区间 周四晚八点到周五早四点 | ... actual="去图书馆" expected="故意改坏"`、`合计 PASS 251/252`、退出码 1；然后正常命令退出码 0、`合计 PASS 252/252`。

## 维护约定

- 新增 / 调整用例只改 `ets_checks.mjs`，对照镜像脚本抄用例；**不改镜像脚本**（卡要求用例与镜像一致，镜像仍留作静态对照）。
- 每次运行会打印各模块 PASS 数 / 总数与合计；条数变化时同步更新本 README。
- 任何地方都不要把本命令的结果写成 ArkTS 单测或真机验证。
