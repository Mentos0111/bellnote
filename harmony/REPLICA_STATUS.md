# 鸿蒙原生版 · 1:1 复刻 Android 3.21.9 · 对照表与现状（2026-12-17）

> **先说实话**：目前只是「首页/抽屉/编辑页/快速记一条的代码按 Android 3.21.9 原版布局、文案、尺寸、颜色写了一版并在本机 hvigor 编译通过」；
> **没有重装到平板、没有真机截图、没有和原版并排对照，所以现在不能写 1:1 已通过，更不是全量完成。**
> 之前的简化版（勾选完成等）已撤下，代码里不再有那些自创控件；启动占位页和「鸿蒙原生版启动中」文案已从工程删除。平板上的骨架包已由总管卸载（本次没有向平板安装任何新包）。

## 一、从 Android 3.21.9 抄下来的基准（逐项）

### 1) 首页 —— `activity_main.xml` + `MainActivity.kt` + `item_header.xml` + `item_todo.xml` + `TodoAdapter.kt`
| Android 原版 | 原版尺寸/内容 | Harmony 当前实现（`entry/src/main/ets/pages/Index.ets`） | 状态 |
|---|---|---|---|
| 根 LinearLayout | paddingLeft/Right 20dp，windowBg `#F7F7F6` | `homeBody()` 左右 20vp、`WINDOW_BG #F7F7F6` | 代码对齐，未真机对照 |
| 顶栏 FrameLayout 52dp：`btnMenu` 36dp（ic_menu，padding 7，marginStart -8，tint textSecondary #6D7375）；右侧 `brandPill`：`tvBrandName` "Bellnote" 15sp bold textPrimary `#15181A` + `tvVersionTop` "v3.21.9" 10sp textSecondary 6dp；`brandHalo/brandGlyph` 默认 gone | 见左 | `topBar()` + `ic_menu.svg`（从原矢量转）；`Text('Bellnote')` 15 bold + `Text('v3.21.9')` 10 + 6 | 代码对齐 |
| 快速一行 marginTop 10dp：`etQuick` weight1 高44dp、`bg_input_hero`（surface 白 + 1dp primary `#1F2321` 描边、圆角100、padding LR 16）、hint "记一条待办…"，15sp；`btnQuickGo` 42dp圆、marginStart 10、bg `#0E1110`、白 ic_send；`btnShotIcon` 46dp圆、marginStart 8、bg `#F1F5F4` 1dp `#E6EDEB` 描边、ic_screenshot | 见左 | `quickRow()`：TextInput h44/border1 PRIMARY/radius22/padding LR16/font15/placeholder "记一条待办…"/enterKey Go；发送圆 42 bg PRIMARY_DARK + ic_send（白）；截图圆 46 bg ICON_BG + 描边 + ic_screenshot；截图入口点击提示「该功能暂未适配」 | 代码对齐；快速解析已移植（未真机验） |
| 两颗状态灯 marginTop 8dp：`healthChip`（dot_warn `#E8A33C` + "N 项可优化"/"状态正常" + 右箭头，11sp textSecondary，1dp cardStroke、圆角100、padding L9 T/B4 R7，8dp 圆点）；`statusChip` marginStart 7（dot_idle `#9AA5A0` + "推送未开"/"同步正常" 等，7dp 圆点） | 见左 | `chipsRow()` 里 `healthChip()`（"1 项可优化"，warn 点 8dp）与 `statusChip()`（"推送未开"，muted 点 7dp）；原版这俩进 HealthActivity / 同步状态，本版点击提示「该功能暂未适配」 | 外观代码对齐；底层状态未接（缺口） |
| `emptyView`：文字 "暂无待办\n收到推送或手动添加后会出现在这里"，14sp secondary，居中，行距 4dp | 见左 | `homeList()` 空状态同文案/14/行高22/居中 | 代码对齐 |
| 列表：`item_header.xml` 头部 — padding L4 T8 R4 B3；`headerText` 11sp textSecondary，letterSpacing 0.08（=0.88），收起文字 "标签 · 条数"，展开只有标签；`headerArrow` 14dp ic_chevron_right，收起 0°/展开 90°；「今天」头部有 3dp 进度条（track divider `#EDF2F0`，fill primary，宽占比=今天已结束条数/今天总条数）；默认只收起「已过期」，点过按用户偏好存；点整行切换收展 | 见左 | `rows()` 按 `dayLabel` 分组 + `isGroupCollapsed`（已过期默认收起，其余展开）；`groupHeader(row)` 文案/字号/字距/箭头旋转/今天进度条；`toggleGroup` 存 collapsed/expanded（Preferences） | 代码对齐 |
| `item_todo.xml` 卡片：marginBottom 10dp，bg_card（白、圆角15、1dp cardStroke `#E6EDEB`）、elevation 7；整卡铺 primary 14% 透明进度层（scaleX=待办自身进度：未开始0/进行中(now-start)/总长/结束1）；内 padding L/R15 T/B13：左列宽66dp（itemTime 16sp bold primary `#1F2321` letterSpacing .02；itemDuration 11sp secondary —— 文案 `${duration} 分` + 非不重复时 ` · 每天/每周/…`；itemProgressLabel 10sp secondary：进行中「进行中 · 还剩 …」、剩余≤2h「还有 …」，已结束默认 wash 不显示）；1dp divider margin L2 R14；右侧 itemTitle 15sp bold textPrimary `#15181A` 单行省略、itemNote 12sp secondary 最多2行 marginTop3；**点击进编辑、长按确认删除**；无“完成/勾选”控件 | 见左 | `todoCard(it)`：Stack 底层 `Row().width(progressPercent)` 用 `#241F2321`（14% 黑≈primary 14%透明）；左列66 + 时间16 bold/时长11/进度10；1dp DIVIDER；标题15 bold 单行省略、备注12 最多2行；圆角15、描边、`shadow` 近似 elevation；单点 `openEditExisting`、长按 `LongPressGesture`→`confirmDelete`（原版确认弹窗：标题「删除待办」、内容「确定删除「…」？日历里的这条事件会被删除。」、按钮 取消/删除）；**无任何勾选/完成** | 代码对齐；阴影为近似，未量测 |
| 抽屉 `drawerPanel`：宽 286dp，背景 surface 白，padding 14/14/38/24；"Bellnote" 22sp bold + "截图 · 一句话 · 侧边栏" 12sp secondary letterSpacing .04；divider；`NavSection`「新建」/「管理」（11sp secondary letterSpacing .08，paddingLeft 14，上18下6）；`NavRow` 高50dp、下边2dp：icon 34dp 圆角11 bg `#F1F5F4` + 内 icon（tint secondary）+ label marginStart 14、15sp textPrimary；条目顺序：新建待办 / 记一条 / 语音说一条 / 拍照识别 ‖ 全部日程 / 对账 / 设置 ‖（divider）帮助与引导 | 见左 | `drawerPanel()` + `navRow(icon,label,key)`：宽286、背景 SURFACE、padding 14/14/38/24；标题22、副标题12、字距；两条分组标题；`ic_nav_*.svg` 由原矢量转（#6D7375）；顺序与文案完全按左；点击菜单打开/遮罩点击关闭；「新建待办」→编辑页新条，「记一条」→关闭并聚焦快速输入（FocusController），其余未做页面→提示「该功能暂未适配」 | 外观/顺序代码对齐；部分入口未接页面 |
| 顶栏菜单点击打开抽屉；抽屉条目点击后执行原动作 | 见左 | `drawerOpen` 状态 + 蒙层；`handleNav` | 代码对齐 |

### 2) 编辑页 —— `activity_edit.xml` + `EditActivity.kt`
| Android 原版 | Harmony 当前实现（`editBody()` 等） | 状态 |
|---|---|---|
| 主题 ActionBar：深色底（colorPrimary=bnPrimaryDark `#0E1110`），白返回箭头 + 标题「新建待办」/「编辑待办」 | `editTopBar()` 高56：同色底、白色「←」+ 标题（按是否编辑切换） | 代码对齐（系统状态栏颜色未单独设置） |
| ScrollView page padding L/R20 T8 B28；`etTitle` 无框大标题 22sp bold textPrimary，hint「标题」 textSecondary，paddingTop10 bottom12；下面 1dp divider `#EDF2F0` | TextInput 22 bold、placeholder「标题」、透明底、无框、下 1dp DIVIDER | 代码对齐 |
| `tvAiRetry`「✦ 让 AI 再认一次」默认 gone（设置开启才显示） | 不显示（原版默认态） | 对齐默认态；AI 未实现 |
| 时间卡 marginTop16、bg_card（白/圆角15/1dp `#E6EDEB`）、padding16；`FieldCaption`「时间」11sp secondary letterSpacing .08；`tvWhen` 20sp bold textPrimary marginTop6，格式 yyyy-MM-dd HH:mm；下方 16dp 两枚 `BtnTonal`：高44、白底 1dp cardStroke、圆角16、文字 primary 15 bold、间隔12：「选日期」「选时间」 | `caption('时间')` + `Text(fullTime(editStartMillis))` 20 bold + 两个 `tonalButton` 高44圆角16；`pickDate` / `pickTime` 用系统 DatePickerDialog / TimePickerDialog（`onDateAccept`/`onAccept`，24h），回调更新 `editStartMillis` | 代码对齐；选择器外观随系统（未真机验） |
| 时长+重复卡 marginTop12，padding L/R20 T/B16；左列 `FieldCaption`「时长（分钟）」+ `etDuration` 数字 18sp 默认 60、无框；中间 1dp divider marg L/R16；右列「重复」+ `Spinner`（`不重复/每天/每周/每月/每年`，默认 不重复） | Row：左 caption「时长（分钟）」+ TextInput number 18 默认 60 透明无框；中 1dp DIVIDER；右 caption「重复」+ ArkUI `Select` 五项（同一文案） | 代码对齐；Select 外观由 ArkUI 默认（未真机对照） |
| 备注卡 marginTop12、bg_card、padding16；caption「备注」；`etNote` 多行 15sp lineSpacing4 minLines4 hint「补充说明（可留空）」无框 | caption「备注」+ TextArea 15、placeholder「补充说明（可留空）」、高112、透明无框、top6 | 代码对齐（最小4行近似112vp） |
| `btnSave` `BtnPrimary` marginTop16 高44 圆角18 背景 primary `#1F2321` 白字 16sp bold「保存到日历」 | Button「保存到日历」高44 圆角18 背景 PRIMARY 白字16 bold marginTop16 | 代码对齐 |
| `btnDelete` `BtnDanger` marginTop10 高44 透明底 danger `#C94848` 15sp「删除这条待办」，仅编辑已有待办时显示；点击弹窗：「删除这条待办」/「日历里的这条事件和它的提醒会一起删除。」/取消/删除 | 条件显示 Button「删除这条待办」同尺寸颜色；`confirmDeleteEditing()` 同标题/内容/按钮 | 代码对齐 |
| 保存校验：标题 trim 空→toast「标题不能为空」；时长 `toIntOrNull ?: 60` 后 `coerceIn(5, 1440)`；备注 trim 空→null；重复按选中项；新条 toast「已写入日历，双提醒已设置」、编辑 toast「已更新」；回首页 | `saveEdit()` 同校验/toast；存本机 Preferences（无 Android 系统日历，仅本地账本语义） | 代码对齐；系统日历/双提醒未实现（数据只在本 App 内） |
| 日期/时间选择用系统选择器；编辑已有待办会先 load 日历事件再回填 | pickDate/pickTime 系统选择器；点列表条目回填 title/note/duration/repeat/start | 代码对齐 |
| 标题文字、字段顺序、字号、圆角、颜色逐项如上（取自 XML 的 dp/sp/颜色并非猜测；主题默认取 values/colors.xml + themes_palettes Ink 浅色） | 同左 | 待真机并排量测确认 |

### 3) 首页「记一条」快速解析 —— `parser/QuickParse.kt`
- Harmony 新增 `entry/src/main/ets/parser/QuickParse.ets`：移植了 QuickParse 的日期词（大后天/后天/明天/明日/明早/明晚/今天/今日/今晚/今早）、周几/下周、月日、中文数字归一化、时间点（上午/下午/晚上/凌晨/中午…，: / 点 / 时，半/分、到-至~范围）、相对「N 小时后」、时长「N 小时/分钟」（默认15，限制5..1440）、期限词裁剪、标题清理（列表符号/通知标签/废话词/40字上限）、「今天」写死留在今天、未写日期已过顺延明天、明年等规则。
- 入口行为对齐 `MainActivity.submitQuick`：空→toast「先写一句要记的事」；认出→toast「已认出：{title}　{yyyy-MM-dd HH:mm}」并打开编辑页带入；没认出→toast「没认出时间，自己点一下」并打开编辑页（标题取前40字、下一个整点、60分钟）。
- 状态：**移植完成、仅本机编译通过，未真机验证解析结果**（可能因 JS/ArkTS 正则差异有边角未对齐）。

### 4) 其它 Android 页面（本轮**未做**，不冒充完成）
- 设置 `activity_settings.xml`/`SettingsActivity.kt`：未做（抽屉入口保留，点击提示「该功能暂未适配」）。
- 全部日程 `activity_all_events.xml`/`AllEventsActivity.kt`：未做。对账 `activity_reconcile.xml`/`ReconcileActivity.kt`：未做。
- 同步页/同步范围/冲突页（`activity_sync.xml`、`SyncActivity.kt`、`activity_sync_conflict.xml`、`SyncConflictActivity.kt`）：未做。
- 运行体检 `activity_health.xml`/`HealthActivity.kt`、设置里的引导/关于/隐私/反馈/导入导出/配置码/云模型/本地模型/ntfy 页：未做。
- 引导页 OnboardingActivity、隐私政策同意页、首次截图引擎选择弹窗、开屏动效、版本更新检查、通知/权限/日历/系统日历/提醒、OCR/截图识别/AI/ntfy/同步网络：未做。原版能看见的这些入口/状态未逐屏实现；未自造替代页面。
- 首页两颗状态灯目前是原版未配置时的静态文案（「1 项可优化」/「推送未开」）；没有原版 HealthInspector / StatusLines 真实逻辑（缺口）。

## 二、明确禁止、已清除的自创 UI
- 「勾选完成」圆形勾选框 / 完成状态机：**已从代码删除**（本版 TodoItem 没有 done 字段，卡片无勾选控件；无删除「已完成」分组）。
- 「横/竖」切换方向按钮：**已删除**（按新卡只保留原版控件；宽屏用最大宽度居中留白，不改原版结构/文案）。
- 简化版自创「新建待办/编辑/删除/清空重填」表单、自创英文副标题、自创品牌大标题、自创卡片/配色：**已删除**；现在用原版 `activity_main.xml`/`activity_edit.xml` 的控件与文案。
- 占位启动页「鸿蒙原生版启动中」/任何「鸿蒙/原生版/平板版」用户可见字样：**已从工程删除**（源码 grep 0 处）；首页直接是复刻首屏。
- 校验命令（本地）：`grep -RInE '鸿蒙|原生版|平板版|启动中|勾选|Checkbox|checked' harmony/entry/src/main/ets` → 无匹配。

## 三、当前验证状态（2026-12-17 真机实测，必须诚实）
- **已装真机验证**：`hvigor assembleHap` BUILD SUCCESSFUL（`build_replica_final.log`）；Bellnote 独立 key `bellnoteDebug` + `debug.cer` + `debug.p7b` 签名 `verify-app success`；`hdc install -r` 成功；`aa start` 成功；`com.azure.bellnote` 在 MatePad 11.5（2456x1600 / 1600x2456，API26）运行。
- **竖屏首页**：`evidence/50_portrait_home_clean.jpeg`、`evidence/31_portrait_home.jpeg`。菜单 / Bellnote v3.21.9 / 圆角输入 + 发送圆 + 截图圆 / 两颗状态灯 / 今天分组 + 进度线 / 原版卡片（时间列 16:00 + "60 分" + "还有 N 分钟"、竖分隔、标题）。与 Android 3.21.9 模拟器截图 `.testlab/shots/android15-20261217-151542.png`（空态/收起旧组）按控件与文案逐项核对；**未做像素级并排图**，不算像素 1:1 通过。
- **编辑页**：`evidence/32_portrait_edit_draft.jpeg`（竖屏单屏）、`evidence/33_landscape_edit_draft.jpeg`（横屏右栏，标题草稿"模电实验（草稿）"、删除按钮出现）、`evidence/34_portrait_edit_after_rot2.jpeg`、`evidence/35_landscape_after_rot3.jpeg`。表单卡片、时间大字、选日期/选时间、时长/重复、备注、保存到日历、删除这条待办均按 XML 复刻；深色 ActionBar 顶栏与白箭头/标题已还原。
- **旋转**：页面内用**未提交的临时方向驱动**调系统 `window.setPreferredOrientation` 自动切换（不是 UI 控件）：从竖屏首页点条目 → 编辑页输入未保存草稿"（草稿）" → 13 秒/25 秒周期横竖切换共 3 次（1600x2456 ↔ 2456x1600），每次 dump 的标题文本均为"模电实验（草稿）"、编辑页/左右分栏状态保持、进程仍存活（pid 在）。最终已卸载临时驱动并重装**干净构建**（无 `__tmpOrientationHarness`、无窗口方向 API），在竖屏下截图 `evidence/50_portrait_home_clean.jpeg`、`51_portrait_drawer_clean.jpeg`。
- **交叉验证发现并已修的问题**：① 卡片曾因 `height('100%')` 撑满整屏，改为 `linearGradient` 进度铺色后恢复原版卡片高度（20:1 截图证据修复前已弃用、当前 31–35/50）；② 竖屏曾被误判为宽屏双栏（当初只按 width≥720vp），现 `isWide = widthVp>=720 && widthVp>heightVp`，竖屏是 Android 原版单屏；③ 横屏从「居中手机单列」改为左右分列：左=原版首页、右=原版编辑表单常驻，中间 1vp `#D2DBD7` 分界线，选中卡片 2vp PRIMARY 描边，点列表条目填充右栏，返回箭头把右栏重置为空白新建；④ 占位页已删、用户可见文案无「鸿蒙/原生版/平板版」。
- **快速记一条**：真机在竖屏输入「明天下午三点交实验报告」点发送 → 打开编辑页，标题「交实验报告」，时间 `2026-12-18 15:00`，时长 15（`evidence/42_portrait_quick_edit.jpeg`，TextInput dump 验证）；截图 `41_quick_parsed.jpeg` 为旧点错按钮前状态，已由 42 取代（保留作过程）。
- **新增/持久化**：通过编辑页输入「模电实验」保存 → 首页出现「今天」组 + 卡片（`31_portrait_home.jpeg` 等）；重装覆盖（install -r）后数据仍在；没有做「编辑已有待办保存」「删除确认/长按删除」「重启进程」的真机点按验证（编辑/删除按钮与弹窗代码已按原版实现，未实测，不计通过）。
- **已复刻项（按代码+真机外观）**：竖屏首页（空态/有 1 条示例数据）、抽屉（`evidence/51_portrait_drawer_clean.jpeg` 及之前 `20` 旧图已删）、编辑页（外观+新建保存+快速解析带入）、快速记一条、宽屏左右分栏、竖屏单屏、旋转草稿保持（临时方向驱动）。
- **仍是 0/大量未完成**：设置/全部日程/对账/同步/冲突/体检/关于/隐私/引导/导入导出/配置码/模型/ntfy 等页面未做；状态灯是原版静态默认文案；OCR/AI/ntfy/系统日历/提醒/同步/云更新未做；抽屉 6 个入口点击提示「该功能暂未适配」；未做与 Android 截图的像素并排量测；未对「编辑已有保存/删除/长按」真机验证。**不能称全量 1:1 完成，仅首页/抽屉/编辑/快速记/宽屏双栏达到可对照的首轮实现。**

## 四、下一步
1. 对照 `evidence/31`、`50`、`32`、`33` 与 Android 3.21.9 截图并排检查偏差（间距/字号/阴影/日期按钮圆角/Select 外观），做量测返工。
2. 真机补验：编辑已有待办保存、删除这条待办确认、长按卡片删除确认、空标题/无时间校验 toast、进程重启数据保留、横竖多轮旋转后滚动位置/选中项。
3. 然后依次做设置 → 全部日程 → 对账 → 同步/冲突页及其它原版页面与功能（不能接的保留原版入口/文案并提示或列缺口）；补对应截图与代码 commit。
