# 鸿蒙原生版 · 1:1 复刻 Android 3.22.0 · 对照表与现状（2026-12-17）

> **先说实话（2026-12-17 16:25 更新）**：首页/抽屉/编辑页/快速记一条以及本轮新增的**设置页首轮**已在 MatePad 11.5 真机运行并留截图。设置页的 8 组标题/顺序/控件/文案/默认全收起/展开收起/滚动/帮助弹窗/未适配 toast/返回，按 3.22.0 资源与真机截图为「**结构/文案已对照，细节未量测**」；全量 1:1 **仍未完成**，不能写 1:1 已通过。
> 之前的简化版（勾选完成等）已撤下，代码里不再有那些自创控件；启动占位页和「鸿蒙原生版启动中」文案已从工程删除。设置页仅做外观与安全本地交互，所有底层设置写入/能力均未接，不冒充已实现。

## 〇、3.22.0 基线差异（2026-12-17，按 `git diff v3.21.9..v3.22.0` 逐条核）
- **安卓 3.22.0 = 3.21.9 + 跨设备同步**（本地 `main` 早先已合入的 11 个 sync 提交）：新增同步页 `SyncActivity`（`activity_sync.xml` +217 行）、冲突页 `SyncConflictActivity`（`activity_sync_conflict.xml` +34 行）、`item_sync_version.xml`（+28 行）；`SettingsActivity.kt` +15 行（`btnOpenSync` 跳 SyncActivity、`renderSyncEntry()`、`bindSection(headSync…)`）；`activity_settings.xml` +43 行（「跨设备同步」组：`headSync/groupSync/arrowSync` + `tvSyncSummary` 摘要 + `btnOpenSync`「打开跨设备同步」）。
- `strings.xml` 在 3.22.0 相对 3.21.9 **无改动**；3.22.0 同步页里的文案都在 `SyncActivity.kt` 写死。
- **已同步到鸿蒙的**：首页 `v3.22.0`（`APP_VERSION_LABEL`）、设置页版本提示「当前版本 3.22.0」、`AppScope/app.json5` `versionName 3.22.0` / `versionCode 32200`；设置页「跨设备同步」8 组之外的摘要长文案/按钮外观上一轮已按 3.22 Kotlin `SyncEngine.summaryText` 默认值写。**未做**：同步页、冲突页、同步范围 UI、ntfy 加密网络同步、离线同步包；鸿蒙设置页的 `btnOpenSync` 现在只提示「该功能暂未适配」。
- **3.22.0 新增的同步能力（全部未做）**：新建/加入同步空间、配对码、范围二选一（仅 Bellnote / 系统日历全部待办）、ntfy 专用主题端到端加密互传、立即同步、冲突逐条选择、导出/导入 `.bnsync`、系统日历范围与只读副本「同步日程」。
- 3.22.0 其它用户可见变化：无（除上面同步相关）。

## 一、从 Android 3.22.0 抄下来的基准（逐项）

### 1) 首页 —— `activity_main.xml` + `MainActivity.kt` + `item_header.xml` + `item_todo.xml` + `TodoAdapter.kt`
| Android 原版 | 原版尺寸/内容 | Harmony 当前实现（`entry/src/main/ets/pages/Index.ets`） | 状态 |
|---|---|---|---|
| 根 LinearLayout | paddingLeft/Right 20dp，windowBg `#F7F7F6` | `homeBody()` 左右 20vp、`WINDOW_BG #F7F7F6` | 代码对齐，未真机对照 |
| 顶栏 FrameLayout 52dp：`btnMenu` 36dp（ic_menu，padding 7，marginStart -8，tint textSecondary #6D7375）；右侧 `brandPill`：`tvBrandName` "Bellnote" 15sp bold textPrimary `#15181A` + `tvVersionTop` "v3.22.0" 10sp textSecondary 6dp；`brandHalo/brandGlyph` 默认 gone | 见左 | `topBar()` + `ic_menu.svg`（从原矢量转）；`Text('Bellnote')` 15 bold + `Text('v3.22.0')` 10 + 6 | 代码对齐 |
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
- 设置 `activity_settings.xml`/`SettingsActivity.kt`：**本轮第一轮已做**（详见上方第 5 小节对照表与下方实测；8 组外观/文案/展开收起/滚动/返回/帮助弹窗已接，设置保存与所有底层能力未接）。
- 全部日程 `activity_all_events.xml`/`AllEventsActivity.kt`：未做。对账 `activity_reconcile.xml`/`ReconcileActivity.kt`：未做。
- 同步页/同步范围/冲突页（`activity_sync.xml`、`SyncActivity.kt`、`activity_sync_conflict.xml`、`SyncConflictActivity.kt`）：未做。
- 运行体检 `activity_health.xml`/`HealthActivity.kt`、设置里的引导/关于/隐私/反馈/导入导出/配置码/云模型/本地模型/ntfy 页：未做。
- 引导页 OnboardingActivity、隐私政策同意页、首次截图引擎选择弹窗、开屏动效、版本更新检查、通知/权限/日历/系统日历/提醒、OCR/截图识别/AI/ntfy/同步网络：未做。原版能看见的这些入口/状态未逐屏实现；未自造替代页面。
- 首页两颗状态灯目前是原版未配置时的静态文案（「1 项可优化」/「推送未开」）；没有原版 HealthInspector / StatusLines 真实逻辑（缺口）。

### 5) 设置页 —— `activity_settings.xml` + `SettingsActivity.kt`（3.22.0，本轮）
唯一蓝本：`app/src/main/res/layout/activity_settings.xml` 全 795 行、`SettingsActivity.kt`、`strings.xml` 被引用条目、`colors.xml`、`themes.xml` 的 Settings/Section/Hint/Form/Btn 样式、`bg_card*`/`bg_input`/`bg_button_tonal`/`bg_button_primary`/`bg_icon_circle`/`ic_chevron_right`/`ic_nav_check`/`ic_nav_help`。实现：`harmony/entry/src/main/ets/pages/SettingsPage.ets`（独立组件），`Index.ets` 只接抽屉/返回。**运行时基准优先于 XML 初值**：`SettingsActivity.onCreate → setupSections()` 把 8 组全部 `GONE`、箭头旋转 0（覆盖 XML 里 `groupEngine` 默认可见与 `arrowInput rotation=90` 的静态初值），每次打开都从全收起开始、不记展开态。默认勾选/选项值抄 `Prefs.kt` 首次安装默认值 + Kotlin 选中逻辑（只为还原原版默认外观；静态勾选不会随点按改变、不写盘）。

| 原版控件（id） | 原版 3.22.0 样式/文案/默认态 | 本轮 Harmony 实现与状态 |
|---|---|---|
| 根 `settingsScroll` | ScrollView，背景 `bnWindowBg #F7F7F6`；内 LinearLayout 左右 20dp、上 8dp、下 28dp，单列竖排 | `SettingsPage.build()`：topBar 56 高 `#0E1110` + Scroll + Column padding L/R20 T8 B28；竖/横屏都保持原版单列（不套首页分栏） |
| ActionBar | `Theme.NtfyCalendar` 深色底 `#0E1110`；白返回箭头、标题 `title_settings`「设置」20sp bold 白；返回 finish | 同规格 56 高顶栏、`←` + 「设置」20 bold 白；点箭头 `onBack` 回首页；系统返回键 `onIndex.onBackPress` 也回首页 |
| 8 个 `head*` 分组标题 | `SettingsGroupHead`：宽 match、minHeight 54dp、padding T12 B6、gravity center_vertical；`SectionLabel` 13sp bold `bnTextSecondary #6D7375`；箭头 20dp `ic_chevron_right` tint secondary、初始 rotation 0；标题 + 可选问号 + 箭头 | `groupHead(index,title,helpKind)`：minHeight 54、padding T12 B6、13 bold `#6D7375`；箭头 20×20 `ic_chevron_right`，展开 `rotate 90°`，`.animation({duration:150,curve:Decelerate})`；标题区/箭头区整块可点，问号单独只开说明 |
| 顺序 1 | 「识别方式」；无问号；默认收起 | 组 0 同文案/顺序/初始 `false`；标题与箭头可展开/收起 |
| 顺序 2 | 「输入渠道」；无问号；默认收起 | 组 1 同 |
| 顺序 3 | 「日历与同步」；无问号；默认收起 | 组 2 同 |
| 顺序 4 | 「备份」；标题右有问号 `btnHelpBackup`（32dp 圆形 `#F1F5F4` 底、1dp `#E6EDEB` 边、内 18dp `ic_nav_help` 染 `bnPrimary #1F2321`），再箭头（marginStart 6dp）；默认收起 | 组 3 同；`helpButton('backup')` 打开原版「备份」说明 |
| 顺序 5 | 「跨设备同步」；无问号；默认收起 | 组 4 同 |
| 顺序 6 | 「外观」；无问号；默认收起 | 组 5 同 |
| 顺序 7 | `version_group_title`「版本信息」；无问号；默认收起 | 组 6 同 |
| 顺序 8 | 「诊断与帮助」；无问号（组内「系统权限」小节有问号 `btnHelpA11y`）；默认收起 | 组 7 同 |
| 展开定位 `bringSectionIntoView` | 点开后 200ms 等高度动画完；`visibleBelow = scroll.height - (head.top - scrollY) - head.height`；若 `group.height > visibleBelow`，`smoothScrollTo(0, head.top - 8dp)`（不小于 0） | `toggleSection` 同步翻转数组；200ms 后 `bringSectionIntoView` 用 `headTops/headHeights/groupHeights`（`onAreaChange` 记录）与 `Scroller.currentOffset().yOffset` 按同一公式；必要时 `scrollTo(animation:true)`，目标 `max(0, headTop-8)`（内容坐标含顶部 8vp padding） |
| 组 1 提示 1 | `HintText` 12sp secondary、行距额外 2dp、marginTop8 bottom4：「AI 是可选的增强：关着的时候只用本机规则，不联网、也不上传；开了才会把文字或图片发给模型。」 | `hint(...,8,4)`：12sp `#6D7375`、lineHeight 18、同样文案（逐字核对） |
| 组 1 `cbAiMaster` | CheckBox「允许用 AI 识别」，marginTop4；默认 `Prefs.aiAllowed=true` 已勾 | `checkboxRow(...,checked:true,false,4)`：原版方形勾选框（20dp 圆角3、默认勾选填充 `bnAccent #9A7B2E` + 白勾）——**仅还原原版默认外观**，点按只提示不切换 |
| 组 1 `cbAiText` | CheckBox「文字识别用 AI（编辑页的「让 AI 再认一次」）」，默认 false；master 开时 alpha1，关时 0.45 | `checkboxRow(...,false,false,0)` 未勾、正常透明度；点按提示不切换 |
| 组 1 `cbAiImage` | CheckBox「截图识别用 AI（下面两张卡里选云端 / 本地模型）」，默认 `aiImageEnabled=cloudModelEnabled||localModelEnabled`=true；master 开时 alpha1 | `checkboxRow(...,true,false,0)` 仅还原默认勾选外观；点按提示不切换 |
| 组 1 提示 2 | HintText marginTop2 bottom8：「看图识字一直开着（本地 OCR，不联网）。两张卡决定要不要再加模型，点卡片进设置。」 | `hint(...,2,8)` 同文案 |
| 组 1 `cardCloud` | 两张卡横排、各 weight1、中间 12dp 占位；高 92dp、圆角15、padding L14 R12、gravity center_vertical。云端默认 `cloudOn=true`（无 Key）→ `bg_card_primary` 主色填满 `#1F2321`、无边框；`tvCardCloudTitle`「云端模型」14sp bold `onPrimary` 白；右上 `cardCloudCheck` 16dp `ic_nav_check` tint `onPrimary`（可见，占位常驻）；`tvCardCloudState` marginTop6 12sp 白「已开 · 缺 Key」 | `engineCard('云端模型','已开 · 缺 Key',true)`：layoutWeight1、h92、radius15、padding L14 R12、bg `#1F2321`、标题14 bold 白、16dp 白勾可见、状态12 白 marginTop6；点按提示 |
| 组 1 `cardLocal` | 本地卡：默认 `localOn=false` → `bg_card` 白/圆角15/1dp `#E6EDEB`；标题「本地模型」14 bold `textPrimary #15181A`；`cardLocalCheck` INVISIBLE（占位保留，tint primary）；状态「未启用」12sp secondary marginTop6 | `engineCard('本地模型','未启用',false)`：白底/描边/半径15、标题14 bold `#15181A`、勾 `Visibility.Hidden` 占 16dp、状态12 `#6D7375` marginTop6；点按提示 |
| 组 1 提示 3 | HintText marginTop8：「两张都亮时先试云端模型，不行再试本地模型，最后退到看图识字；两张都不亮就只用看图识字。」 | `hint(...,8,0)` 同文案 |
| 组 2 `cbShotWatch` | CheckBox「截完图提醒我识别」marginTop12，默认 `shotWatchEnabled=true` 已勾 | `checkboxRow(...,true,false,12)` 仅默认外观；点按提示不切换 |
| 组 2 `btnMediaPerm` | BtnTonal marginTop10「允许读取相册」 | `tonalButton('允许读取相册',10)`：h44、全宽、白底、1dp `#E6EDEB`、radius16、15 bold `#1F2321`；点按提示 |
| 组 2 小节「其他入口」 | `SettingsSubHead` paddingTop14，左 `SectionSubLabel` 13 bold primary（marginTop0、bottom2），右 `SettingsHelpButton` 问号 btnHelpEntry | `subHeadWithHelp('其他入口','entry')` + 32dp 问号按钮；纯本地弹窗标题「其他入口」、正文/按钮逐字同 Kotlin、`知道了` |
| 组 2 `FormLabel` 侧边栏 | FormLabel marginTop6「侧边栏」12sp secondary letterSpacing .02 | `formLabel('侧边栏',6)`：12sp `#6D7375` letterSpacing .24 |
| 组 2 `btnSidebarEntry` | BtnTonal marginTop4；默认 alias disabled → `sidebar_entry_show`「显示桌面入口」 | `tonalButton('显示桌面入口',4)`；点按提示不切换为隐藏 |
| 组 2 `btnSidebarGuide` | BtnTonal marginTop10「加入侧边栏」 | `tonalButton('加入侧边栏',10)`；点按提示 |
| 组 2 `FormLabel` 通知栏 | 默认 marginTop16「通知栏」 | `formLabel('通知栏',16)` |
| 组 2 `btnTileGuide` | BtnTonal marginTop4「添加通知栏磁贴」 | `tonalButton('添加通知栏磁贴',4)`；点按提示 |
| 组 2 `FormLabel` 高级 | 默认 marginTop16「高级」 | `formLabel('高级',16)` |
| 组 2 `btnNtfy` | BtnTonal marginTop4「第三方通道」 | `tonalButton('第三方通道',4)`；点按提示 |
| 组 2 `tvNtfySummary` | 默认 `Prefs.ntfyEnabled=false` → GONE，不占位；文案「已启用」仅在启用时显示 | 不渲染（还原默认 GONE）；无自造替代文案 |
| 组 3 `SectionSubLabel` 目标日历 | 13 bold primary marginTop4 bottom2「目标日历」 | `sectionSubLabel('目标日历',4)` |
| 组 3 `spCalendar` | Spinner match、h48、marginTop6、`bg_input`（白/radius14/1dp cardStroke）、padding LR10；未授权默认项「（先授权日历权限）」 | `spinnerRow('（先授权日历权限）',6)`：同尺寸/圆角/描边/16sp primary；点按提示不弹系统选单（静态值） |
| 组 3 `tvCalendarHint` | HintText（无 marginTop）默认「读不到日历列表：先点下面的「日历读写权限」」 | `hint(...,0,0)` 同文案 |
| 组 3 `btnCreateCalendar` | BtnTonal marginTop10「创建本地日历」 | `tonalButton('创建本地日历',10)`；点按提示 |
| 组 3 `btnCalendarPerm` | BtnTonal marginTop10 `perm_calendar`「日历读写权限」 | `tonalButton('日历读写权限',10)`；点按提示 |
| 组 3 `SectionSubLabel` 提醒 | `label_remind`「提醒（分钟，逗号分隔，最多 3 条）」style marginTop14 bottom2 | `sectionSubLabel(...,14)` 同文案 |
| 组 3 `etRemind` | FormInput：`bg_input`、padding L/R14 T/B12、marginTop6、16sp textPrimary；初值 `Prefs.remindMinutes.ifEmpty{listOf(1440,60)}.joinToString(",")` = 「1440,60」 | `inputBox('1440,60',6)` 同样式/文案；**静态只读**，点按提示，避免假编辑/假保存 |
| 组 3 小节「日历对账」 | SubHead paddingTop14，左 13 bold primary `title_reconcile`「日历对账」，右问号 btnHelpReconcile | `subHeadWithHelp('日历对账','reconcile')`；弹窗标题「对账」、正文逐字同 Kotlin、`知道了` |
| 组 3 `cbReconcile` | CheckBox marginTop4 `label_reconcile_enabled`「定时对账（本地清单 vs 手机日历）」默认 `reconcileEnabled=true` 已勾 | `checkboxRow(...,true,false,4)` 仅默认外观；点按提示不切换 |
| 组 3 `FormLabel` 对账间隔 | 默认 marginTop16 `label_reconcile_interval`「对账间隔」 | `formLabel('对账间隔',16)` |
| 组 3 `spReconcileInterval` | Spinner h48、bg_input、padding LR10；预设+当前排序，默认 current=30 → `intervalLabel(30)`「30 分钟」 | `spinnerRow('30 分钟',0)`；点按提示不弹选单 |
| 组 3 `cbReconcileNotify` | CheckBox marginTop12 `label_reconcile_notify`「有差异时发通知」默认 `reconcileNotify=true` 已勾 | `checkboxRow(...,true,false,12)` 仅默认外观；点按提示不切换 |
| 组 3 `btnReconcileNow` | BtnTonal marginTop10 `btn_reconcile_now`「立即对账」 | `tonalButton('立即对账',10)`；点按提示 |
| 组 4 `btnExportIcs` | BtnTonal marginTop6 `btn_export_ics`「导出 .ics」 | `tonalButton('导出 .ics',6)`；点按提示，不做导出/文件操作 |
| 组 4 `btnBackupLedger` | BtnTonal marginTop10 `btn_backup_ledger`「备份账本」 | `tonalButton('备份账本',10)`；点按提示，不做备份/文件操作 |
| 组 4 `btnGenerateConfigCode` | BtnTonal marginTop10「生成配置码」 | 同文案/样式 marginTop10；点按提示 |
| 组 4 `btnImportConfigCode` | BtnTonal marginTop10「导入配置码」 | 同；点按提示 |
| 组 4 提示 | HintText marginTop8「配置码只带配色主题和 ntfy 主题，方便把手机借给家人朋友用；不含 API Key，也不含待办。」 | `hint(...,8,0)` 同文案 |
| 组 5 `tvSyncSummary` | HintText marginTop8；Kotlin `renderSyncEntry` 用 `SyncEngine.summaryText` 默认 `space==null` 的真实文案（比 XML 静态 fallback 长）：「未开启（默认关闭）。只同步 Bellnote 自己的待办账本；开启时可选「仅 Bellnote」或「系统日历全部待办」（可写日历、今天起未结束；含参会人的只读副本不回写）。不同步日历账号、设置、AI Key、ntfy 收件设置和日志。」 | `hint(SYNC_OFF_SUMMARY,8,0)` 使用 Kotlin `SyncEngine.summaryText` 默认的逐字文案（未用旧 XML fallback） |
| 组 5 `btnOpenSync` | BtnTonal marginTop10「打开跨设备同步」 | 同文案/样式；点按提示，不开同步页/不触网 |
| 组 6 `FormLabel` 配色主题 | FormLabel marginTop4「配色主题」 | `formLabel('配色主题',4)` |
| 组 6 `spTheme` | Spinner h48 bg_input；默认 `Prefs.theme="ink"` → `palettes[0].label`「墨黑（默认）」 | `spinnerRow('墨黑（默认）',0)`；点按提示，不换肤/不重建 |
| 组 6 `FormLabel` 明暗 | 默认 marginTop16「明暗」 | `formLabel('明暗',16)` |
| 组 6 `spThemeMode` | Spinner 默认 `themeMode="system"` → `nightModes[0].label`「跟随系统」 | 已接（第 21 轮）：`themeModeSpinner()` + ActionSheet 原文案；选中即写 `theme_mode` 并换肤（见 Round 21） |
| 组 6 `FormLabel` 进度条 | 默认 marginTop16「进度条」 | `formLabel('进度条',16)` |
| 组 6 `spEndedStyle` | Spinner 默认 `endedStyle=wash` → 「整卡铺色」 | `spinnerRow('整卡铺色',0)`；点按提示 |
| 组 6 `cbDayProgress` | CheckBox marginTop12「显示今天进度条」默认 `showDayProgress=true` 已勾 | `checkboxRow(...,true,false,12)` 仅默认外观；点按提示不切换，首页进度条逻辑未改 |
| 组 7 `btnCheckUpdate` | BtnTonal marginTop10 `version_check_entry`「检查更新」 | 同；点按提示，不联网检查 |
| 组 7 `tvVersionHint` | HintText marginTop6 `version_check_hint` 格式化 `UpdateChecker.currentVersionName`=3.22.0 →「当前版本 3.22.0。每次打开 App 会自动查一次；这里可以手动再查。」 | `hint(VERSION_HINT,6,0)` 同文案（版本号仍 3.22.0） |
| 组 7 `btnAbout` | BtnTonal marginTop10 `about_entry`「关于 Bellnote」 | 同；点按提示，不跳关于页 |
| 组 8 `btnFeedback` | BtnTonal marginTop10 `feedback_entry`「诊断与反馈」 | 同；点按提示，不打包/不写文件 |
| 组 8 提示 | HintText marginTop6 `feedback_entry_hint`「版本、机型、设置和运行信息，自动打成一个包」 | 同文案 `hint(...,6,0)` |
| 组 8 `cbVerboseLog` | CheckBox marginTop12「记录详细日志（24 小时）」默认 `VerboseLog.isEnabled=false` 未勾 | `checkboxRow(...,false,false,12)` 仅默认外观；点按提示不切换、不弹二次确认、不写日志 |
| 组 8 `tvVerboseHint` | HintText（无 marginTop）默认关闭文案「默认关闭。打开后会记录消息标题、正文和请求 URL，只存本机应用私有目录，24 小时后自动清除；关掉开关立即删除。」 | `hint(VERBOSE_HINT_OFF,0,0)` 同文案 |
| 组 8 `btnPrivacy` | BtnTonal marginTop10「隐私政策」 | 同；点按提示，不开隐私页 |
| 组 8 `btnOnboarding` | BtnTonal marginTop6「新手引导」 | 同；点按提示 |
| 组 8 `btnHealth` | BtnTonal marginTop6「运行体检」 | 同；点按提示 |
| 组 8 小节「系统权限」 | SubHead paddingTop14，左 13 bold primary「系统权限」，右问号 btnHelpA11y | `subHeadWithHelp('系统权限','a11y')`；弹窗标题「系统权限」、正文逐字同 Kotlin、`知道了` |
| 组 8 `btnOpenA11y` | BtnTonal marginTop10 `btn_open_a11y`「开启截屏服务」 | 同；点按提示，不跳无障碍设置 |
| 组 8 `btnNotifPerm` | BtnTonal marginTop10 `btn_notif_perm`「允许通知」 | 同；点按提示，不申请权限 |
| 组 8 `btnBatteryPerm` | BtnTonal marginTop10「电池白名单」 | 同；点按提示，不跳系统电池页 |
| 组 8 `btnAutostartPerm` | BtnTonal marginTop10「自启动」 | 同；点按提示，不跳自启动页 |
| 组 8 `btnCrashLog` | BtnTonal marginTop10 `btn_crash_log`「崩溃日志」 | 同；点按提示，不读/清日志 |
| 组 8 `btnAppDetail` | BtnTonal marginTop10 `perm_app_detail`「应用详情」 | 同；点按提示，不跳应用详情 |
| 底部 `btnSaveSettings` | BtnPrimary：marginTop26、宽 match、h44、radius18、bg `bnPrimary #1F2321`、白字16sp bold `btn_save_settings`「保存」；原版保存会写提醒/对账/日历/截图/进度等并 finish | `Button('保存')` 同尺寸/颜色/圆角/上方 26；**不保存任何配置、不退出**，点按只提示「该功能暂未适配」（无假保存） |
| 所有未适配控件点击 | 原版各自跳页/请求权限/写偏好/改主题/换图标/保存等 | 统一 `notAvailable()` → 原版式 PromptAction toast「该功能暂未适配」2s；不改变任何开关、静态选项、文本或持久化数据；无网络、无新权限、无文件/日历/通知/剪贴板副作用 |
| 4 个问号帮助 `btnHelpEntry/Reconcile/Backup/A11y` | `help(buttonId,title,message)` 用 AppCompat AlertDialog，单正按钮「知道了」；标题分别为「其他入口」「对账」「备份」「系统权限」，正文见 Kotlin 564–583 | `showHelp(kind)`：AlertDialog title/message 逐字、`confirm.value='知道了'`；纯本地，不依赖底层能力（已写代码，待真机点开/关闭） |
| 纯本地已接 | 分组展开/收起、箭头 90° 150ms、展开后定位、页面滚动、返回、4 个帮助弹窗 | 代码已写；「已对照通过 / 只写代码未验 / 没做」见第五节实测结论（尚未真机对照时只写代码未验） |

**设置页本轮明确没做/降级**：不读取也不写入任何 Android 偏好或 Harmony Preferences 配置；不申请权限；不读/写日历、文件、日志、网络、通知、侧边栏、磁贴、主题、更新、无障碍、电池/自启动、应用详情。所有 CheckBox/Spinner/EditText 只还原原版默认外观，不响应选择/输入；保存不生效。4 个帮助弹窗正文逐字但弹窗外观由 ArkUI AlertDialog 呈现（与原版 AppCompat 对话框有平台样式差异）。未做像素级并排量测；颜色/字号/尺寸按 XML/主题值写，文本控件行高与复选框/选择器平台控件细节未量测。

## 二、明确禁止、已清除的自创 UI
- 「勾选完成」圆形勾选框 / 完成状态机：**已从代码删除**（本版 TodoItem 没有 done 字段，卡片无勾选控件；无删除「已完成」分组）。
- 「横/竖」切换方向按钮：**已删除**（按新卡只保留原版控件；宽屏用最大宽度居中留白，不改原版结构/文案）。
- 简化版自创「新建待办/编辑/删除/清空重填」表单、自创英文副标题、自创品牌大标题、自创卡片/配色：**已删除**；现在用原版 `activity_main.xml`/`activity_edit.xml` 的控件与文案。
- 占位启动页「鸿蒙原生版启动中」/任何「鸿蒙/原生版/平板版」用户可见字样：**已从工程删除**（源码 grep 0 处）；首页直接是复刻首屏。
- 校验命令（本地）：`grep -RInE '鸿蒙|原生版|平板版|启动中|勾选|Checkbox|checked' harmony/entry/src/main/ets` → 无匹配。

## 三、当前验证状态（2026-12-17 真机实测，必须诚实）
- **已装真机验证**：`hvigor assembleHap` BUILD SUCCESSFUL（`build_replica_final.log`）；Bellnote 独立 key `bellnoteDebug` + `debug.cer` + `debug.p7b` 签名 `verify-app success`；`hdc install -r` 成功；`aa start` 成功；`com.azure.bellnote` 在 MatePad 11.5（2456x1600 / 1600x2456，API26）运行。
- **竖屏首页**：`evidence/50_portrait_home_clean.jpeg`、`evidence/31_portrait_home.jpeg`。菜单 / Bellnote v3.22.0 / 圆角输入 + 发送圆 + 截图圆 / 两颗状态灯 / 今天分组 + 进度线 / 原版卡片（时间列 16:00 + "60 分" + "还有 N 分钟"、竖分隔、标题）。与 Android 3.22.0 模拟器截图 `.testlab/shots/android15-20261217-151542.png`（空态/收起旧组）按控件与文案逐项核对；**未做像素级并排图**，不算像素 1:1 通过。
- **编辑页**：`evidence/32_portrait_edit_draft.jpeg`（竖屏单屏）、`evidence/33_landscape_edit_draft.jpeg`（横屏右栏，标题草稿"模电实验（草稿）"、删除按钮出现）、`evidence/34_portrait_edit_after_rot2.jpeg`、`evidence/35_landscape_after_rot3.jpeg`。表单卡片、时间大字、选日期/选时间、时长/重复、备注、保存到日历、删除这条待办均按 XML 复刻；深色 ActionBar 顶栏与白箭头/标题已还原。
- **旋转**：页面内用**未提交的临时方向驱动**调系统 `window.setPreferredOrientation` 自动切换（不是 UI 控件）：从竖屏首页点条目 → 编辑页输入未保存草稿"（草稿）" → 13 秒/25 秒周期横竖切换共 3 次（1600x2456 ↔ 2456x1600），每次 dump 的标题文本均为"模电实验（草稿）"、编辑页/左右分栏状态保持、进程仍存活（pid 在）。最终已卸载临时驱动并重装**干净构建**（无 `__tmpOrientationHarness`、无窗口方向 API），在竖屏下截图 `evidence/50_portrait_home_clean.jpeg`、`51_portrait_drawer_clean.jpeg`。
- **交叉验证发现并已修的问题**：① 卡片曾因 `height('100%')` 撑满整屏，改为 `linearGradient` 进度铺色后恢复原版卡片高度（20:1 截图证据修复前已弃用、当前 31–35/50）；② 竖屏曾被误判为宽屏双栏（当初只按 width≥720vp），现 `isWide = widthVp>=720 && widthVp>heightVp`，竖屏是 Android 原版单屏；③ 横屏从「居中手机单列」改为左右分列：左=原版首页、右=原版编辑表单常驻，中间 1vp `#D2DBD7` 分界线，选中卡片 2vp PRIMARY 描边，点列表条目填充右栏，返回箭头把右栏重置为空白新建；④ 占位页已删、用户可见文案无「鸿蒙/原生版/平板版」。
- **快速记一条**：真机在竖屏输入「明天下午三点交实验报告」点发送 → 打开编辑页，标题「交实验报告」，时间 `2026-12-18 15:00`，时长 15（`evidence/42_portrait_quick_edit.jpeg`，TextInput dump 验证）；截图 `41_quick_parsed.jpeg` 为旧点错按钮前状态，已由 42 取代（保留作过程）。
- **新增/持久化**：通过编辑页输入「模电实验」保存 → 首页出现「今天」组 + 卡片（`31_portrait_home.jpeg` 等）；重装覆盖（install -r）后数据仍在；没有做「编辑已有待办保存」「删除确认/长按删除」「重启进程」的真机点按验证（编辑/删除按钮与弹窗代码已按原版实现，未实测，不计通过）。
- **已复刻项（按代码+真机外观）**：竖屏首页（空态/有 1 条示例数据）、抽屉（`evidence/51_portrait_drawer_clean.jpeg` 及之前 `20` 旧图已删）、编辑页（外观+新建保存+快速解析带入）、快速记一条、宽屏左右分栏、竖屏单屏、旋转草稿保持（临时方向驱动）。
- **设置页首轮实测（2026-12-17 16:17–16:25，MatePad 11.5 / API26）**：
  - **构建/签名/安装**：干净构建（`harmony/build_settings_clean_final.log`）`BUILD SUCCESSFUL`；unsigned HAP 324606 字节 SHA-256 `C029E87D…49FE03`；signed HAP 365545 字节 SHA-256 `6A8A4D0E…FFD3E744`；`verify-app success`、`hdc install -r` → `install bundle successfully`、`aa start` → `start ability successfully`。另一次同源构建 365544 字节由总管本机安装；最终设备装的是本卡删掉临时驱动后的 365545 字节干净包。
  - **真机点按通过（结构/文案）**：抽屉点「设置」进入（`evidence/61_drawer_settings_entry.jpeg`）→ 8 组全部收起、顺序/标题/问号/底部「保存」正确（`78_final_clean_settings_initial.jpeg`、`62_settings_initial_collapsed.jpeg`）；点「识别方式」长组展开，眼睛/卡片/勾选/提示如原版默认（`63_settings_engine_expanded.jpeg`）→ 再点标题收起（`63b_settings_first_collapsed_again.jpeg`）；再展开「识别方式」+「输入渠道」（`68_settings_engine_input_expanded.jpeg`）；在展开状态多点滑动到页面底部，底部「保存」可见（`64_settings_bottom_save.jpeg`）；在「识别方式」展开后点「日历与同步」触发 `bringIntoView`，日历标题自动滚到顶部附近（`67_settings_calendar_bring_to_top.jpeg`，因内容到底被 clamp，标题距内容顶约 8vp+内容余量）；展开「诊断与帮助」长组（`65_settings_diagnostics_autoscroll.jpeg`，滚到尽量靠上/底部 clamp）；点已勾的「允许用 AI 识别」→ 出现「该功能暂未适配」toast（`69_settings_unavailable_toast.jpeg`），2.4s 后仍为原勾选、没有变化（`69b_settings_switch_unchanged_after_toast.jpeg`）；点「其他入口」问号 → 原版标题/正文/「知道了」弹窗（`70_settings_help_entry_dialog.jpeg`）→ 点「知道了」关闭（`71_settings_help_dialog_closed.jpeg`）；点底部「保存」→ 出现「该功能暂未适配」toast（`72_settings_save_unavailable_toast.jpeg`），等待后仍停留本页、滚动/展开不丢（`72b_settings_after_save_still_page.jpeg`）；点左返回箭头回首页（`66_settings_back_home.jpeg`、`79_final_clean_back_home.jpeg`）；再次进入设置恢复 8 组全收起（`62b_settings_reenter_all_collapsed.jpeg`、`78_final_clean_settings_initial.jpeg`）。
  - **旋转**：用**未提交的临时方向驱动** `__tmpOrientationHarness`（`EntryAbility` 里 10s 定时 `setPreferredOrientation(LANDSCAPE/PORTRAIT)`，不是 UI 控件）验证：设置页「识别方式+输入渠道」已展开并滚到较下方时，1600x2456 ↔ 2456x1600 连续切换（`73_rotation_before_portrait.jpeg` 为临时包横屏时的设置页；`74_rotation_after1.jpeg` 竖屏；`75_rotation_after2.jpeg` 横屏；`76_rotation_after3.jpeg` 竖屏）；页面、两组展开态、滚动位置保持，进程 pid 42548 跨多次旋转存活、无崩溃、无重叠。**随后已删掉临时驱动源码（grep 0）、重建干净包、签名/安装/启动，等 12s 仍保持竖屏**（`77_final_clean_home_portrait.jpeg`），重新进设置（`78`）并返回首页（`79`）；最终设备停在干净包首页，无临时方向驱动。
  - **只写代码未逐个真机点按**：另 3 个帮助弹窗（对账/备份/系统权限，走同一个 `showHelp` 的独立文案分支）、其余未适配按钮/选择器/只读输入框（走同一个 `notAvailable`）没有逐个点按，不能算逐控件真机通过；仅对上面列出的 AI 开关、保存按钮和「其他入口」帮助做了真机点击证据。
  - **未做/差异**：未做 Android 3.22.0 同尺寸并排图像与像素量测，不能写像素 1:1 通过；帮助弹窗由 ArkUI `AlertDialog` 呈现（正文居中、按钮蓝色，原版 AppCompat 正文左对齐），样式未对齐；勾选框/选择器/只读输入框是 ArkUI 复刻的静态外观，行高/字体与平台原生控件细节未量测；所有底层能力未接、保存不生效。
- **仍是大量未完成**：设置页仅首轮外观与安全本地交互；全部日程/对账/同步/冲突/体检/关于/隐私/引导/导入导出/配置码/模型/ntfy 等页面未做；状态灯是原版静态默认文案；OCR/AI/ntfy/系统日历/提醒/同步/云更新未做；抽屉其余 6 个入口仍提示「该功能暂未适配」；未做与 Android 截图逐像素并排量测；未对「编辑已有保存/删除/长按」真机验证。**不能称全量 1:1 完成；可对照的首轮实现为首页/抽屉/编辑/快速记/宽屏双栏 + 设置页（结构/文案已对照，细节未量测）。**

## 四、3.22.0 基线 + 系统日历数据底座（2026-12-17 17:20 真机，本轮）
- **已改**：harmony 版本号到 v3.22.0（首页 `APP_VERSION_LABEL`、设置版本提示、`AppScope/app.json5` versionName 3.22.0 / versionCode 32200）；新增 `harmony/API_PROBE.md`（SDK d.ts 实际接口结论）；新增 `entry/src/main/ets/data/CalendarStore.ets`：用 `calendarManager.getCalendarManager(ctx).getCalendar()` 取本应用默认日历 → `getEvents()`（**不带 key 参数**：带 key 参数实测 `getEvents error={"code":401}`）→ 按 description 里的 `[bellnote]` 标记筛本应用待办 → 映射 title/start/endTime→duration/description→note/recurrenceRule→repeat；新建 `addEvent`、改 `updateEvent`、删 `deleteEvent`；事件带上 `reminderTime`（来自 Preferences `remindMinutes`，默认 1440,60）。`module.json5` 声明 READ_CALENDAR/WRITE_CALENDAR（user_grant，运行时 `requestPermissionsFromUser`）与 PUBLISH_AGENT_REMINDER（system_grant）。`Index.ets` 的读/新建/改已有/删（含长按确认）全部改走系统日历；旧 Preferences `todos` 会一次性搬进系统日历（本轮启动时没有旧数据可搬，迁移路径未真机验）。
- **真机已验（MatePad 11.5 API26，hilog tag BellnoteCal + 截图 harmony/evidence/80–94）**：首次进首页弹「允许 Bellnote 读取和修改此应用的日程?」→ 点允许后空列表（80→81）；标题「日历自测-数据底座」→「保存到日历」→首页出现「今天 18:00 60 分」（82→83；hilog `addEvent id=273`；重启/重装后 `getEvents count=1`、`event id=273 title=日历自测-数据底座 desc=— 由 Bellnote 创建 [bellnote]`）；点卡片→编辑页回填（84）→再保存→`updateEvent id=273`、`getEvents count=1`（没有多出重复，85）；编辑页「删除这条待办」→确认弹窗（86）→点删除→`deleteEvent id=273`、`getEvents count=0`、首页空态（87）；快速记一条「明天17:17 提醒自测」→编辑页标题「提醒自测」/时间 2026-12-18 17:17 →保存 → `addEvent id=274`（88→89）。最终把测试事件 274/275 都删掉：`deleteEvent id=274`→`count=1`→`deleteEvent id=275`→`getEvents count=0`，首页空态、右栏回到空白「新建待办」18:00（94）；**测试日历事件已清光**。
- **提醒没通（阻塞，如实写）**：第一轮用日历事件的 `reminderTime=[1440,60]` 建事件 274，到点（17:17:00）系统日志 `ANS_REMINDER: Not allow to notify[com.huawei.hmos.calendar]`，到点截图 90 没有任何通知 → 提醒已生成，但**系统日历 App 的通知权限被系统关了**。改试官方 `reminderAgentManager.publishReminder`（代理提醒）：`validReminders count=0` 仍报 `1700002 The number of reminders exceeds the limit`（华为文档：普通应用须先在 AppGallery Connect 申请「代理提醒」开放能力权益，否则上限按 0 算；见 API_PROBE.md）。最终代码按 Android 原版模型写日历事件 `reminderTime`（不调用 reminderAgentManager；本轮已把提醒代理的试验代码删掉、未使用的 PUBLISH_AGENT_REMINDER 权限声明也撤了，等权益批了再做）。**即：现在日历事件里带「双提醒」设置，但测试机到点没有弹通知。** 两条路：① 平板系统设置里给「日历」App 打开通知（系统日历的提醒才会弹）；② AGC 给 Bellnote 申请「代理提醒」开放能力（批了才可用自己应用的提醒）。**等本人拍板/操作。**
- **未做/未验**：权限点「不允许」后的空态与提示（代码有，未真机点）；重复规则写入/提醒（每天/每周/每月/每年枚举已写，未真机验）；全天/参会人/多日历选择（Harmony `getAllCalendars()` **只能拿本应用默认/自建日历**，读不了 Android 那种全部系统日历）；杀进程重启未单独验（重装后读到事件已验）；旧 Preferences 迁移未遇数据；**设置页保存/真实设置持久化未做**；独立审查：**未审查**（派的 harmony-data 执行器因账号额度失败、无改动；本轮是总管自测）。
- **产物**：`harmony/API_PROBE.md`、`harmony/evidence/80–94`、`harmony/build_data_final.log`（`BUILD SUCCESSFUL`）；未签名 366,968 B sha256 `546714D0…`、签名 403,130 B sha256 `FF3A8C12…`、`verify-app success`、`install bundle successfully`；装完停干净首页（94）。**本轮远未全量 1:1。**

## 五、独立审查与返工（2026-12-17 17:30）
- **审查员 `harmony-data-review`（没写这份代码的子代理）对 `65201c0` 的结论：不通过，5 个阻塞**（B1 重复规则读不回/编辑保存丢重复；B2 旧 Preferences 迁移不幂等，崩溃窗口会重复建事件；B3 读取异常当“真没有”，界面静默清空；B4 hilog 把标题/备注明文打 %{public}s；B5 `saveEdit` 异步化后连点会新建两条）。另有非阻塞：提醒代理死代码/权限多声明、toast 仍说双提醒、timeZone 硬编码、stripDescription 会删备注中间字样等。
- **返工（下一条 commit，父 `65201c0`）**：
  - B1：`getEvents()` 默认字段不含 `recurrenceRule` → 改为 `EventFilter.filterByTime(0, 2100)` + `eventKeys` 显式带 `recurrenceRule`（真机实测成功；第一参不能传 undefined 否则 401）。**真机复验**：快速记「明天18:00 重复自测」→ 选重复「每天」→ 保存 `addEvent id=276`、`freq=3`（95–97→98）；杀进程重启后列表显示「15 分 · 每天」、编辑页重复回填「每天」（98–99）。改回「不重复」→ 实测 `updateEvent` 不带 recurrenceRule **清不掉**旧重复 → 核对仍重复则 `deleteEvent+addEvent` 重建（old=276 new=277）→ 重读 `freq=-1`、列表无「每天」后缀（100）→ 删 277 `getEvents count=0`（101）。
  - B2：`addCalendarTodo` 写入前先读本应用事件，同标题+同开始时间已存在就返回既有 id（对齐 Android `insertEvent` 查重）；读失败时不写。迁移重试因此不会再建重复。**未做失败注入/杀进程测试**（只有代码推理）。
  - B3：`loadCalendarTodos` 改为返回 `CalendarLoadResult { ok, items }`；`ok=false` 时首页保留旧列表、toast「读取日历失败，请稍后重试」（新增的诚实提示）；读失败清缓存；`getCalendar()` 失败只有在 `getAllCalendars()` 明确成功且为空时才新建日历。
  - B4：删除逐条 title/description 的 `%{public}` 日志，只留 count / 事件 id / 重复频率数字。
  - B5：加 `saving` / `deleting` 防重入（保存与删除各一层 wrapper+Inner，finally 复位）。
  - 非阻塞顺手：删除未使用的提醒代理试验代码与 PUBLISH_AGENT_REMINDER 声明；不再硬编码 timeZone（用系统默认）；`stripDescription` 只剥末尾固定标记；`saveEdit` 新建成功后清空字段回「新建待办」时间改回下一整点。
- **仍未验/仍没做**：权限点「不允许」、旧 Preferences 迁移（无旧数据）、其他重复频率（只真机验了每天 + 改回不重复）、全天/参会人/多日历、提醒投递（仍被系统拦）。**独立审查复核：等审查员复核返工 commit，见回执补记。**

## 五-B、第二轮复核与返工（2026-12-17 17:33，commit `7daf183`）
- 审查员复核 `b5fc000`：**仍有 4 个阻塞**——①「改回不重复」的 delete→add 不是原子：add 失败/进程死在中间会永久丢这条待办；② addCalendarTodo 按「同标题+同时间」查重会吞掉本来就合法的同标题同时间待办（迁移也可能丢第二条）；③ 带 eventKey 的读取失败后静默降级为无 recurrenceRule 的默认读取且 ok=true；④ 更新后的核对读失败也返回成功「已更新」但旧重复还在。
- `7daf183` 返工：① 改回不重复→**先 add 新事件成功后再 delete 旧事件**；add 失败保留旧；delete 旧失败→回滚删新并返回失败（无数据丢失优先）。② 取消按内容字段查重；迁移用稳定 `identifier='bellnote-legacy-<旧id>'` 认领（只有迁移这一路径按 identifier 查重），普通新建**不合并**同标题同时间。③ 带 eventKey 读取失败 → 直接 `ok=false`，不再降级。④ 更新后核对读失败/找不到事件一律返回失败，只有核对到该事件 `freq` 为空才算清掉。另 saving/deleting 共用一个互斥判据。
- **真机回归（evidence 102–104，hilog BellnoteCal）**：新建「明天19:00 回归测试」选每天→`addEvent id=278`→`freq=3`；杀进程重启仍 `freq=3`（102 列表 15 分 · 每天）；改不重复保存→`recreated event new=279 for old=278`→`deleted old repeating event id=278`→`getEvents count=1`、`event id=279 freq=-1`（103 列表无「每天」后缀）→删 279→`getEvents count=0`（104 干净首页）。
- **仍未验**：三轮失败注入（add 失败/delete 旧失败/核对读失败）没有真机或单测；迁移 identifier 路径没有旧数据可走（未真机验）；权限拒绝、每周/每月/每年、全天/参会人/多日历、提醒投递仍未验。**等第三轮复核**。

## 五-C、第三轮复核与返工（2026-12-17 17:35，commit `0391f35`）
- 复核 `7daf183`：**仍有 1 阻塞**——「先 add 新、后 delete 旧」在 add 成功后、delete 前进程被杀（或 delete 旧失败且回滚删新也失败）会留下两条同样带 `[bellnote]` 的待办（一份旧重复 + 一份新不重复），首页出现重复条目。
- `0391f35`：改「清重复而重建」为**先落盘 pending**（Preferences `pendingReplace`：`{oldId, newIdentifier}`，savePending 成功才继续）→ add 新事件（带专属 `identifier`）→ delete 旧事件。delete 报错时重读核对旧是否还在（已不在→清 pending 成功；还在/读不清→保留 pending）。`loadCalendarTodos` 开头先 `reconcilePending`：新旧都在→删旧；新不在→保留旧原样并清 pending；旧不在→清 pending。新事件不改名不见；下次载入/启动会对账收尾。`identifier` 也是迁移幂等的认领键。
- **真机回归（evidence 105–106）**：新建「明天20:00 待办替换」选每天→`addEvent id=280` freq=3 → 杀进程重启 freq=3 → 改不重复 → `recreated event new=281 for old=280` → `deleted old repeating event id=280` → `getEvents count=1` `id=281 freq=-1`（105）→ 删 281 → `getEvents count=0`（106 干净首页）。
- **仍未验**：崩溃/失败注⼊（add 后杀进程、delete 抛错、pending 恢复）没有真机或单测（只有代码与持久化设计）；真实旧 Preferences 的 identifier 迁移路径未走；权限拒绝、每周/每月/每年、全天/参会人/多日历、提醒投递未验。**第四轮复核结论：无阻塞（审查员 harmony-data-review 对 0391f35）。**

## 五-D、设置页保存局部真接线（2026-12-17 17:40）
- 按 `SettingsActivity.saveSettings()` 里真正会写的那几项，先做**两项有实际效果**的（其余设置引擎——截屏监听/对账/换肤/主题/AI/权限——还没做，保持原版外观 +「该功能暂未适配」，不写假开关）：
  1. **「提醒（分钟，逗号分隔，最多 3 条）」** 输入框（TextInput）：按 Android 的解析规则 `split(',', '，', ' ', '、')` → `>0` 整数 → 去重 → 取前 3 → 空则退回 `1440,60`；写 Android 同名键 `remind_list`（`Prefs.KEY_REMIND_LIST`）。`CalendarStore.readRemindMinutes()` 改读该键并用同一解析（默认 `1440,60`），新建/改已有事件写 `reminderTime` 时使用它。
  2. **「显示今天进度条」** 复选框：可点击切换；写 `day_progress_visible`（Android `Prefs.KEY_DAY_PROGRESS` 同名，默认 true）；首页 `Index.groupHeader` 今天的进度条按它显示/隐藏；`leaveSettings()` 回首页重读该偏好。
- 设置页「保存」按钮：改为 `saveSettings()` —— 校验/规范化提醒文本 → 写 `remind_list`/`day_progress_visible` → `flush` → toast（**缩短的诚实版**：`设置已保存（提醒：1440 / 60 分钟前）`；Android 原版还会带「30 分钟对账一次」那段，对账引擎未做，不能这样写）→ 返回首页（对齐 Android `finish()`）。重新进设置：展开态回到全收起、滚动回顶（`handleNav` 原有逻辑）。
- **真机已验（MatePad 11.5，API26，evidence 110–130）**：① 基线首页「今天」标题右侧有进度条（110，裁剪 `_crop_110.png`）；② 设置→外观→取消勾「显示今天进度条」（114）→ 保存 toast「设置已保存（提醒：1440 / 60 分钟前）」→ 回首页「今天」右侧进度条消失（115，裁剪 `_crop_115.png` 对比）；③ 重进设置同位置复选框为未勾（116）；④ 日历组展开显示提醒输入 `1440,60`（117）；⑤ 输入追加 `,30,5` 得 `1440,60,30,5`（118）→ 保存 toast「提醒：1440 / 60 / 30 分钟前」（121：前 3 条规范化为 `1440,60,30`）；⑥ 重进设置显示 `1440,60,30`（122）→ 长按全选改回 `1440,60` → 保存 toast「提醒：1440 / 60 分钟前」（126）；⑦ 重开外观勾回「显示今天进度条」→ 保存 → 首页进度条恢复（127）；⑧ **杀进程重启**后开设置：提醒仍是 `1440,60`（129，`day_progress_visible` 为 true 的读取也走同一保存/加载）；⑨ 测试待办 282 删除，`getEvents count=0`（130 首页干净）。
- **未做/未验**：空输入→退默认（代码有，未真机点）；保存失败/写偏好失败的失败路径（代码 try/catch → toast「保存失败，请再试一次」）；`shotWatchEnabled`、`reconcile*`、目标日历、AI 开关、主题/明暗/进度条样式、更新、权限按钮等全部未接线；toast 不是逐字原版（少了对账那段）。**不是全量 1:1**；本轮没有独立审查（改动小、风险低，按高风险清单不属同步/迁移类）。
- 产物：`harmony/evidence/110–129/130`、构建日志 `harmony/build_settings_real1.log`（BUILD SUCCESSFUL）、unsigned 389,763 B sha256 `8A63A1B6…`、signed 428,801 B sha256 `A15E3FEB…`。

## 五-E、「关于 Bellnote」页（2026-12-17 17:45，新）
- 蓝本：`AboutActivity.kt` + `activity_about.xml` + `themes.xml`（AboutRow/AboutKey/AboutValue/AboutDivider/BtnPrimary/BtnTonal/HintText）+ `strings.xml` about_*；新增 `entry/src/main/ets/pages/AboutPage.ets`。从设置「版本信息 → 关于 Bellnote」进入（原入口从 toast 改为跳页）；返回箭头/系统返回回 `设置`（保留设置页展开态与滚动，因为 uiState 还在），设置再返回回首页。
- 内容（逐项按 XML）：深色 ActionBar `←` +「关于 Bellnote」20 bold 白；Scroll；64vp `app_icon` 居中；`Bellnote` 22 bold；`版本 3.22.0 (32200)` 12 secondary；`截图、一句话，就能记进日历` 12 letterSpacing .02；白卡（radius15、1dp stroke、padding LR18 T/B4）5 行高 50：版本→`3.22.0 (32200)`、开发者→`Mentos`、反馈入口→`https://github.com/Mentos0111/bellnote/issues`（PRIMARY 色、可点）、项目主页→`github.com/Mentos0111/bellnote`（PRIMARY 色、可点）、开源协议→`MIT License`，行间 1dp divider；隐私说明 12 secondary 行距 5；主按钮「反馈问题（附诊断包）」18 上距；提示「版本、机型、设置和运行信息，自动打成一个包」6 上距；tonal 按钮「在 GitHub 上查看」10 上距；版权 `© 2026 Mentos · 保留所有权利` 11 secondary 居中 26 上距。
- 交互：反馈入口行 / 项目主页行 / 「在 GitHub 上查看」→ `UIAbilityContext.openLink(url)`（repo/issue URL）；openFeedback 失败时 `pasteboard` 复制 URL + 原版文案 toast「没装浏览器，链接已复制：…」；openRepo 失败 toast URL。**「反馈问题（附诊断包）」原版进 `FeedbackActivity`（未做）→ 保留原按钮原文案，点按 toast「该功能暂未适配」**（134）。没自创页面。
- **真机已验**：设置→版本信息展开（131）→点「关于 Bellnote」→ About 顶图（132 顶部：图标/名/版本/tagline/5 行信息卡/隐私说明/按钮）→ 下滑到底（133：GitHub 按钮、© 2026 Mentos）→ 点「反馈问题」得 toast 未适配（134）→ 返回箭头回设置且版本信息仍展开、滚动位置保持（135）→ 系统返回回首页（136）。**未验**：openLink 真的拉起浏览器/剪贴板回退（未点、怕跳走）、两次点以上交互、像素级同 Android 并排（未做）；版本号 `3.22.0 (32200)` 是写死（和 AppScope 一致，后续升版要同步改）；长网址按 Ellipsis 末尾截断（Android 是 MIDDLE 截断，小差异）。
- 产物：`AboutPage.ets`、`Index.ets`+`SettingsPage.ets` 路由/入口改动、evidence 131–136；构建 `build_about1.log` BUILD SUCCESSFUL；unsigned 421,913 B sha256 `81FFBE9B…`、signed 462,966 B sha256 `3E272EBC…`。

## 五-F、「隐私政策」页 + 提醒打通（本人选 A，2026-12-17 17:50）
- **隐私政策页**：新增 `entry/src/main/ets/model/PrivacyText.ets`（`PRIVACY_BODY` 逐字从 Android `util/PrivacyText.kt` 的 BODY 提取，3517 字，未改字）与 `entry/src/main/ets/pages/PrivacyPage.ets`（`activity_privacy.xml` + `PrivacyActivity.kt`）：深色 ActionBar「Bellnote」+ ←（PrivacyActivity 没另设 title，沿用应用名；左箭头是本实现补的返回入口）；内容：`隐私政策` 24 bold、`最后更新：2026-11-12`（**照 activity_privacy.xml 的静态字**；Activity 实际没把常量写到 tvUpdated）、中间可滚动的 14sp 正文（行高约 25）、底部固定按钮「我知道了」→ 回设置。设置 → 诊断与帮助 → 隐私政策 由 toast 改为真跳页；返回箭头/系统返回/「我知道了」都回设置（展开态与滚动保留，uiState 还在）。首次同意弹窗那条路（「同意并继续」）仍没做（Onboarding 未做）。
- **真机已验**：设置→诊断与帮助展开（137）→ 点「隐私政策」→ 顶部（138：标题、最后更新、正文、按钮）→ 滚动到底（139）→ 点「我知道了」→ 回设置（140）→ 系统返回回首页。**未验**：像素并排；无「同意并继续」模式。
- **提醒打通（本人选 A：给系统「日历」开通知）**：用 hdc 操作平板 设置 → 搜索「通知」→ 通知和状态栏 → 应用列表滚到「日历」→ 打开开关（原「已关闭通知」→ 开启，截图 144–148）。然后重新在 Bellnote 建一条「明天17:50 通知回归2」（开始 2026-12-18 17:50，`reminderTime=[1440,60]`，今天 17:50 = 24h 前的那条提醒），到点截到系统日历的横幅「通知回归2 · 明天 17:50-18:05 · 不再提醒 / 稍后提醒」（`155_reminder_banner_5.jpeg`）。17:48 那次（`149`/`150`）因为截图晚于横幅消失（日志 17:48:00 已有 `com.huawei.hmos.calendar_REMINDER_AGENT_283`、`BannerNotificationView --> banner onAppear`）只留下日志证据；17:50 这次有横幅截图。**→ 走日历事件 `reminderTime` 的「双提醒」现在能真实弹出（条件：系统日历通知开着，本人已开）。** 之前“提醒未通”的结论更新为：已通（用系统日历通知，需要该开关）。
- 小插曲（不算产品问题）：为看通知栏从屏幕顶往下滑，触发了系统的悬浮窗模式；`aa force-stop` 后 `aa start` 恢复全屏，之后正常。不要再从顶部边缘下滑当“通知栏”。
- 产物：`PrivacyText.ets`、`PrivacyPage.ets`、路由改动、evidence 137–156；构建 `build_privacy1.log` BUILD SUCCESSFUL；unsigned 447,054 B sha256 `09814C28…`、signed 486,817 B sha256 `5C4803BF…`；两个测试事件 283/284 已删，`getEvents count=0`（156 首页干净）。

## 五-G、「全部日程」页（2026-12-17 17:55，新）
- 蓝本：`AllEventsActivity.kt` + `AllEventsAdapter.kt` + `activity_all_events.xml` + `item_all_event.xml` + `item_day_header.xml` + `TimeFormat.monthDay/dayLabel` + strings `all_events_*`。新增 `pages/AllEventsPage.ets`；`CalendarStore` 新增 `loadAllCalendarEvents(ctx, from, to)`（`getCalendarManager().getAllCalendars()` 逐本 `getEvents(filterByTime(from,to), keys)`；`getAccount().displayName` 作日历名；时间段 `now-7天 … now+120天`；按开始时间排序；任何一次读失败 → ok=false）、`AllEventInfo`、`deleteAccessibleEvent(ctx,id)`（遍历 getAllCalendars 按 id 删）。抽屉「全部日程」由 toast 改为真跳页。
- 页面：ActionBar ← +「全部日程」；内容 L/R14 top12；summary 13 secondary（加载「正在读取手机日历…」/「共 N 条 · …」/ 失败「读取日历失败，请稍后重试」）；空态「这段时间没有日程」14 secondary 居中；按天分组（标题 `今天/明天/后天/M 月 d 日 周X` 11 secondary 字距 .08、padding L4 T20 B8）；卡片（SURFACE、radius15、1dp stroke、padding14、下距10）：标题 16 bold（空→「（无标题）」）、时间 13 PRIMARY `MM-dd HH:mm · N 分钟` 或 `全天`、来源 12 secondary `Bellnote · <日历名>`（非本应用事件 `<日历名> · <日历名>`）。
- 交互：点卡片 `ActionSheet.show`：`编辑`（复用 Index 编辑页；`editReturnScreen='allEvents'`，取消/返回/保存后回全部日程并重读）、`删除`（AlertDialog 标题「删除日程」、正文「删除「…」？手机日历里的这条会被删掉。」、取消/删除 → `deleteAccessibleEvent` → toast 已删除/删除失败 → reload）。非本应用事件多一项「纳入 Bellnote 管理」→ 依赖本地账本未移植 → 保留选项、点按 toast「该功能暂未适配」（本轮没造出非本应用事件，未真机看到这一项）。
- **真机已验**（evidence 157–164，hilog `loadAllCalendarEvents count=… calendars=1`）：抽屉→全部日程 空态「共 0 条 · 来自 Bellnote 可访问的日历」+「这段时间没有日程」（157）；回首页快速记「明天15:00 全部日程自测」→ 保存 → 再进全部日程：「共 1 条 …」/「明天」/卡片「全部日程自测 / 12-18 15:00 · 15 分钟 / Bellnote · Phone」（158）；点卡片 → ActionSheet「编辑 / 删除」（159，自己的事件没有“纳入”）；点编辑 → 进入编辑页（160，宽屏左右分栏）、返回 → 回全部日程（161）；点删除 → 确认弹窗（162）→ 删除 → hilog `deleteAccessibleEvent id=285`、`loadAllCalendarEvents count=0 calendars=1`、页面回空态（163）→ 返回箭头回首页（164）。
- **平台差异（诚实写）**：Harmony `getAllCalendars()` 只返回本应用可访问的日历（日志 `calendars=1`，日历名显示 `Phone`）；读不到别家账号/订阅日历。所以 summary 改成「来自 Bellnote 可访问的日历」（Android 原文「来自手机所有日历」）；空态/卡片/弹窗文案照原版。**未做/未验**：纳入管理；非本应用事件；全天事件；长列表滚动；从全部日程编辑保存（路径已写、只验了返回）；其他日历删除；像素并排。本轮纯读列表+删除/复用编辑，不属高风险数据审查类（没有账本迁移/同步）。
- 产物：`AllEventsPage.ets`、`CalendarStore.ets` 新函数、`Index.ets` 路由/返回、evidence 157–164；构建 `build_alle1.log` BUILD SUCCESSFUL；unsigned 500,799 B sha256 `3F716765…`、signed 540,589 B sha256 `D8F59773…`；最终首页干净、日历 `getEvents count=0`。

## 五-H、设置页「检查更新」手动检查（2026-12-17 18:00）
- 按 `UpdateCenter.manualCheck` / `UpdateChecker` 实现 `SettingsPage.checkUpdate()`：`@kit.NetworkKit` http GET `https://gitee.com/Mentos0111/bellnote/releases/download/latest/version.json`（公开 GET、`User-Agent: Bellnote/3.22.0`、8s 超时、不带设备信息/Key）；先 toast「正在检查更新…」；失败 toast 原版「没查到更新信息：可能是网络没通，或服务器暂时没响应。过会儿再试。」；`versionCode <= 32200` → toast「已是最新版（3.22.0）」（版本号由当前定值 3.22.0/32200）；有新版 → AlertDialog「发现新版本」副标题 `3.22.0 → 新版本（可以用新版了）` + `prettifyNotes(notes)`（去掉 Markdown 标记、`- `→`· `），按钮 去下载（`openLink(downloadUrl)`）/ 以后再说。`module.json5` 增加 `ohos.permission.INTERNET`（system_grant）。设置→版本信息→检查更新 由 toast 改真调用。
- **真机已验**：设置→版本信息展开→点「检查更新」→ 约 0.4s 后截到 toast「已是最新版（3.22.0）」（165）；同时页面仍在版本信息展开。**未验**：fetch 失败提示、有新版弹窗（现在远程=3.22.0 没有新版可测，没造假数据）、去下载打开浏览器、`以后再说`、`prettifyNotes` 用真数据。**没做**：每次打开自动查一次（版本提示里的那句「每次打开 App 会自动查一次」目前仍不成立）、「更新完弹更新日志」、启动时 new version 卡片；这些留给后面的更新中心整页/启动流程。
- 产物：`SettingsPage.ets` 检查更新、`module.json5` INTERNET、evidence 165–166；构建 `build_update1.log` BUILD SUCCESSFUL。HAP 指纹见回执。

## 五-I、启动时自动检查更新（2026-12-17 18:05，新）
- 按 `UpdateCenter.onAppStart` 的 checkInBackground/maybePromptNewVersion：`Index.aboutToAppear()` 里调 `autoCheckUpdate()` —— 读 Preferences `run_version_code` 并写回当前 32200；静默 http GET 同一个 Gitee version.json（8s 超时、UA Bellnote/3.22.0）；失败只记 hilog；成功把 `update_latest_code/name/notes/url/checked_at` 存入 Preferences；`versionCode <= 32200` 不弹；有新版且 `update_dismissed_code != 新 versionCode` 才弹「发现新版本」/`3.22.0 → 新版（可以用新版了）`/notes/「去下载」/「以后再说」（记 dismissed）。**没做**：刚更新完弹更新日志（run_version_code 变了的那段 maybeShowChangelog 没做）。复用设置页的手动检查逻辑但代码是两份（未抽公版）。
- **真机已验**：装新包、force-stop、冷启动后 hilog `BellnoteUpdate: auto check latestCode=32200 lastRun=0`（17:58:57）→ 自动检查真的跑了；远程=当前版本，所以没弹窗（符合原版：已是最新不打扰）。
- **未验**：有新版时启动弹窗/去下载/以后再说/失败分支（远程现在不是新版，无法真机造）；`update_latest_*` 写入后的读取（本轮没人读这些键）。截图无（自动检查静默）；证据是上句 hilog。
- 产物：`Index.ets`（autoCheckUpdate 等）、evidence 无新图（hilog 证据见本段）；构建 `build_update2.log` BUILD SUCCESSFUL；unsigned 520,068 B sha256 `EE5D1D75…`、signed 561,508 B sha256 `40CB4F5C…`。

## 五-J、外观「进度条」样式：整卡铺色 / 条状进度条（2026-12-17 18:05）
- 按 Android `Prefs.endedStyle`（键 `ended_style`，默认 `wash`；另一值 `bar`）、`SettingsActivity.setupEndedStyleSpinner`（**选完立即生效、不等保存**）、`TodoAdapter.bindProgress/styleProgressLook`：
  - 设置页「外观 → 进度条」由静态 spinner 改为可点：ActionSheet 两项「整卡铺色」「条状进度条」，选中即写 Preferences `ended_style`（不 toast）。
  - 首页按 `endedStyle`：`bar` 时去掉整卡铺色层（linearGradient 全透明），卡片底部画 3vp 进度条（宽=进度百分比；未结束 PRIMARY 0.95、已结束 MUTED 0.55）；已结束时进度文字显示「已结束」（wash 时仍不显示）；` wash` 原样。
  - `Index` 新增 `@State endedStyle`，`loadTodos` 读 `ended_style`；`leaveSettings → reloadDisplayPrefs` 也重读；`isWide` 分栏同样生效。保存的 `day_progress_visible`/`remind_list` 不受影响。
- **真机已验**（evidence 167–173）：快速记「今天HH:mm 样式自测」（进行中）→ 首页 wash 基线（167）；设置→外观→点「进度条」→ ActionSheet 两项（168）→ 选「条状进度条」→ 设置页显示「条状进度条」（169）→ 返回首页：卡片整卡铺色消失、底部出现黑色进度条、文字「进行中 · 还剩 8 分钟」（170）；重开设置→选回「整卡铺色」→ 恢复（171/172）→ 删除测试待办 286 → `getEvents count=0`（173 干净首页）。
- **补充返验（2026-12-17 18:03，evidence 174–177）**：另一条已结束测试待办（今天 17:00，15 分）① wash 下：今天组进度条涂满、卡片整卡灰铺色、无「已结束」字（174）；② 切条状进度条后：卡片恢复白底、底部 3vp 灰线、进度文字「已结束」（175）；③ force-stop 重启后仍条状 + 「已结束」（176，`ended_style` 重启保留已验）；④ 切回 wash 后删除测试待办 287，`getEvents count=0`（177 干净首页）。**未验/未做**：像素并排；其余外观项（配色主题/明暗）没做。
- 产物：`SettingsPage.ets`（endedStyle state/load/chooseEndedStyle/applyEndedStyle/endedStyleSpinner）、`Index.ets`（endedStyle/washStart/barEnded/bar 渲染）、evidence 167–173；构建 `build_style1.log` BUILD SUCCESSFUL；unsigned ``、signed `+signed`。

## 五-K、刚更新完弹更新日志（2026-12-17 18:05，新）
- 按 `UpdateCenter.maybeShowChangelog`：`Index.autoCheckUpdate()` 读到 Preferences `run_version_code`（上次运行版本）后，若 `lastCode>0 && 32200>lastCode` → 延后 600ms `AlertDialog.show`「已更新到 3.22.0」/「这一版更新了什么」+ `autoUpdateNotes(CHANGELOG_3220)` + 「知道了」；随后把 `run_version_code` 写回 32200。新增 `model/Changelog.ets`：`CHANGELOG_3220` 为根 `CHANGELOG.md` 的 `## [3.22.0]` 小节原文（580 字节，脚本原样提取）。**延迟 600ms 是实机踩坑**：在 aboutToAppear 异步链里立刻 `AlertDialog.show` 弹不出来（18:04 第一次模拟 lastRun=32109 但无弹窗）。
- **真机验证方式**：force-stop 后把平板 Preferences `bellnote_harmony` 用 hdc 拉出来，把 `run_version_code` 由 32200 改成 32109（模拟“从 3.21.9 升上来”），`hdc file send` 回去，再启动。结果：弹窗「已更新到 3.22.0 / 这一版更新了什么 / 新增… / 更正… / 知道了」（evidence 179）；hilog `BellnoteUpdate auto check latestCode=32200 lastRun=32109`；点「知道了」后 dialog 关闭（180），Preferences `run_version_code` 回到 32200（实测 pull 出来），下次启动不再弹。**不是真实升级流程，只是模拟上次运行版本号；原安卓版升级到这里的路径没以真升级验。**
- **已知差异**：ArkUI AlertDialog 的正文一屏放不下时底部被截（179 可见最后一段被「知道了」按钮挡/截断；安卓是可滚动的 dialog_update 自定义布局）。未做滚动正文对话框。副标题与正文合并进 message 文本。**未验**：点「知道了」之外（无其他按钮）；长文滚动（没做）。
- 产物：`model/Changelog.ets`、`Index.ets` 启动更新日志、evidence 178–180；构建 `build_ulog2.log` BUILD SUCCESSFUL；unsigned 534,555 B sha256 `A68B247C…`、signed 571,436 B sha256 `AC184591…`。

## 五-L、「运行体检」页（2026-12-17 18:14，新）
- 蓝本：`app/src/main/java/com/bellnote/ui/HealthActivity.kt`、`service/HealthInspector.kt`、`data/HealthCheck.kt`、`data/StatusLines.kt`、`util/DeviceVendor.kt`、`util/TimeFormat.kt`、`res/layout/activity_health.xml`、`item_health.xml`、themes/colors/drawables（`bg_card`/`dot_*`/`bg_button_primary`/`bg_button_tonal`/`BtnPrimary`/`BtnTonal`）。新增 `entry/src/main/ets/pages/HealthPage.ets`；`Index.ets` 路由（设置「诊断与帮助 → 运行体检」与首页健康 chip 都进 `screen='health'`），`SettingsPage.ets` 加 `onOpenHealth`，`UiState.ets` 记 `healthFromSettings`（旋转/重建后仍知道返回哪）。
- 页面（按 XML）：深色 ActionBar `←` +「运行体检」20 bold 白（56 高 `#0E1110`）；页面底 `#F7F7F6`、Scroll 左右 20 上 10 下 28；summary 白卡（radius15、1dp `#E6EDEB`、padding 18）：9vp 圆点 + 17 bold 标题 + 说明 12（行高 20）；item 卡（白/radius15/描边/padding16/下距10）：8vp 圆点 + 15 bold 名称 + 右侧 11 状态（正常/可优化/需要处理/无法判定），详情 12 行高 18；状态不是「正常」且动作存在时右下出现 38 高、minWidth 96、13 bold 的 tonal 按钮（`去处理日历`/`去设置`/`去开启`）；「最近状态」卡（padding16、标题 13 bold、三行 12 行高 20）；「重新检测」主按钮（高 44、radius18、`#1F2321`、白 16 bold、上距 20）；底部居中 11 灰字「检测于 yyyy-MM-dd HH:mm　·　华为」（厂商取系统 `deviceInfo`，映射同 Android `DeviceVendor.label`）。
- 检查项（只做鸿蒙官方 API 能真实判定的，顺序/原文案对齐 `HealthInspector.inspect` 普通模式）：
  1) **日历权限** — `abilityAccessCtrl.checkAccessToken` 读 `READ_CALENDAR`/`WRITE_CALENDAR`（不弹权限框）：都有→`正常`「已授权读写日历」；只给写→`可优化`「只有写入权限：写待办、按账本删还行；列表/对账/改期要开「读取日历」」；否则→`需要处理`「没有日历权限：待办写不进去」。读授权状态抛错→`无法判定`「读取日历权限状态失败，请稍后重新检测」。
  2) **目标日历** — 仅在有读写权限时查 `calendarManager.getCalendar()`/`getAllCalendars()`：`id>0`→`正常`「能写入日历（id=1）」；确认无日历→`可优化`「还没有可写的日历：在设置里点「创建本地日历」」；接口抛错→`无法判定`「读取目标日历失败，请稍后重新检测」。
  3) **通知权限** — `notificationManager.isNotificationEnabled()`：开→`正常`「能发提醒通知；要弹窗还得在系统里开「横幅通知 / 重要程度」」；关→`可优化`「没允许通知：App 自己的提醒发不出来（日历事件仍由日历 App 提醒）」；读抛错→`无法判定`「读取通知权限状态失败，请稍后重新检测」。
- 总览照 `HealthCheck.indicator/pending` 取最严重（OK0 < UNKNOWN1 < WARN2 < BAD3）：BAD→「有 N 项需要处理」；WARN→「一切可用，N 项可优化」；OK→「一切正常」；说明为「{最严重项 label}：{detail}」。**诚实偏离**：只有 UNKNOWN 时 Android 的 else 会落「一切正常」，本页改成「有 N 项无法判定」并把读失败项显示为「无法判定」，不把读失败当正常。空态代码：`正在检测…`（Kotlin render 的 loading 文案；XML 静态初值是「检测中…」）+「点下面「重新检测」，几秒出结果」；空态没有抓到真机截图。
- **缺的检查项（不显示、未仿造「正常」）**：截屏服务（无障碍）、云端模型、本地模型、自动补查、后台（电池白名单）、自启动——鸿蒙没有对应公开能力，或本项目尚未实现（Android 的 ntfy 关着时本来也隐藏后三项）。有日历权限时页面共 3 条（日历权限/目标日历/通知权限），无权限时 2 条（日历权限/通知权限，对齐 Android 不查目标日历）。
- 「最近状态」：照 `StatusLines.recent` 读同名 Preference 键（`reconcile_last_at`/`reconcile_last_summary`/`ntfy_enabled`/`catchup_last_at`/`catchup_last_summary`/`ignored_notices`），当前这些键都没写→三行默认文案（`还没跑过对账，点抽屉里「对账」看清单和日历差在哪` / `补查：ntfy 模式关着（打开后才会去服务器拉消息）` / `最近没有写失败的推送`）。这是真实默认状态（对账/ntfy 引擎尚未移植），不是体检三项之一，不计入状态灯。
- 交互：`重新检测` 真跑 `inspectHealth`，写 `health_cache`/`health_cached_at`（与 Android 同名）并刷新时间；进页先显示缓存再用真实结果覆盖。动作按钮（CALENDAR/SETTINGS）都跳 App 设置页（对齐 Kotlin `openAction` 的 `startActivity(SettingsActivity)`，新进设置 8 组全收起、滚动回顶）。返回箭头/系统返回：从设置进→回设置（保留展开态与滚动）；从首页 chip 进→回首页。**没做**：点条目弹「怎么处理」AlertDialog（Android `showHowTo`）及其中「去开启」；系统通知页/权限页跳转；首页 health chip 的文字/圆点仍是原来的静态「1 项可优化」，没接真实体检结果（只接了点击进页）。
- **真机暴露并修掉的 bug**：ForEach 只用 `item.id` 当 key，进页先显示缓存（上次全正常）再「重新检测」换成新结果时，summary 更新了但 item 卡仍是旧状态（通知权限卡还是「正常」）；key 改成 `id|status|detail` 后正确刷新（189/191/192 复验）。这个 bug 是临时模拟开关测出来的。
- **真机已验**（MatePad 11.5 / API26，宽屏 2456×1600，evidence 181–194，hilog tag `BellnoteHealth`）：
  - 构建/安装：`harmony/build_health_final.log` BUILD SUCCESSFUL；unsigned 606,272 B SHA-256 `BA31C5DD44CA31EE07A34FB7B3252B2CF80C9A2B152978B453AF7E5B815954A4`；signed 641,815 B `B78638D9EBA9ECC807E5A01780120630C85020258A7A47839323048DAFE597C2`；`verify-app success`、`install bundle successfully`；最终设备装的是删掉临时模拟开关后的干净包。
  - 首页 chip → 体检页（181）：真实读到「日历权限 正常 已授权读写日历」「目标日历 正常 能写入日历（id=1）」「通知权限 正常 能发提醒通知…」、总览「一切正常」；hilog `health checked count=3`（18:10:19）。点「重新检测」共 3 次，hilog 18:10:34 / 18:11:07 各一条；182 显示「检测于 2026-12-17 18:11」。箭头返回首页（183）。
  - 设置路径：抽屉→设置→展开「诊断与帮助」（184）→ 点「运行体检」进页（185）→ 返回回设置且「诊断与帮助」仍展开、滚动位置保持（186）→ 再返回首页（187）。系统返回从体检回首页（188，dump 验证；截图是返回后的首页）。
  - 失败/未知 UI 分支（**临时模拟开关 `__tmp_health_sim`，不是真的关系统权限**；仅验证分支用：`applyTmpHarness` 已从源码删除、grep 0，测试键已从 Preferences 清掉并重装干净包）：189 通知关闭态→标题「一切可用，1 项可优化」、通知权限「可优化」+「去设置」按钮；190 点「去设置」→真的进设置页（8 组全收起/顶部）；191 日历拒绝态→「有 1 项需要处理」、日历权限「需要处理」+「去处理日历」、目标日历不再显示（对齐 Android）、通知权限仍正常；192 读失败→「有 1 项无法判定」、通知权限「无法判定」且没有动作按钮。之后干净包重开体检（193）恢复真实「一切正常」，返回首页（194）；Preferences 无 `__tmp_health_sim`，`health_cache` 全是 status 0。本轮没有新建/修改任何日历待办（未造测试数据，测试数据为零）。
- **未验/没做**：真去系统设置关掉日历权限/通知再进体检看 WARN/BAD（只用临时开关验过 UI 分支，真实 `checkAccessToken`/`isNotificationEnabled` 返回拒绝或抛错的分支未触发）；空态「正在检测…」「还没检测过」没截图；点条目弹窗未做；与 Android 3.22.0 的像素级并排量测未做；首页 chip 文字未接真实结果；横竖旋转未在本页专门验（`healthFromSettings` 已用 uiState 兜底）。

## 五-M、「日历对账」页 + 本地账本底座（2026-12-17 18:30，第 12 轮，新）
- 蓝本：`ReconcileActivity.kt` + `activity_reconcile.xml` + `DiffAdapter.kt` + `item_diff.xml` + `Reconciler.kt` + `ReconcileRunner.kt` + `TodoStore.kt`（本地账本）/ `TodoSpec` / `TitleKey` / `TimeFormat.full` / strings（`title_reconcile`=「日历对账」、`btn_reconcile_*`）+ `bg_button_tonal` / `bg_card`。
- **先补的缺口：本地账本**（`data/TodoLedger.ets` + `model/ReconcileModel.ets` 的 `LedgerEntry`）。鸿蒙此前「待办就是系统日历本身」，没有另一份「清单」可对；本轮在 Preferences `bellnote_harmony` 里加 JSON 键 `todo_ledger`：`[{id,title,startMillis,durationMinutes,note,repeat,eventId,source,createdAt,updatedAt}]`（字段对齐 TodoSpec + 系统日历事件 id 的字符串 + 本机账本 id；`source`=manual/baseline/reconcile）。另用 Android 同名键：`reconcile_baseline_done`、`reconcile_last_at`、`reconcile_last_summary`（HealthPage「最近状态」因而能读到真实上次对账）。
  - **首次对账基线**（`reconcile_baseline_done=false`）：照 `Reconciler.importBaselineIfNeeded`，把日历里现有本应用待办按 `source='baseline'` 收进账本（按 eventId 已在账本的不重复导），再置位；账本里之前 App 内新建的条目不会重复。读账本失败不算「首次」、不导入、不置位。
  - **增/改/删同步账本**：`Index.saveEditInner` 新建成功后 `recordLedgerNew`（对齐 `TodoStore.record`：同 eventId 或「同标题+同时间且未绑事件」的行视为同一条），编辑已有成功后 `ledgerAfterUpdate(oldEventId,item,newId)`（对齐 `updateByEventId`，跟到更新重建后的新 eventId）；`Index.deleteTodoInner` 与 `AllEventsPage.deleteEvent` 成功后 `ledgerRemoveByEventId`（对齐 `markDeletedByEventIds`）；旧 Preferences `todos` 迁移成功也记账。**保守偏离**：同标题+同时间但已绑别的 eventId 的账本行不覆盖（Android 会并成一行），两个合法重复事件各留一行。
  - **与 Android 的差异（诚实写）**：鸿蒙未做跨设备同步 → 账本不存墓碑行/同步版本，删除直接移除账本行；`pendingSyncIds` 恒空集；没有「同步拒绝」预检（B1/M1 对应的 SyncWriteGuard 在鸿蒙不存在）。
- **对账引擎** `data/ReconcileEngine.ets`：`runReconcile` = `loadCalendarTodos`（`ok=false` → `error='calendar'`，绝不当作日历空）→ `loadLedger`（读/解析失败返回 null → `error='ledger'`，不当空账本去基线/修复）→ 首次基线导入 → `compare`（`model/ReconcileModel.ets` 逐行照 `Reconciler.compare`：第一轮 eventId 精确配对；第二轮 标题+开始时间；第三轮 仅标题相同 → 不一致（「日历里是 …，清单是 …」）；eventId>0 且没配上 → 删；否则 → 缺；没用上的日历事件 → 多；`sameTitle` 照 `TitleKey`、`describeChange` 文案照 Android（时间 `MM-dd HH:mm → MM-dd HH:mm`、时长、重复、标题「日历里的标题」））→ 写 `reconcile_last_*`。修复 `applyMissing/applyExtra/applyChanged/applyRemoved` 真实执行：add/delete/update 系统日历 + 回写账本 eventId（update 重建后跟新 id）/ 移除账本行；逐个成功才计数，失败返回 -1。
- **页面** `pages/ReconcilePage.ets`（按 XML）：深色 ActionBar `←`+「日历对账」；白卡 summary `清单 N 条 · 日历 M 条`（16 bold）+ detail 13 灰（`一致 ✅ 没有发现差异` / `差异：缺 N · 已删 N · 多 N · 不一致 N` / 基线提示 `首次对账：已把日历里现有 N 条待办收进本地清单当基线` / `刚对完 · yyyy-MM-dd HH:mm`）；`重新对账` tonal 按钮（通栏 44 高、radius16、描边）；差异卡：4 色徽章（缺 `#D93025`、多 `#EF8F32`、改 `#1F2321`、删 `#8A8A8A`，白字 12 bold、radius4、padding L/R7 T1 B2）+ 标题 15 bold 单行截断 + 时间 13 同色 + 原因 13 灰，卡白/radius15/描边/padding14/下距8；空态 `日历和待办清单完全对得上，不用管` 居中 14 灰；缺权限态 `读不到日历` / `先给日历读写权限，再回来对账` / `缺少日历权限`（清空差异、4 个按钮全灰，`hasCalendarAccess` 用 `abilityAccessCtrl.checkAccessToken` 只查不弹框）；底部 3 个均分 tonal 按钮（`补齐缺失` `清理多余` `修正不一致`，12sp）+ 通栏 `清掉已删`。按钮按差异类型有才亮、busy 全灰；点击后 toast **`已补齐 N 条` / `已清理 N 条` / `已修正 N 条` / `已从清单移除 N 条`**（按钮文案与 toast 词按 Android 两套原文，第一版曾把按钮词误当 toast 词，18:23 修正后重验）。
  - **入口**：抽屉「对账」→ 返回回首页；设置 → 日历与同步 →「立即对账」→ 进对账页（原 `tonalButton` 未适配 → 改 `tonalButtonOpen(...,'reconcile')` + `SettingsPage.onOpenReconcile`），返回回设置（保留展开态/滚动，`UiState.reconcileFromSettings` 兜旋转/重建）；系统返回同。离开对账会重读日历刷新首页 `todos`（读失败保留旧列表）。
  - **保守偏离**：Android 读失败沿用旧报告/旧按钮，这里读失败会清空差异并把 4 个修复按钮置灰（不拿旧列表去修），也不再显示旧的空态文字；账本读失败文案是新的「对账失败：读账本出错了，稍后再点一次」（Android 无此失败）；修复失败 toast 用「{label} 失败：没有改完，稍后再点一次」（Android 是「日历拒绝了操作」，鸿蒙 -1 来自账本读写失败，不硬说日历拒绝）；未用 `.enabled(false)`（ArkUI 禁用态会把圆角按钮画成直角，与本 App 其它 tonal 按钮不一致）而用 opacity + onClick 守卫。
- **真机已验**（MatePad 11.5 / API26，2456×1600 宽屏布局，evidence 195–226，hilog tag `BellnoteReconcile` / `BellnoteLedger`）：
  - 安装后首次进对账（空）：`清单 0 条 · 日历 0 条` + `一致 ✅` + 空态（195）；App 新建「对账自测A」→ `addEvent id=288`，账本记 `eventId=288` → 对账 `local=1 calendar=1 diffs=0`（196）。
  - **首次对账基线导入**：force-stop 后 hdc 拉 Preferences，删掉 `todo_ledger` 与 `reconcile_baseline_done` 推回（模拟老用户第一次打开对账，当时日历里有真实事件 288）；再进对账 → 页面多一行 `首次对账：已把日历里现有 1 条待办收进本地清单当基线`（197）；hilog `baseline imported=1`、`reconcile local=1 calendar=1 diffs=0 imported=1`；拉回 Preferences 看到 `source=baseline` 行。
  - App 再新建「对账多出B」→ `addEvent id=289`，账本 2 行；然后 **用 hdc 改平板 Preferences 的 `todo_ledger`**（真实账本数据，不是开关）造四类差异：把 id1 标题改成「对账自测A-账本改」→ 改；删掉 id2 的账本行 → 日历有账本没有 → 多；加 id3「对账补缺C」`eventId=""` → 缺；加 id4「对账已删D」`eventId="999999"` → 删。进对账 → `清单 3 条 · 日历 2 条`、`差异：缺 1 · 已删 1 · 多 1 · 不一致 1`，四张卡四色徽章与原因（改：`标题「对账自测A」`；缺：`日历里没有这条`；删：`之前写进过日历，现在日历里没有了`；多：`本地清单里没有这条`）（198，第四张卡在列表可视区外需滚）。
  - **四个修复动作逐个真机点**（每步按钮提示与重新对账后的报告）：① 补齐缺失 → toast `已补齐 1 条`、hilog `addEvent id=290` + `applyMissing done=1` → `清单 3 条 · 日历 3 条`、差异 3（199 为旧文案包，修正后的最终 toast 证据见 219）；② 修正不一致 → toast `已修正 1 条`、hilog `updateEvent id=288` 后 `recreated event new=291 for old=288` + `applyChanged done=1`，账本 id1 `eventId` 跟到 291、标题已是账本那份 → 差异 2（201、202）；③ 清理多余 → toast `已清理 1 条`、hilog `deleteEvent id=289` + `applyExtra done=1` → 差异 1（203、204）；④ 清掉已删 → toast `已从清单移除 1 条`、hilog `applyRemoved done=1` → `清单 2 条 · 日历 2 条`、`一致 ✅`、空态（205、206）。最终 `reconcile local=2 calendar=2 diffs=0`。**（四类差异与四个修复均为真实日历写入/删除/修改，不是假报告。）**
  - 返回箭头回首页看到两条真实待办（207）；设置 → 日历与同步展开 → 滚到「立即对账」（208）→ 点它进对账页（209）→ 返回箭头回设置且组仍展开/滚动保持（210）。
  - **缺权限态（真实）**：`atm perm -r -b com.azure.bellnote` 重置授权 → 抽屉进对账 → `读不到日历` / `先给日历读写权限，再回来对账` / `缺少日历权限`、无差异、4 按钮灰（212）；回首页 force-stop 再启动 → 系统弹「允许“Bellnote”读取和修改此应用的日程？」→ 点允许 → 再进对账 `清单 0 条 · 日历 0 条` 一致（213）、回首页（214）。
  - **读失败分支（仅临时模拟开关，非真读失败）**：临时在 `runReconcile` 加 `__tmp_reconcile_sim`（calendar_read_fail / ledger_read_fail）→ 页面分别显示 `对账失败：读日历出错了，稍后再点一次`（215）与 `对账失败：读账本出错了，稍后再点一次`（216），旧差异清空、4 按钮灰、无空态文案；**随后已删该临时开关源码（grep 0）、清掉 Preferences 里的 `__tmp_reconcile_sim` 键、重建干净包重装**（`217/218` 为干净包最终一致态与干净首页；218/223 后最终设备停在干净首页）。
  - **App 内编辑已有 → 账本同步**：新建「对账编辑自测F」`addEvent id=293` → 点卡片进编辑页改标题成「对账编辑自测F改」保存 → hilog `updateEvent id=293` → `recreated event new=294 for old=293` → 拉 Preferences 看到账本一行 `title=对账编辑自测F改`、`eventId=294` → 进对账 `清单 1 条 · 日历 1 条` 一致（224）。App 内长按删除（`deleteEvent id=294`、`getEvents count=0`）后对账 `local=0 calendar=0 diffs=0` 一致（225）→ 回干净首页（226）。
  - 手动「重新对账」按钮点过：18:30:00 进页一条 hilog，18:30:02 点后多一条 `reconcile local=0 calendar=0 diffs=0`。
  - **清理结果**：测试事件 288–294 全部删除（最终 `getEvents count=0`）；账本 `todo_ledger=[]`；`reconcile_baseline_done=true`（空日历空账本的真实正常状态）；`reconcile_last_summary=一致`；Preferences 无 `__tmp_reconcile_sim`；设备停在干净首页。
- **未做/未验（如实）**：**没做** 定时对账（设置里「定时对账（本地清单 vs 手机日历）」勾、`对账间隔 30 分钟` 仍为原版静态外观）、有差异时发通知（`reconcile_notify` 未接）、跨设备同步相关（无 pendingSyncIds/冲突预检）；**没做** 修复的失败分支（日历 add/delete/update 失败、账本写失败；代码只成功才计数，未注入验证）；一次点修复多条同类差异未验（每个按钮只验了 1 条）；真实在系统日历 App 里手改/手删事件造差异未走（差异用 hdc 改账本造）；**没有** Android 3.22.0 同尺寸并排/像素量测；对账页未专门验横竖旋转（`uiState` 已兜）；首页状态灯/健康 chip 的文字未接对账结果（仍静态）；`reconcile_last_summary` 写了但除 HealthPage「最近状态」外无人消费。
- 产物：`entry/src/main/ets/model/ReconcileModel.ets`（新）、`data/TodoLedger.ets`（新）、`data/ReconcileEngine.ets`（新）、`pages/ReconcilePage.ets`（新）；改 `data/CalendarStore.ets`（+`hasCalendarAccess`）、`pages/Index.ets`（账本 hooks、路由/返回、`onOpenReconcile`）、`pages/SettingsPage.ets`（立即对账入口）、`pages/AllEventsPage.ets`（删除同步移除账本）、`model/UiState.ets`（`reconcileFromSettings`）；`harmony/README.md` 新增对账一节；evidence 195–226（27 张，未覆盖旧图）；构建 `harmony/build_reconcile_final.log`（BUILD SUCCESSFUL）。**独立审查：未审查（待总管派）**——本功能属数据一致性高风险，按 `任务卡\高风险数据功能审查清单.md` 另派审查员。

### 对账独立审查返工（2026-12-17 18:45；修 9e84477 的 2 个阻塞）
- 审查员对 `9e84477` 报 2 阻塞：① 日历写成功、账本没写成功时仍 toast 成功；`ledgerAfterUpdate` 找不到行默默 true；对账修复写账本失败只 hilog → 下一轮拿旧账本把合法待办判成「多 / 已删」可被修删；② 账本 JSON 语法合法但非数组 / 含 null / 缺字段 / 字段类型错被当空账本 `[]` → `baseline_done=true` 时日历里全部事件判「多」可被清理。
- **① 可恢复写入**（新 `data/TodoOps.ets`；改 `TodoLedger.ets` / `CalendarStore.ets` / `ReconcileEngine.ets` / `Index.ets` / `AllEventsPage.ets` / `ReconcilePage.ets`）：
  - 新建 / 编辑 / 删除（含「全部日程」删除、对账四个修复）统一走 TodoOps：**写日历前**持久化 pending（Preferences `todo_pending_ops`：`{op, oldId, newId, identifier, 完整 TodoSpec, ledgerId, calendarDone, accessible}`）→ 日历成功记 `newId/calendarDone` → 写账本 → **成功才清 pending**。日历的稳定 identifier 复用 `addCalendarTodo` 的 identifier 认领，`updateCalendarTodo` 清重复重建时也带同一个 identifier。
  - 启动（`Index.loadTodos`）、进对账（`runReconcile`）、再次保存/删除前调 `recoverPendingTodoOps`：按 eventId / identifier 在日历找回事件、按 ledgerId / oldEventId 回填账本 eventId（幂等）；add 没落地就撤 pending，delete 日历已删就补删账本。**仍有 pending 或 pending 读失败 → `runReconcile` 返回 `error='pending'`，页面清差异、4 个修复按钮全灰**（不再拿旧账本启用「多/已删」修复）。
  - 日历成功但账本失败：`TodoOpResult{ok:false, calendarWritten:true, error:'ledger'}`；Index / 全部日程不再 toast 成功，改「日历已写入/已更新/已删除，但本地清单没记上/没删掉，稍后再试」。
  - `ledgerAfterUpdate` 改返回结果码，找不到 oldEventId 行返回 `LEDGER_WRITE_NOT_FOUND`（不再默默 true）；TodoOps 显式按新 eventId `recordLedgerNew` 记一行（hilog `ledger row missing for old event; record new instead`）。对账修复按 ledgerId 精准回填（同标题同时间合法重复不串行）。
  - `updateCalendarTodo` 改返回 `CalendarWriteResult{status: OK | FAILED | UNVERIFIED, eventId}`：`updateEvent` 抛错=FAILED（撤 pending）；**updateEvent 成功之后的核对读失败 / 重复没清 / 旧删没删清不楚 = UNVERIFIED**，仍回填账本但 toast 改「日历已更新，但没核对成功，请稍后重新对账确认」，不报「已更新」。
  - 非阻塞也做：`baselineDone` 三态（读失败/非布尔 → `error='baseline'` 整轮报错，不当首次重导基线）；点修复前先重新对账、只用最新 `this.diffs` 目标；四个 apply 改返回 `RepairResult{done,failed,error}`，部分失败 toast「…N 条，失败 M 条」；读失败 summary 改「对账失败」；`compare` 与 Android 一样不比 note（代码头已如实记录）。
- **② 账本强校验**：`loadLedger` 强制 `Array.isArray`，每条必须非 null 对象且 `id/startMillis/durationMinutes/createdAt/updatedAt` 为有限 number、`title/note/repeat/eventId/source` 为 string；**任一条不合格整份返回 null**（不跳过坏元素），走既有读账本失败路径（`error='ledger'`、清差异、修复按钮灰）。空串仍为 `[]`。
- **真机回归**（evidence `227–239`，MatePad 11.5 / API26）：新建 → 账本 `eventId=295`、pending 空（227）；编辑 60→160 分钟 → 账本跟到 `eventId=296`、pending 空（228）；对账 `清单 1 条 · 日历 1 条` 一致（229）。hdc 把 `todo_ledger` 改成 `[null]` / `{"a":1}` / `{"}` → 均「对账失败 / 对账失败：读账本出错了，稍后再点一次」、无差异、4 修复灰（230–232）。
- **失败注入**（临时 `saveLedger` 直接 `return false`，`build_rework_inject.log`；测试后已删除注入源码 grep 0，并重建干净包）：新建「ReworkFail1」→ 日历 `addEvent id=297` 已成功、账本仍旧、pending `{op:add,newId:297,calendarDone:true,identifier:…}`（233，toast「日历已写入，但本地清单没记上，稍后再试」）；进对账 →「对账失败：上次的修改还没记进本地清单，稍后再点一次」，无差异、4 修复全灰（234）；换回干净包安装重启 → 启动自动收尾把 `eventId=297` 回填账本、pending 清空 → 对账 `清单 2 条 · 日历 2 条` 一致（235）。另 hdc 删掉账本中该事件的 eventId 行后编辑 → hilog `ledger row missing for old event; record new instead`、账本按新 eventId（298）重记（236）。
- **删除回归 + 清理**：App 内逐条删除两条测试待办 → 账本逐条移除、pending 空（237）；最终 `todo_ledger=[]`、`todo_pending_ops=[]`、`reconcile_baseline_done=true`、`reconcile_last_summary=一致`，hilog `getEvents count=0`、`reconcile local=0 calendar=0 diffs=0`（238/239）；设备停在干净首页；无测试开关/测试键。纯逻辑脚本 `scripts/reconcile_rework_logic_check.py`（Python 镜像校验）`PASS 27/27`。
- 构建 `build_rework_final.log` BUILD SUCCESSFUL；最终 HAP signed 823,366 B SHA-256 `42420D9B…865ACE4EE` / unsigned 782,349 B `D45E599E…D78864`。**未验 TODO**：真实磁盘 Preferences 写失败（只注入了 saveLedger 返回 false）、`updateEvent` 抛错 / UNVERIFIED 分支、pending 各阶段间崩溃的每种时序、`baselineDone` 读失败 / 非布尔、修复前重新对账及部分失败 toast（未造多差异真机点）、其余坏账本字段形态（脚本镜像覆盖）。**独立审查：待复核。**

## 五-N、首次隐私同意 Gate + 新手引导（2026-12-17 18:58，第 13 轮，新）
- **隐私同意（Android `PrivacyGate.ensure`）**：`Index.bootstrap()` 先读 Preferences `privacy_accepted`；未同意只显示页内弹窗（标题「隐私与数据」、正文逐字 `PrivacyGate.SUMMARY`、按钮「查看全文 / 不同意 / 同意」），此前不读日历、不申请权限、不查更新。同意写 `privacy_accepted=true` 后不再弹；「查看全文」→ `PrivacyPage` gate 模式（按钮「同意并继续」，点了记同意）；从政策页返回不记同意、弹窗仍挡；系统返回键弹窗期间被 `onBackPress` 拦；「不同意」→ `UIAbilityContext.terminateSelf()` 真退到桌面（Android `finishAffinity`），再启动仍弹。注意弹窗是页内自绘（原版 AlertDialog 的标题/正文/按钮文案，非系统弹窗像素级）。
- **启动去向（Android `MainActivity.onCreate`）**：同意后 `onboarded=false` → 自动进新手引导；`onboarded=true` → 正常 `loadTodos` + `autoCheckUpdate`。`onboarded` 是 Android 同名键（默认 false；本轮之前鸿蒙没写过，所以老设备首次升级会弹一次 Gate 并进一次引导，属预期）。
- **新手引导**：新增 `pages/OnboardingPage.ets`，六页对齐 `OnboardingActivity` + `activity_onboarding.xml`：① 记一条，只要一步；②「如何实现」900ms 原地换词「先授权，再开始」+ 权限清单；③ 截图识别（可选）+ DeepSeek API Key（密码框）/ 视觉模型；④ 写进哪个日历 + 原版「日历不止一个？」帮助弹窗；⑤ 用着不顺手，随时说；⑥ 可以开始用了。底部进度点 +「下一步」/「开始使用」；完成写 `onboarded=true`；设置→诊断与帮助→「新手引导」真进页，返回回设置（保展开/滚动），「开始使用」回首页。新增 `ic_onb_{quick,shield,calendar,check,help}.svg`（从 Android vector 转）。
- **权限/配置真接线**：日历读写 → `abilityAccessCtrl` 真系统弹窗（复用 `ensureCalendarAccess`/`hasCalendarAccess`），允许后行变「已开启」；未开时「下一步」灰 0.4 且点按 toast「先把日历权限开了才能继续」。通知 → `notificationManager.requestEnableNotification` 真弹窗 →「已开启」。完成时非空 API Key / 模型写 `deepseek_api_key` / `deepseek_vlm_model`。**未适配**（保留原文案，点按 toast「该功能暂未适配」）：读取相册、截屏服务（无障碍）、选日历、打包诊断并反馈。
- **真机证据 240–289**（MatePad 11.5 / API26 / 2456×1600 横屏）：卸载重装首启 Gate 240 → 返回键仍挡 241 → 不同意退桌面 242 → 再启仍 Gate 243 → 查看全文 gate 页「同意并继续」246 → 返回仍 Gate 247 → 同意 → 六页 248–264 → 开始使用首页 265 → 杀进程重启只进首页 266；设置→新手引导/返回保展开 270/271、走完回首页 274；模拟已有用户（`onboarded=true, privacy_accepted=false`）→ Gate → 查看全文 → 同意并继续 → 首页不再引导 275–277；`atm perm -r` 真重置后首页提示 279、引导未开启/下一步被拦 281a/281、行内申请→允许→已开启 285、走完首页 286、重启干净首页 287；首页体检 chip 进/返回 288/289。最终 `privacy_accepted=true`、`onboarded=true`、`deepseek_vlm_model=deepseek-flash`、`getEvents count=0`、设备停在干净首页。
- **实测踩坑（已修）**：ArkUI `@Builder` 按值传参不会随 `@State` 刷新 → 第二页标题停「如何实现」、允许日历后行仍「未开启」（修前截图 `251_before_fix_builder_param_stale_after_allow.jpeg`）；把标题、行内状态值改为 builder 内直接读 state 后正常（253b / 285）。
- **未做/未验 TODO**：Android 的逐元素淡入/错峰/hero 动画与左右拖拽翻页（`SwipeDeck`）未做；选日历只能显示本应用默认「待办」日历、无「＋ 新建本地日历…」；反馈未接 FeedbackActivity；相册/无障碍未申请；系统拒绝日历权限一次后再次 `requestPermissionsFromUser` 真机实测不弹窗（只能去系统设置手动开，没做跳转）；未做竖屏/旋转专项、未与 Android 同尺寸并排/像素量测；自定义 API Key/模型输入保存未真机键入验证；引导被返回后本次进程不再自动弹（避免 Android onResume 循环）；未做编译型单测。**独立审查：未审查（待总管派）。**

## 六、下一步
0. 第 13 轮后：首次隐私同意与新手引导已落地（见 五-N）；剩余优先：同步冲突页、OCR·AI、截屏提醒、独立审查。
1. **需要本人拍板/操作**：提醒走 ① 打开系统「日历」通知，还是 ② 去 AGC 申请「代理提醒」权益。
2. 下一屏：设置页「保存」真正落 Preferences + 按 Android Prefs.kt 默认值/键位接线所有开关/选择器/只读输入；做到真存、重开仍在、拒绝路径不写。
3. 然后依次做全部日程 → 对账 → 同步/冲突页 → 体检/关于/隐私/引导/诊断 → OCR/AI → 截屏提醒；不能接的保留原版入口并提示「该功能暂未适配」。
4. 最后与 Android 3.22.0 同尺寸截图并排量测、旧路径回归（长按删除、空标题、旋转等）并补独立审查。

1. 对照 `evidence/31`、`50`、`32`、`33` 与 Android 3.22.0 截图并排检查偏差（间距/字号/阴影/日期按钮圆角/Select 外观），做量测返工。
2. 真机补验：编辑已有待办保存、删除这条待办确认、长按卡片删除确认、空标题/无时间校验 toast、进程重启数据保留、横竖多轮旋转后滚动位置/选中项。
3. 然后依次做设置 → 全部日程 → 对账 → 同步/冲突页及其它原版页面与功能（不能接的保留原版入口/文案并提示或列缺口）；补对应截图与代码 commit。


## 七、全量对照进度盘点（2026-12-17 18:20 第 10 轮；18:30 第 12 轮补记）
> 口径：已对照通过＝有真机截图/日志证据；只写代码未验＝代码有但没真机走；没做＝原入口仍 toast「该功能暂未适配」。**不是全量 1:1。**
- **已真机验（逐屏）**：首页（含分组/进度/长按删除确认）、抽屉、编辑页（新建/编辑已有/删除/重复规则）、快速记解析、宽屏左右分栏、设置页（8 组折叠展开/定位/滚动/4 个帮助弹窗）、设置-保存（提醒分钟 remind_list、显示今天进度条 day_progress_visible）、设置-关于 Bellnote、设置-隐私政策、全部日程（列表/编辑返回/删除）、设置-检查更新（手动 GET version.json → 已是最新 3.22.0）、启动自动检查更新（hilog 证明）、更新完弹更新日志（hdc 模拟旧 run_version_code 触发）、设置-外观-进度条样式（整卡铺色/条状进度条、已结束态/重启保留）、日历提醒（本人选 A 打开系统日历通知后截到横幅）、系统日历 CRUD（新建/改/删/重复/重启读回）、**运行体检（第 11 轮：从设置/首页 chip 两路进页、真实日历权限/目标日历/通知权限、重新检测、返回；失败/未知 UI 分支只用临时模拟开关验过，开关已删）**、**日历对账（第 12 轮：本地账本 Preferences `todo_ledger` 与真实系统日历比对、首次基线导入、四类差异、四个修复动作真机生效；缺权限态用 `atm perm -r` 真重置验；读失败只用临时开关验过，开关已删；抽屉与设置「立即对账」两路进、返回正确）**、**首次隐私同意 Gate + 新手引导（第 13 轮：首启弹窗/返回键/不同意退出/查看全文 gate 模式/同意并继续/六页/日历通知真申请/未适配行 toast/设置入口与返回/老用户不再引导/重启不再弹；evidence 240–289）**、**明暗换肤（第 21 轮，evidence 345–370：系统浅/深默认、选浅/选深立即变色、杀进程重启保留、改回跟随系统、系统深浅变化自动跟随）**。
- **只写代码未验**：一次修多条同类差异（每按钮只验了 1 条）、真实系统日历 App 手改/手删造差异（本轮差异用 hdc 改账本造）；**对账返工后已补验**：账本写失败（注入 `saveLedger` 返回 false → 明确报错 + pending 阻止对账启修复 → 重启自动收尾）、坏账本 `[null]` / `{"a":1}` / `{"}`（整份读失败、修复灰）、App 新建/编辑/删除账本同步与 `ledgerAfterUpdate` 找不到行的显式补记；**仍未真机触发**：真实磁盘写失败、`updateEvent` 抛错 / UNVERIFIED、pending 各阶段崩溃时序、`baselineDone` 读失败、修复前重新对账与部分失败 toast、其余坏账本字段形态（Python 镜像脚本覆盖）。保存提醒后到点的 60 分钟那条别的触发（1440 那条已验）、权限点「不允许」的空态、旧 Preferences 迁移 identifier 路径、每周/每月/每年重复的读写、编辑已有→换成无重复的异常恢复、有新版弹窗/去下载、更新失败分支、更新日志弹窗长文滚动（未做）、从全部日程编辑后保存（路径同普通保存没单独走）、非本应用事件的「纳入 Bellnote 管理」（点按只 toast 未适配）、全部日程全天事件/长列表、运行体检空态「正在检测…/还没检测过」、真实关日历权限/通知后的体检分支（只用临时开关验了 UI）。**第 13 轮补验**：隐私页「同意并继续」模式（276/277）；**第 13 轮未验**：引导里自定义 API Key/模型键入并保存、竖屏/旋转走查、权限被拒后再次申请（真机实测系统不再弹窗，只能去系统设置）、逐元素动画/左右拖拽翻页（未做）。
- **没做（原入口在、点按仍「该功能暂未适配」或未接）**：**对账的定时对账/有差异发通知**（对账页＋本地账本已做，但设置里「定时对账」勾、「对账间隔 30 分钟」、「有差异时发通知」仍是原版静态外观未接）、跨设备同步/配对/冲突页/ntfy/离线包、关于里「反馈问题（附诊断包）」-> FeedbackActivity、诊断与反馈页、详细日志开关、配色主题（6 套；明暗换肤第 21 轮已做）、AI 开关/云端模型页/本地模型页/Key、OCR/截图识别/拍照/语音、ntfy 第三方通道、侧边栏入口/通知栏磁贴、备份导出 .ics/账本/配置码、权限/电池/自启动/通知等系统跳转、更新检查的「去下载/以后再说」真机、图标/开屏动效/引导动画。运行体检缺的 6 项（截屏服务/云端模型/本地模型/自动补查/后台/自启动）不显示、未仿造；点条目「怎么处理」弹窗也未做。新手引导已做六页与 Gate（五-N）；引导里的逐元素动画/左右拖拽翻页、选日历、反馈入口仍缺。
- **平台限制要写进以后对账**：Harmony CalendarKit 只能读本应用可访问日历（`getAllCalendars()` 日志 calendars=1）；Android 的「系统日历全部待办」范围/读别家账号日历做不到；截屏监听/通知栏磁贴/侧边栏/电池白名单等没有公开等价 API（未逐一探测，按口径保留入口提示）。
- **流程欠账**：没有 Harmony 自动化单测（全靠真机+日志）；未做与 Android 3.22.0 同尺寸并排/像素量测；多项 TODO 已列在对应回执。**下一步优先：对账的定时对账/通知接入与独立审查、新手引导、同步冲突（最重）/OCR·AI（需 Key）/截屏提醒（平台能力另探）。**

- **独立审查复核（2026-12-17 19:05）**：审查员对 \c11d104\ 复核结论「**无阻塞**」——2 个阻塞已关闭（TodoOps 先落 pending 再写日历/账本、失败如实报不报成功、pending 未清禁修复；loadLedger 强校验坏账本整份 null、baselineDone 三态）。残余非阻塞：updateEvent 先写后抛的假设、pending 收尾会清当前未保存表单（罕见）、pending 坏了会 fail-closed 卡住写入（无放弃入口）、纯 identifier 恢复未实证、compare 不比 note（照 Android）。测试盲区见审查报告与回执。


## 跨设备同步首轮（2026-12-17，仅 Bellnote 账本范围）

- **范围**：只做「仅 Bellnote 账本」；Android 3.22.0 的 `SyncActivity`/`activity_sync.xml` 结构文案照原版，新增 `sync/` 纯逻辑（ArkTS 移植）+ `pages/SyncPage.ets`；设置→跨设备同步组改为真实摘要（`syncSummaryText`）+「打开跨设备同步」真跳页（`Index.screen='sync'`，返回设置）。
- **新增文件**（`harmony/entry/src/main/ets/sync/`）：`SyncModels.ets`（TodoContent/SyncVersion/上限/校验/SyncIds/ntfy 地址规则，对齐 SyncModels.kt + NtfyEndpoint.kt）、`SyncMath.ets`（VersionMath/SyncLedger/ImportPlanner/指纹，对齐 VersionMath.kt）、`SyncCodec.ets`（BNSNAP01 快照 v1/v2 解码 + 编码 v1；BNSYNC1. 配对码 v1 编码/v1+v2 解码；CRC32）、`SyncCrypto.ets`（HKDF-SHA256 + AES-256-GCM 的 BNSYNC01 包；加密写 raw deflate stored 块，解密自实现 RFC1951 inflate（stored/固定/动态 Huffman））、`SyncWire.ets`（BNSYNC-N1 分片/组包/NDJSON/Tracker/ntfy wire）、`SyncEngine.ets`（引擎：新建/加入/导出/预览/确认/停用/立即同步/幂等补齐/摘要与错误码人话）。
- **本机模型**：本机账本=现有 `TodoLedger(todo_ledger)` + 首页待办（系统日历本应用事件）。新建/加入时账本每条生成第一条版本（不合法跳过计数）；每次交换前用 `baseline` 与账本对比捕捉本地增改删（删→墓碑），远程结论经 `ImportPlanner`（首次同标题+同开始时间认领、规范 todoId=min）后**复用已审查的 TodoOps**（`addTodoWithLedger/updateTodoWithLedger/deleteTodoWithLedger`，含 pending 机制）落日历+账本。停用只清 `bellnote_sync` 偏好文件；账本/日历不动。
- **未做（如实）**：① 范围「系统日历全部待办」未实现——两个单选项原样保留，选它点新建只 toast「…还没适配」，不创建；加入含该范围的 v2 配对码同样拒绝（`calendar-unsupported`）；② 冲突逐条选择页未做——「处理冲突」按钮保留、仅冲突数>0 可点，点按 toast「冲突处理页暂未适配；两份版本都已保留，不会自动选边」；数据层冲突不自动选边、全部版本保留、本机账本不被冲突结果覆盖；③「分享配对码」未接系统分享，点按 toast「该功能暂未适配」；④ 自动同步未接（打开 App/保存后自动同步、SyncAutoSync 未做）；只有「立即同步」手动；⑤ Android 的独立 `todos`/`sync_versions` SQLite 表、日历范围映射/队列未移植（harmony 无该表）。
- **真机：未验证**（2026-12-17 19:08 起设备自动锁屏，`aa start` 返回 10106102 device screen is locked；已两次通知 lead 请用户解锁）。HAP 已签名安装成功（signed SHA-256 CACE17EA…D8BD3F）；evidence 290+ 未新增（仍止于 289）。首次真机走查步骤见 `回执6-12-17_2000_鸿蒙原生版_跨设备同步_首轮.md` 第 5 行。纯逻辑 Node 自测 86/86 通过（配对码/快照/合并/加解密互通/信封/Tracker），不等于真机通过。

- **解锁后真机补验（2026-12-17 19:21，evidence 290–295）**：设置→跨设备同步 展开显示真实未开启摘要→打开同步页（290–293）→选「仅 Bellnote」点新建同步空间→弹「已新建同步空间」→已开启页（配对码敏感，截图不存/不提交）→点「立即同步」**先报「同步失败：内部错误（本机数据没动）」**，hilog 显示 crypto createMd('SHA-256') 报 Algo not support → 改为 createMd('SHA256') 后重编装 → 再点「立即同步」→ toast「同步完成：新增 0 / 修改 0 / 删除 0 / 冲突 0」（294，配对码区域已涂灰脱敏）→ 滑到底点「停用同步」→确认 → toast「已停用：本机待办和日历没动」+回到未开启页（295）。\n- 本轮只补验了「新建同步空间 + 立即同步（空账本）成功 + 停用」；**未验**：有账本数据时的同步、第二台真机往返、加入、「系统日历全部待办」范围、离线包导出/导入、冲突页、自动同步。\n

### 第二轮真机走查（2026-12-17 19:21–19:36，MatePad 11.5 / API26，evidence 296–315）

- **新建/同步**：设置→跨设备同步显示真实「已开启」摘要 → 打开同步页（296 未开启）→「仅 Bellnote」新建→弹「已新建同步空间」（297 脱敏）→知道了→已开启页「同步版本：0 个」（298 脱敏）→回首页快速记「同步测试待办」（299）→再进同步页 recover 捕捉本地新增 →「同步版本：1 个」（300 脱敏）→「立即同步」→toast「同步完成：新增 0 / 修改 0 / 删除 0 / 冲突 0」（301 脱敏）；随后页面刷新出「上次操作：…新增 0 / 修改 0 / 删除 0 / 冲突 0 · 已发送」「上次成功：…」（302 脱敏）——ntfy 发布成功（首轮 lead 的空账本同步也成功）。
- **离线包导出**：点「导出同步包（.bnsync）」→ 系统文件选择器（303）→ 进入「下载」→ 保存 → 首页同步页「上次操作：已导出同步包：1 个版本，220 字节」；hdc 查到 `/storage/media/100/local/files/Docs/Download/bellnote-sync-20261217-1925.bnsync`（220 B，sha256 `ab866d87…1f865f`）。导出的包未入仓库。
- **删待办后导入旧包 = 不复活（按蓝图设计）**：回首页长按删除「同步测试待办」（305 首页空）→ 同步页 recover 后「同步版本：2 个」（v1+墓碑）→ 选旧包导入 → 预览「新增 0 / 修改 0 / 删除 0 / 冲突 0」（306 脱敏）→ 取消。说明：Android 同款版本向量里删除生成墓碑，旧快照不会让已删条目复活，所以「删后导旧包」不会是新增 1。
- **加入同一空间 + 导入新增 1 + 幂等**：滑到底「停用同步」确认（307 未开启）→ 用保存的配对码走「加入同步空间」（文本框输入配对码→加入）→ 首试 toast「加入失败：配对码不对（抄错或少了字符）」；加 hilog 阶段诊断后重试 → 成功「已加入同步空间」，同步版本 0 个。加入的是**同一个空间**（配对码来自本轮新建），不是新建第二个空间。→「导入同步包」选同一文件 → 预览「新增 1 条 / 修改 0 条 / 删除 0 条 / 冲突 0 条」（308 脱敏）→「确认导入」→「同步版本：1 个」「上次操作：…导入：新增 1 / 修改 0 / 删除 0 / 冲突 0」（309 脱敏）→ 杀进程重启后首页出现「同步测试待办 20:00」（310）。→ 再导同一包 → 预览「新增 0 / 修改 0 / 删除 0 / 冲突 0」（311 脱敏）→ 取消（幂等）。
- **清理/终态**：回首页长按删测试待办（312 首页空）→ 进同步页（版本 2 个=新增+墓碑）→「停用同步」→ 确认 → 回未开启页（313）→ 回首页（314 干净）；偏好文件检查（315）：`todo_ledger=[]`、`todo_pending_ops=[]`、`bellnote_sync` 只剩 `cached_conflicts=0`（无 enabled/server/space/key/topic），hilog `getEvents count=0`（19:34:40、19:35:29）；下载里的 .bnsync 已 hdc 删除。
- **本轮真机发现并修（commit 见 git log）**：① **@Builder 按值传参不刷新**（首轮已有坑）：`SyncPage` 的 scope/state/last/conflict/netStatus 说明、按钮 disabled/label 都停在打开页面时的旧值（点立即同步后 toast 变了但「上次操作/上次成功/同步版本」不刷新）→ 新增 `dynHint(kind)`、`syncNowButton()`、`primaryDisabled()/tonalDisabled()` 在 builder 内直接读 @State；② `SettingsPage` 的 `syncSummary` 从同步页返回设置后仍显示「未开启」→ 新增 `syncSummaryHint()` 在 builder 内直接读 `this.syncSummary`；③ 导入恢复待办后回首页列表仍是旧的空态（重启才显示）→ `Index.leaveSettings()` 补 `refreshTodosFromCalendar()`（对齐 Android 回首页 onResume；**该条只编译安装，未再走一遍导入回首页回归**）；④ 配对码解码/加入失败加 hilog 阶段诊断（只记长度/机器码，不记配对码/钥匙/主题）：`pair decode ok textLen=195`。首试加入失败未复现根因（加日志重装后同一套输入成功），保留日志。
- **仍未做/未验**：第二台真机真实互传（只有同一台、同一同步空间自己发/自己收 + 导入离线包）；冲突两份保留的数据路径（未造真并发，只有 Node 逻辑自测）；系统日历全部待办范围；处理冲突页/选择；分享配对码；打开 App/保存后自动同步；`Index` 回首页刷新修复的真机回归；像素级对照未做。

- **独立审查（2026-12-17 19:41，范围 e10a400..0156a3c）结论：有阻塞 6 项，未通过**：①本机瞬时错误（账本读失败等）被当坏包 markSeen 永久忽略还报成功；②同步引擎没接 TodoOps pending，陈旧 pending 收尾会把已应用的远端修改盖回（无冲突提示）；③没有互斥闸门，边同步边导出/导入/停用会并发写 sync 状态、停用后在途同步仍改日历/账本；④冲突未决时本地编辑/删除被接受却不进版本（Android 明确拒绝）；⑤落账部分失败仍按计划数报成功（calendarFailures 丢弃）；⑥links_json/baseline_json 解析失败静默当空→重复创建/本地编辑回滚。非阻塞：ledgerId 可复用当身份、文案说自动同步但只有手动、导出不 truncate、分片无上限、status 读失败显示未开启等。修法见审查报告（返工待做）。

### 6 阻塞返工（2026-12-17 19:42–19:52，独立审查后；evidence 316–322）

审查对 `0156a3c` 报 6 阻塞未通过。修复如下（另一次 commit）：

1. **syncNow 错误分类**：新增 `SyncLocalException extends SyncFormatException`（本机错误）。syncNow 里只有「解密/解压/快照校验/内容校验」类 SyncFormatException（且非 SyncLocalException）才 markSeen+ignored；SyncLocalException（ledger-read-failed/version-read-failed/links-read-failed/baseline-read-failed/sync-not-ready/pending-unsynced…）与任何其它异常（含 crypto 内部 BusinessError）→ `error=code`（内部异常记 `internal-error`）、`advance=false`、`break`、`res.ok=false`、**不 markSeen**；并且出错后不再发布。`preview-stale`→`sync-stale` 也不 markSeen。拉取前先 loadVersions/loadLinks/loadBaseline 做本机态预检（坏就整轮失败，不联网）。
2. **pending 前置**：`SyncEngine.recoverPending()` 调 `recoverPendingTodoOps(ctx)`，`!ok || remaining>0` → `pending-unsynced`。调用点：createSpace/joinSpace、`captureLocal`（因此 exportPackage/inspectImport/syncNow/recoverAll 全经过）、materialize 前；materialize 后再调一次，仍有剩 → 计入 `calendarFailures`。真机注入 `todo_pending_ops=notjson`：立即同步 → 上次联网同步失败「上次有修改还没收尾，先回首页/对账完成后再同步」，整轮被拒（回执/322 文本）。
3. **互斥闸门**：`AsyncMutex` FIFO（模块级 `SYNC_GATE`）。`createSpace/joinSpace/disable/recoverAll/exportPackage/inspectImport/applyImport/syncNow` 一律先 `acquire()`，内部改走 `*Locked`（syncNow 调 `inspectImportLocked/applyImportLocked`，无重入死锁）。`disable` 排队在所有在途操作之后；停用后排队操作只看到「未开启」不再写账本/日历/prefs。UI：`syncing` 时新建/加入/导出/导入/处理冲突/停用按钮全 disabled（`primaryDisabled/tonalDisabled/dangerButton` 在 builder 内直读 `this.busy||this.syncing`），各 handler 也先判 `busy||syncing`。**UI 禁用与并发停用仅编译+走查，未真机做并发点按**。
4. **冲突保护接本地写入口**：新增 `sync/SyncGuard.ets`（只读 bellnote_sync 的 enabled/versions_json/links_json + todo_ledger，算 `SyncLedger.conflicts()`）：`isSyncConflictForEvent`。`TodoOps.updateTodoWithLedger / deleteTodoWithLedger` 开头：冲突未决 → 返回 `TodoOpResult(false,false,false,id,'conflict-pending')`，不写 pending/日历/账本；`Index.saveEdit` 与 `deleteTodoInner` 对 `error==='conflict-pending'` toast「这条待办有同步冲突还没选，先用「跨设备同步 → 处理冲突」选一个版本」；`ReconcilePage.repair` 对 `result.error==='conflict-pending'` toast 同样提示（修复走 TodoOps 一并被拒）。真机注入并发版本后：长按删除被拒并 toast、待办还在（320）；点开编辑→保存到日历同样被拒并 toast。**限制**：冲突选择页仍未做，用户只能停用同步来解除；注入冲突是模拟，不是双机真实并发。
5. **落账部分失败不再报成功**：`ApplyReport` 的 added/changed/deleted 只用 `materialize` 的**真实成功数**；`plannedAdded/Changed/Deleted/Conflicts` 另存 plan.diff（不覆盖成功数）。`calendarFailures>0` 时：`applyImport` 的 last_result「导入：新增 a/修改 b/删除 c/冲突 d；N 条没写进日历/账本，会重试」；SyncPage toast「导入部分完成：…；N 条没写进日历/账本，会重试」；syncNow 累计 `calendarFailures`→若 >0 则 `error='apply-partial'`、`res.ok=false`、`res.calendarFailures=N`、不写 net_last_success_at、摘要/上次操作写「…；N 条没写进日历/账本，会重试」，toast「同步未完成：…；N 条没写进日历/账本，会重试」；`recoverAll` 的 last_result 同样写 N。**部分失败路径未真机造**（没有注入日历写失败），只有代码走查；failure 时 baseline 不推进，下次 retry。
6. **loadLinks/loadBaseline fail-closed**：`loadLinks` 坏 JSON/非数组/字段（todoId 非 32hex、ledgerId 非数）→ `SyncLocalException('links-read-failed')`；`loadBaseline` 坏 JSON/非数组/todoId 非 32hex/content 既非 null 又不是完整 StoredContent 形状 → `SyncLocalException('baseline-read-failed')`；`loadVersions` 也补了字段形状校验（之前只判数组）。真机注入：links_json=`{bad` → 立即同步 → 「上次联网同步失败：本机同步映射/基线数据坏了，本轮没有改任何数据（19:46）」，上次操作/上次成功仍是 19:45 的（317，不报成功）；baseline_json 非法 → 同样失败（19:47，318）。

**非阻塞项**：已修：导出改 `fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC`（同名截断，仅编译未真机复验）；状态读失败不再显示「未开启」——SyncPage 新增 `loadFailed`，versions_json=`notjson` 时页面显示「读取同步状态失败，请稍后重试（本机待办没动）」（319）；`syncSummaryText` catch 也返回「读取同步状态失败，请稍后重试」。**未改**：ledgerId 复用身份（删除后新账本行若复用同 id 仍可能被当旧 todoId；links 在本地删除时会被丢弃，但同一轮删+建同 id 的场景未加固）；文案仍写「打开 App / 保存后会自动同步」（Android 原版文案，自动同步仍未接，只手动立即同步）；分片上限未再加硬闸（现有 MAX_NET_CHUNKS=256 / 64KB 已有）；未接自动同步/冲突页/日历范围/分享。

**返工后真机回归**：新建「仅 Bellnote」空间（0f5fee9b…）→快速记「R3回归待办」→同步版本 1 个→立即同步成功（上次操作/上次成功刷新「新增 0 / 修改 0 / 删除 0 / 冲突 0 · 已发送」，316）→注入 4 类坏数据/冲突的失败路径（上）→恢复备份→长按删除测试待办→同步版本 2 个→停用→首页干净（321）；`bellnote_sync` 只剩 cached_conflicts=0，`todo_ledger=[]`、`todo_pending_ops=[]`，hilog getEvents count=0（19:49:39、19:50:19）；临时备份/注入 XML 已删（含 key_b64 的偏好文件未入库）。**通过数：6/6 阻塞有修复；真机证据覆盖 1/2/4/6 的失败路径 + 回归 happy path；3 与 5 只有编译+走查，未真机并发/造失败**。独立审查：未审查（待复核）。

- **独立复核 7f3574a（19:53）：仍不通过**。②⑤⑥已关闭；①③④有残留：① SyncEngine.ets:811-814 materialize 的 loadLedger()===null 仍抛普通 SyncFormatException（应 SyncLocalException），且 captureLocal new SyncLedger(versions) 对语义非法 versions 抛的普通 SyncFormatException 也会被当坏包 markSeen（建议按白名单包校验码判断可忽略，其余 error+advance=false）；③ SYNC_GATE 只罩 SyncEngine，SyncPage onBack 不等待、Index 本地编辑/删除/TodoOps 不经过闸门 → 同步中返回首页编辑会被 materialize 旧 desired 覆盖；④ ReconcileEngine applyRemoved/applyMissing 未做 SyncGuard 检查（isSyncConflictForLedgerId 导出但没人调），冲突中「清掉已删」能删账本行不同步；SyncGuard 读失败 fail-open 建议改拒绝。非阻塞：ledgerId 复用、自动同步文案、分片上限、describeNetError 缺人话、AllEvents 冲突拒只显示删除失败、status 不在闸门。

### 复核残留 3 项返工（2026-12-17 19:53–20:00，evidence 323–327）

- **① 错误分类补漏**：`materialize` 里 `loadLedger()===null` 改抛 `SyncLocalException('ledger-read-failed')`（全文件 ledger-read-failed 统一 Local）；`loadVersions` 对每条调 `validateVersions` 做语义校验，不过 → `SyncLocalException('version-read-failed')`；`syncNow` 两处 catch 改为**白名单** `IGNORABLE_PACKAGE_CODES`（只含解密/解压/快照/内容校验码）：白名单外的 SyncFormatException 与 SyncLocalException/其它异常一律 `error=code`、`advance=false`、`break`、不 markSeen、`res.ok=false`；`preview-stale→sync-stale`、`internal-error`。真机：versions_json 里 todoId 改 "bad"（形状合法语义非法）→ 进同步页显示「读取同步状态失败，请稍后重试（本机待办没动）」（324）；bad links → 立即同步仍报「上次联网同步失败：本机同步映射/基线数据坏了…（19:57）」且上次操作仍是 19:56 成功条（不报成功）。
- **② 闸门扩到本地写**：`AsyncMutex/SYNC_GATE` 抽到 `sync/SyncGate.ets` 共用。`TodoOps` 的公开 `addTodoWithLedger/updateTodoWithLedger/deleteTodoWithLedger/recoverPendingTodoOps` 变成 acquire 闸门的包装，真正实现在 `*Core`（不 acquire）；`SyncEngine` 持有闸门时调 `*Core`（不重入）；`ReconcileEngine` 的 4 个 `apply*` 各自 acquire 后再调 `*Core`。syncNow 整轮（含联网）持闸门 → 同步期间/返回后立即触发的 TodoOps 写会排队等同步结束，不会与 materialize 撞车把本地刚存的内容改回旧版。UI 未禁 onBack（安全性由闸门保证，未真机做并发点按验证）。
- **③ ReconcileEngine 冲突漏网 + SyncGuard fail-closed**：`applyRemoved` 对每条 ledgerId 先 `syncBlockCodeForLedgerId` 命中则跳过（failed++、error='conflict-pending'），`applyMissing` 同样在补前查；`applyExtra/applyChanged` 走 TodoOps Core 自带 event guard。`SyncGuard` 改成返回码：未开启 `''`、冲突 `'conflict-pending'`、**已开启但 versions/links 读不出/坏 = `'sync-state-unreadable'`（保守拒绝）**；`syncBlockCodeForEvent/ForLedgerId` 两个导出（旧的 isSyncConflict* 保留为 >0 包装）。TodoOps 把非空码当 error 返回；Index saveEdit/delete 对 unreadable toast「同步状态读不出来，已拒绝这次修改/删除；请到「跨设备同步」检查一下」；AllEventsPage deleteEvent 也分 conflict-pending/unreadable 给提示（原先只「删除失败」）；`describeNetError` 补 ledger-read-failed/version-read-failed/sync-not-ready/internal-error/sync-state-unreadable 人话。
- **真机回归（19:53–19:59）**：新建仅 Bellnote 空间（ed8b1c7f…）→快速记「R4回归待办」→同步版本 1 个→立即同步成功（上次操作/上次成功 19:56「新增 0 / 修改 0 / 删除 0 / 冲突 0 · 已发送」，323）；注入语义非法 versions（324）、bad links、bad pending、并发版本→删除被拒（toast 文本由 dumpLayout 确认；截图 325 时 toast 已消失、待办仍在）；恢复→删测试待办→同步版本 2 个→停用→首页干净（326）；`bellnote_sync` 只剩 cached_conflicts=0、todo_ledger=[]、todo_pending_ops=[]、hilog getEvents count=0（19:58:17、19:58:58）；临时含 key_b64 的备份/注入 XML 已删（327）。
- **未真机验**：并发互斥（同步中返回后立刻编辑/删除与 materialize 的竞争）只编译+走查；ReconcileEngine 冲突跳过场景只走查；SyncGuard unreadable 分支（注入 enabled + 坏 versions 时页面会先显示读取失败，未再走到写入口）；AllEventsPage 冲突删除 toast 未走查。**仍未改的非阻塞**：ledgerId 复用身份、自动同步文案（自动同步未接）、分片上限。

- **独立复核 17a8614（本轮）：无阻塞**。上一轮 ①③④ 三处残留已按代码关闭（错误分类白名单/闸门含本地写/SyncGuard 三态+对账冲突保护），②⑤⑥无回归。非阻塞残余：白名单歧义（next_seq 写坏仍可能被当包错）、runReconcile 整轮没拿闸门（同步在途首屏可能假差异，点修复前会重跑纠正）、reconcile 把 sync-state-unreadable 提示成冲突文案、ledgerId 复用、自动同步文案未改、分片无上限、status 不在闸门。真机证据 323–327（happy path/语义坏 versions/坏 links/坏 pending/冲突拒删/清理停用）；未真机验：闸门并发窗口、applyRemoved 冲突跳过、unreadable、AllEvents 冲突 toast、真双机、v2 码、自动同步、calendarFailures。

### 「处理冲突」页（round 17，2026-12-17 20:02–20:06，evidence 328–334）

- **新增 `pages/SyncConflictPage.ets`**：照 Android `SyncConflictActivity.kt` + `activity_sync_conflict.xml` + `item_sync_version.xml` + 原文案：顶部「处理同步冲突」；介绍原文「同一件事出现了分叉的版本。…」；每条冲突「同一条待办 / 日程 · N 个并发版本，请选一个」；版本卡「版本 A/B/…（≥26 用数字）」+ `describe` 原文（标题/开始时间 yyyy-MM-dd HH:mm/时长 N 分钟/备注（无）/重复 中文标签；墓碑 `删除（原：标题）`/`删除（这个版本表示删掉这条记录）`；按 Android earliestStart 再 todoId 排序，heads 按 deviceId、seq 排序）；按钮「选「版本 X」」→ 确认对话框「选「版本 X」？」/「会按这个版本生成一个新版本、覆盖所有旧分支，并写回本机账本和日历。旧版本仍留在同步版本记录里。」/「就选它 / 取消」；成功 toast「已选用 版本 X，并写回账本和日历」/ 否则「这个冲突已经处理过了」；空态「没有待处理的冲突。」；读取失败显示「读取冲突失败，请稍后重试」。只做 Bellnote 内容（日历范围描述未做）。
- **引擎**：`SyncMath.SyncLedger.resolve(todoId, chosenKey, deviceId, seq)`（对齐 Android：校验仍冲突、chosenKey 必须是当前 head，否则 bad-choice / not-in-conflict；新版本 vector=extendVector(旧分支全部)+seq，内容=所选 head normalized）。`SyncEngine.conflictOutcomes()`（SYNC_GATE 内读版本→conflicts）。`SyncEngine.resolveConflict(todoId, chosenKey)`（持 SYNC_GATE；先 recoverPending→captureLocal→若已不冲突返回 false；本机 seq = max(next_seq, 本机已有 max seq)+1；resolve 后写 versions/links/baseline/next_seq、flush，再 `materialize([ledger.outcome(todoId)], links, baseline)` 走 TodoOps Core 写回日历+账本；materialize 后查 pending，有剩/失败→last_result 写「…；N 条没写进日历/账本，会重试」并抛 `apply-partial`（不计成功 toast）；成功 last_result「已选定冲突版本，并生成覆盖所有旧分支的新版本」）。
- **入口/路由**：`SyncPage` 新 prop `onOpenConflicts`；「处理冲突」按钮（冲突数>0 才 enabled）点按 → 有冲突调用 onOpenConflicts，无冲突 toast「没有待处理的冲突。」；`Index` 新 `screen='syncConflict'` → 渲染 `SyncConflictPage`，返回（箭头/系统返回键）回 `sync`（SyncPage 重新挂载→reloadOnBackground→刷新冲突数）。
- **真机**：构造 1 条冲突（注入同 todoId 并发版本「R5冲突待办·B分支」）→ 同步页显示「冲突待处理：1 条 / 同步版本 2 个」→ 点「处理冲突」进页看到 A/B 两版本卡（328）→ 点「选「版本 B」」确认框（329）→「就选它」toast「已选用 版本 B，并写回账本和日历」→ 页内变「没有待处理的冲突。」（330）→ 返回同步页「冲突待处理：0 条 / 同步版本 3 个 / 上次操作：已选定冲突版本，并生成覆盖所有旧分支的新版本」→ 回首页待办标题为「R5冲突待办·B分支」（331）→ 立即同步成功（332，脱敏）→ 删测试待办（版本 4 个含墓碑）→ 停用 → 首页干净（333），bellnote_sync 只剩 cached_conflicts=0、todo_ledger=[]、todo_pending_ops=[]、hilog getEvents count=0。离线 Node：SyncLedger.resolve 两并发 head 选 B 的新版本 covers 两个旧 head、内容 B、旧版本保留、非冲突 reject（334 文本）。临时注入/备份 XML 已删。
- **未验**：只真机验「2 个并发版本选 B（未删）」；选 A / 墓碑版本 / >2 heads / 标签≥26 / 长列表滚动 / 空态单独进入 / apply-partial 失败分支 未真机验（代码走查）。系统日历范围冲突描述未做。

- **处理冲突页（round 17，de338e6）独立审查结论（20:08）：无阻塞**。核对 resolve vector/seq 覆盖所有 heads、旧版本保留、不丢别的冲突、持锁不重入、陈旧冲突 bad-choice、墓碑→删日历账本、失败不报成功（apply-partial）。残余非阻塞：版本先落盘后 materialize 抛异常文案不准；resolve 后不触发同步（自动同步未接）；墓碑无账本行时 link 悬空；ledgerId 复用、自动同步文案、分片上限、compare 不比 note。未真机：选 A、选墓碑、>2 版本、空态、apply-partial、日历范围冲突、bad-choice。

### 自动同步（round 18，2026-12-17 20:08–20:13，evidence 335–337）

- **新增 `sync/SyncAuto.ets`**（等价 Android `SyncAutoSync`）：`requestAutoSync()` 防抖 1500ms 合并；单飞 + `rerun`（一轮未完再来的请求记 rerun，结束后再排一轮）；`runAutoSync` 调 `SyncEngine` 模块加载时 `registerAutoSyncRunner` 注册的 runner（`isEnabled()`→`syncNow()`，syncNow 自己拿 `SYNC_GATE`）；失败静默（`net_last_error/net_last_error_at` 写 prefs，不 toast）；SyncAuto 不 import SyncEngine/TodoOps（防循环依赖）；syncNow 落账走 TodoOps `*Core`、SyncEngine 不调 requestAutoSync → 不回聲；`setAutoSyncContext(ctx)` 在 Index aboutToAppear/onPageShow 注记。
- **触发点**：`Index.aboutToAppear` + 新增 `Index.onPageShow()`（App 启动/回前台）→ setContext + requestAutoSync；`Index.leaveSettings()`（回首页=Android MainActivity.onResume）→ requestAutoSync；`TodoOps` 公开 `addTodoWithLedger/updateTodoWithLedger/deleteTodoWithLedger` 成功后、`recoverPendingTodoOps` 有 recovered 时 → requestAutoSync（自动同步和 Reconcile 用 `*Core`，不触发）；`SyncPage` 新建/加入/导入成功后 → requestAutoSync；`SyncConflictPage` 选用版本成功后 → requestAutoSync；`ReconcilePage.repair` 有成功条数 → requestAutoSync；`SyncEngine.isEnabled()` 新增给 runner 判开关。
- **文案**：保留 Android 原版「联网同步已开启：打开 App / 本地保存后会自动同步，也可以点上面的「立即同步」…」等（现在确实成立了：启动/回前台/本地写成功/导入/新建加入都自动同步）。
- **真机（20:09–20:13，evidence 335–337）**：① 新建仅 Bellnote 空间（31f60fd5…）→ 不点任何按钮等约 4s → prefs `net_last_success_at=1797509424900`、`net_last_summary=新增 0 / 修改 0 / 删除 0 / 冲突 0 · 已发送`；② 首页快速记「R6自动同步待办」并保存 → 不点立即同步 → prefs `net_last_success_at=1797509454737`、last_result 同上；进同步页看到「同步版本 1 个 / 上次操作 12-17 20:10 新增 0 / 修改 0 / 删除 0 / 冲突 0 · 已发送 / 上次成功 …」（335 脱敏）；③ 杀进程重启 → 首页可见 6s 内 `net_last_success_at` 从 1797509454737 变 1797509495056（期间未打开同步页/未点按钮）→ 启动自动同步生效；④ 停用（prefs 只剩 cached_conflicts=0）→ 回首页快速记「R6停用后待办」保存 → 等 5s → `bellnote_sync` 仍只有 cached_conflicts=0（没有 net_last_success_at/versions）→ 停用后不再自动同步；⑤ 删两条测试待办 → 首页「暂无待办」（336）、`todo_ledger=[]`、`todo_pending_ops=[]`、hilog `getEvents count=0`（20:13:07）。
- **未真机验**：App 从后台恢复（onPageShow 已接，只验了杀进程重启组合）；自动同步失败静默（未造断网）；自动同步与本地写并发排队（依赖 SYNC_GATE）；多请求防抖合并（逻辑走查）。**未做**：冲突页/日历范围等前轮以外项未动。

- **自动同步（round 18，16ec6d3）独立审查结论：无阻塞**。SyncAuto 1500ms 防抖/单飞+rerun/失败静默、SyncEngine 注册 runner、触发点（启动/onPageShow/leaveSettings/TodoOps 公开写成功/recoverPending recovered/页面新建·加入·导入·选冲突/对账 repair 有 done）；核对不回声不循环、无 self-deadlock、停用竞态安全。非阻塞：少量触发缺口（runReconcile 首次基线导入、repair done==0 有 pending、resolve apply-partial）、runReconcile 未整轮持 gate（timer 可窄并发）、自动失败无退避重试、停用后仍挂 timer 空跑。未真机：后台恢复 onPageShow、失败静默、并发排队、防抖合并、真双机。

### Round 19：「系统日历全部待办」范围——平台能力探明（**平台限制，未实现**，2026-12-17 20:15–20:18，evidence 338–341）

- **SDK 事实**（`@ohos.calendarManager.d.ts`）：`getAllCalendars()` 注释原文 “Obtains the created and default Calendar objects of the current application.”（READ_CALENDAR 普通权限）；`READ_WHOLE_CALENDAR` 是 API21+ 的整机日历权限、未申请且普通应用拿不到；`createCalendar(CalendarAccount{name,type:LOCAL,displayName})` 在 WRITE_CALENDAR（已授）下可用。
- **真机探针**（新增 `sync/CalendarScopeProbe.ets`：getAllCalendars → 试建本应用第二本本地日历「同步日程」→ 再 getAllCalendars → deleteCalendar；不读写事件）：首次读到 **1 本**（phone/local/Phone）；试建「同步日程」**成功**，建后读到 **2 本**；删除成功；再探针又读到 1 本（清理干净）。证据 338（选中范围时的红色平台限制提示）/339（点新建弹出「「系统日历全部待办」暂不可用」+ 实测数字）/340（回干净首页）/341 文本。设备终态：`bellnote_sync` 只剩 cached_conflicts=0、todo_ledger=[]、首页暂无待办。
- **结论（如实）**：鸿蒙普通应用读不到其它应用/系统账号的日历，Android 的「系统日历全部待办」（可写日历今天起未结束、全天/重复/地点/备注、参会人只读单向、独立「同步日程」镜像）**在鸿蒙未实现**——不是省略代码，而是官方普通权限 API 拿不到数据源，不伪造结果。能做且已验证：`createCalendar` 建本应用第二本本地日历成功（将来可作「同步日程」镜像落点），探针用完已删。
- **UI 如实标注**：`SyncPage` 选「系统日历全部待办」时显示红色提示「当前平台限制：…这一版还没适配——鸿蒙 Calendar Kit 只能读到本应用自己创建/默认的日历，读不到其它应用或系统账号的日历。点「新建同步空间」可查看本机实测到的日历数。」；此时点「新建同步空间」→ 跑探针 → 弹窗「「系统日历全部待办」暂不可用 / 这一版还没适配。…+实测（读到 N 本、试建同步日程成功/失败、探测后已删除）」；不再含糊 toast。解码到 all_calendar 的 v2 配对码加入仍报 `calendar-unsupported`（文案保留）。
- **未实现（明确不宣称）**：CalendarScope 的 capture/reconcile（今天本地零点起未结束筛选、重复系列判断、只读/节假日排除、参会人只读单向、「同步日程」镜像日历、日历墓碑/冲突）、v2 快照日历字段采集/写回、v2 配对码编码（encode 仍只发 v1 Bellnote）。「仅 Bellnote」范围、离线包、ntfy 同步、冲突/自动同步等前轮功能不变。

### Round 20：「分享配对码」（Share Kit，2026-12-17 20:18–20:22，evidence 342–344）

- **实现**：`@kit.ShareKit` → `systemShare`（`@hms.collaboration.systemShare.d.ts`）：`new systemShare.SharedData(record)`（`utd:'general.plain-text'`, `content`=Android 原文「Bellnote 跨设备同步配对码（就是钥匙，只当面给信任的设备，不要发到群里；丢了就换新同步空间）：\n<code>」, `title:'Bellnote 跨设备同步配对码'`, `description:'跨设备同步配对码（就是钥匙，只当面给信任的设备）'`）+ `new systemShare.ShareController(data).show(ctx, {})`。`SyncPage`「分享配对码」由 toast「该功能暂未适配」改为 `shareCode()`；面板 `show` 抛错 → catch → `copyCode()`（系统剪贴板 + 原「配对码已复制…」toast）兜底。不写文件、不写日志（仅失败回退时 hilog 记一句，不含配对码）；配对码显示/复制沿用现状。
- **真机（20:20–20:22）**：新建仅 Bellnote 测试空间 → 点「分享配对码」→ 系统分享面板弹出：标题「分享」、预览卡「Bellnote 跨设备同步配对码 / 跨设备同步配对码（就是钥匙，只当面给信任的设备）」、目标 华为分享/微信/QQ/备忘录/DSH Go/MeoW + 复制/小艺帮记/添加至中转站/打印（342，**截图背景的配对码卡片区域已整体涂灰**，未脱敏临时图已删；面板预览不含配对码）→ 系统返回关闭面板 → 回同步页 → 滑到底「停用同步」→ 确认 → 未开启页 → 回首页「暂无待办」（343）；`bellnote_sync` 只剩 cached_conflicts=0、`todo_ledger=[]`。344 为脱敏验证文本。
- **未验**：真正选目标发给另一台设备（只验面板弹出/列目标/可关闭）；`show` 失败→剪贴板兜底路径未真机触发（复制按钮此前真机验过）；面板内系统「复制」未点；平板 anchor pop-up 未调（默认 {} 居中可用）。

### Round 21：明暗换肤（2026-12-17 20:29–20:45，evidence 345–370）

- **设置 → 外观 → 明暗** 真接线：选「跟随系统 / 浅色 / 深色」立即生效并写 Android 同名 Preference `theme_mode`（默认 `system`）；toast「外观：<label>」逐字对齐 `setupThemeModeSpinner`。`配色主题` 仍静态「墨黑（默认）」，本轮未动。新增 `entry/src/main/ets/theme/Theme.ets`：Ink overlay 白天/夜晚两套色值（`values/themes_palettes.xml`、`values-night/themes_palettes.xml` 的 `ThemeOverlay.Bellnote.Ink`）+ 派生透明层；`T.*` 作为页面颜色；EntryAbility 启动先 `bootTheme`（getPreferencesSync + config.colorMode），`setColorMode(DARK/LIGHT/NOT_SET)`；`onConfigurationUpdate`/`onForeground` 在 `theme_mode=system` 时才跟随系统深浅（`configuration.colorMode`）；`applySystemBars` 设状态栏底/字色（navigationBarColor 只对三键导航有效——全面屏手势条系统不给改色，冷启动后底部小横条仍是系统默认色，见 evidence 345）。
- **换色方式**：页面里写死的浅色 const 全换 `T.*`；Index 用 `@StorageLink('bellnoteThemeEpoch')` 奇偶分支切换，换肤/系统深浅变化时整套页面重建（对齐 Android AppCompat recreate），设置页展开态/滚动从 uiState 恢复。10 个页面：首页/编辑、Settings、About、Privacy、AllEvents、Health、Reconcile、Sync、SyncConflict、Onboarding 的颜色全部走 T；图标用 `Image.colorFilter(T.…)`；`ReconcileModel.diffColor` 的「改」在深色取 T.primary、其它三色保留 Android 硬编码语义色（diffInk 给徽章字）。
- **真机**（MatePad 11.5 / API26 / 2456×1600，evidence 346–370）：冷启动浅色首页→设置外观→选深色（toast 外观：深色、立即变深）→回首页→force-stop+重启仍深色；选浅色立即变浅→选跟随系统；把系统「显示和亮度→显示模式」从深色切到浅色时 App 自动变浅（20:37:12 config update colorMode=1 → effective dark=false）、从浅切深时自动变深（20:41:18 colorMode=0 → dark=true）；深色逐页截图：首页/编辑、设置（版本/诊断/同步组）、关于、隐私、全部日程（空态）、对账（一致空态）、体检、同步（未开启表单）、冲突（空态，临时入口验完还原 Index、grep TEMP-THEME-TEST=0、重新干净构建重装）、引导第 1 页；最终干净首页、theme_mode=system、`todo_ledger=[]`、`todo_pending_ops=[]`、getEvents count=0，系统显示模式已还原为深色。构建 `build_theme_final.log`；unsigned 1,550,997 B `4EBC6A5C…C8BEE89`，signed 1,611,465 B `166B9349…D54B1149`。
- **未验/差异**：未逐个截图的状态——同步已开启态、冲突有卡片态、引导第 2–6 页、对账有差异态、全部日程有数据态、帮助/更新/Gate 弹窗（都走同一 T 调色板，未逐态真机）；ActionSheet/AlertDialog 是系统浅色组件未自绘；底部手势条颜色系统不给改；未做与 Android 同尺寸像素并排；配色主题 6 套未做；独立审查未派。
