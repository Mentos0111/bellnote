# HarmonyOS 26（API 26 SDk）系统能力探测结论（2026-12-17）

> 依据：本机命令行工具 SDK 的实际 `.d.ts`：`<sdk>\default\openharmony\ets\api\` 与 `kits\`、`toolchains\lib\PermissionDefinitions.json`。不编造；真机实测结论另见 `REPLICA_STATUS.md`。
> 设备：MatePad 11.5（HarmonyOS 7.0.0.130 / API 26）。

## 1. 系统日历读写 —— 有官方 API，可用（有边界）
- 模块：`@kit.CalendarKit` 导出 `calendarManager`（`@ohos.calendarManager.d.ts`，`@since 10`，`SystemCapability.Applications.CalendarData`）。
- 取管理器：`calendarManager.getCalendarManager(context: Context): CalendarManager`。
- 日历对象：`getCalendar(calendarAccount?)`（不传=本应用默认日历，首次数据存储时创建）、`getAllCalendars()`（**只返回本应用创建/默认的日历**）、`createCalendar(account)`（`CalendarAccount { name, type: CalendarType.LOCAL, displayName }`）。
- 事件：`Calendar.addEvent(event): Promise<number>`（返回事件 id）、`Calendar.getEvents(filter?, keys?): Promise<Event[]>`（不传=本日历全部事件）、`Calendar.updateEvent(event)`、`Calendar.deleteEvent(id)`、`deleteEvents(ids)`。
- `Event` 字段：`id`、`type`（`EventType.NORMAL`）、`title`、`startTime`（13 位毫秒时间戳）、`endTime`、`isAllDay`、`description`（最多 5000 字）、`timeZone`、`reminderTime?: number[]`（单位分钟，表示**开始前多少分钟**；负数是推后）、`recurrenceRule?: RecurrenceRule`、`location`、`attendee` 等。
- `RecurrenceRule { recurrenceFrequency: RecurrenceFrequency }`，枚举：`YEARLY=0, MONTHLY=1, WEEKLY=2, DAILY=3`（`EventFilter.filterById/filterByTime/filterByTitle` 只有按 id/时间段/标题过滤，**没有按 description 过滤**——查「Bellnote 自己写的事件」要在拉回事件后按 description 里的 `[bellnote]` 标记筛）。
- 权限：`ohos.permission.READ_CALENDAR`、`ohos.permission.WRITE_CALENDAR` 都是 **user_grant**（`normal` 级别，要用户在弹窗里同意；运行时用 `abilityAccessCtrl.createAtManager().requestPermissionsFromUser(context, ['ohos.permission.READ_CALENDAR','ohos.permission.WRITE_CALENDAR'])` 申请）。module.json5 里要声明 `requestPermissions` 并带 `reason`、`usedScene`。
- **与 Android 的关键差异**：Android 能遍历系统里所有可写日历、读别家账号；Harmony 的 `getAllCalendars()` 只给**本应用的默认/自建日历**（默认日历在首次用时创建，事件也出现在系统日历里）。所以「选择任意系统日历」「读所有账号日历」目前做不到，只能在本应用默认日历上读写；这条要作为平台差异如实记录（`系统日历全部待办` 的同步范围以后只能覆盖本应用可访问的日历）。

## 2. 定时提醒 —— 有官方 API，可用
- 模块：`@kit.BackgroundTasksKit` 导出 `reminderAgentManager`（`@ohos.reminderAgentManager.d.ts`，`@since 9`，`SystemCapability.Notification.ReminderAgent`）。
- `publishReminder(req: ReminderRequest): Promise<number>` 返回提醒 id；`updateReminder(id, req)`；`cancelReminder(id)`；`cancelAllReminders()`；`getValidReminders()`。
- `ReminderRequestCalendar`：`reminderType: ReminderType.REMINDER_TYPE_CALENDAR`，`dateTime: LocalDateTime {year,month,day,hour,minute,second}`，可选 `daysOfWeek`、`repeatMonths`、`repeatDays`；`ReminderRequest` 公共字段有 `title`、`content`、`notificationId`、`slotType`、`ringDuration`、`snoozeTimes`、`wantAgent` 等。
- 权限：`ohos.permission.PUBLISH_AGENT_REMINDER` 是 **system_grant**（normal）——module.json5 声明即可，不需要运行时弹窗。
- 注意：同一条待办若既写日历 `reminderTime` 又用 reminderAgentManager 发布提醒，可能弹两次；现决定（见下）以日历 `reminderTime` 为首选，若真机不弹再评估 reminderAgentManager，并避免重复。

## 3. 通知 —— 有官方 API
- `@kit.NotificationKit` 的 `notificationManager`：`requestEnableNotification(context: UIAbilityContext): Promise<void>`（请求用户允许通知）、`isNotificationEnabled()`、`publish(request)`。
- 通知能力本身不需要申请特殊权限（用户通知开关由系统管）；提醒弹窗走上面的提醒代理或日历提醒。

## 4. 读取/保存设置 —— 有 `@ohos.data.preferences`（已在用）
- 现有 `Index.ets` 用 `preferences.getPreferences(ctx, {name:'bellnote_harmony'})` 存 `todos`；后续要按 Android `Prefs.kt` 的键/默认值做真实设置持久化（设置页「保存」接线）。

## 5. 本轮（数据底座）采用
- **系统日历**：`calendarManager.getCalendarManager(ctx)` → `getCalendar()`（默认日历）→ `getEvents()` 读全部，按 `description` 含 `[bellnote]` 认本应用待办（对齐 Android `queryOwnEvents` 的 marker 语义）；新建 `addEvent`；改 `updateEvent`；删 `deleteEvent`；重复用 `recurrenceRule.recurrenceFrequency`；提醒写 `reminderTime = Prefs.remindMinutes`（默认 `1440,60`）。
- **权限**：首页出现时 `requestPermissionsFromUser` 申请日历读写；拒绝则不显示假数据，按 Android 无权限空态文案提示（后续 Health/Settings 的权限入口再接）。
- **提醒**：先用日历事件自带的 `reminderTime` 实现「双提醒」；真机用 1–2 分钟后到期的测试事件验证是否弹通知。若不弹，再改用 `reminderAgentManager.publishReminder` 并取消旧提醒（并删掉事件 `reminderTime` 防双弹）。
- **通知**：提醒首次使用前 `notificationManager.requestEnableNotification(ctx)` 请用户打开通知。

## 6. 明确不能用/没试的
- 没有尝试 root、系统签名、后台保活技巧；只调用公开 SDK API + 用户授权。
- `getAllCalendars()` 以外其它账号的日历/参会人查询未找到公开可用接口（与 Android 的 CalendarContract 全表访问不等价）。
- 未找到可监听其它 App 截屏的公开「截屏广播/无障碍」等价物（后续截屏提醒阶段再单独探测，届时按口径保留原入口并提示未适配）。

## 7. 真机实测补充（2026-12-17 17:20–17:30）
- `Calendar.getEvents()` 不传 eventKey 时**默认不含 recurrenceRule**；必须传 `(keyof Event)[]`（包含 recurrenceRule）。但同时第一参不能传 `undefined`（实测 `getEvents error={"code":401}`），要传 `EventFilter.filterByTime(0, 4102444800000)` 这样的真实 filter → 成功读回 `recurrenceRule.recurrenceFrequency`（日=3）。
- `updateEvent` 去掉 recurrenceRule 后**并不会清掉**旧的重复规则（实测仍 `freq=3`）；需 deleteEvent + addEvent 重建才能变成不重复（新 id）。
- 日历事件 `reminderTime` 到点：系统日志 `ANS_REMINDER: Not allow to notify[com.huawei.hmos.calendar]` → 测试机没弹通知（系统日历 App 的通知被关）。
- `reminderAgentManager.publishReminder`：`getValidReminders()` 返回 0 仍报 `1700002 The number of reminders exceeds the limit`；华为文档：普通应用须在 AGC 申请「代理提醒」开放能力权益，否则上限按 0 算。最终本轮未采用，移除试验代码与 PUBLISH_AGENT_REMINDER 声明。

## 8. 补充（2026-12-17 17:50）：本人选 A，系统日历通知打开后提醒弹出成功
- 在平板 设置 → 通知和状态栏 → 应用 → 「日历」打开通知开关（截图 148），之后用日历事件 `reminderTime=[1440,60]` 建「明天17:50 通知回归2」；17:50 系统弹出日历横幅通知「通知回归2 / 明天 17:50-18:05 / 不再提醒 / 稍后提醒」（`harmony/evidence/155_reminder_banner_5.jpeg`）；系统日志 `NotificationDataManager: SaveNtf __100_20020069_com.huawei.hmos.calendar_REMINDER_AGENT_284`、`BannerNotificationView --> banner onAppear` 对得上。
- 结论：走日历 `reminderTime` 的提醒现在可用（与 Android 模型一致，依赖系统日历通知开关）。不再需要 reminderAgentManager（仍需 AGC 代理提醒权益）。

## 9. 本地模型能力探明（2026-12-18 00:30–00:36，Round 39）——平台/模型格式限制，未适配
- Android `LocalModels.kt` 三个模型都是 ModelScope `litert-community` 的 `.task`（MediaPipe LLM Inference / LiteRT bundle，ZIP 内含 `TFL3` FlatBuffer）；`LocalLlm.kt` 用 `com.google.mediapipe.tasks.genai.llminference.LlmInference.generateResponse` 推理。模型 URL 实测可达：270M/0.5B/1B 的 `Content-Range` 总长 = 303,950,933 / 546,660,344 / 689,297,398 B（详见 `evidence/618`、`619`）。
- **MindSporeLiteKit 有，但只是通用张量引擎**：`@kit.MindSporeLiteKit` → `mindSporeLite.loadModelFromFile/Buffer/Fd` → `Model.getInputs()/predict(MSTensor[])/resize()`；本机 SDK 文档只写 `.ms`（官方转换文档：先把原模型转 `.ms`）。API 26 的 `mindSporeLite` 对整个 namespace 没有 tokenizer / generate / chat / sampling 接口；Android 的 `.task` 不能直接加载，Android 源码也没给 `.ms` 来源。
- **DataAugmentationKit 的 `localChatModel` 是系统端侧问答模型，但只支持 2in1**：`@hms.data.localChatModel.d.ts`（since 6.0.0(20)）有 `init()` / `chat(info, config, callback)`；其 `device-define/api-version/DataAugmentationKit.json` 的 `deviceTypes` 只有 `2in1`；官方在线参考页也标「PC/2in1」。本机 MatePad 11.5 是 tablet，不在支持设备表；且是系统固定模型，不能下载/切换 Android 那三个 `.task`。
- 全 SDK 的 `*.d.ts` / `*.d.ets` 扫 `generateResponse|LlmInference|largeLanguageModel|foundationModel|localModel|textGeneration|chatCompletion` 等，**0 命中** → 没有公开的通用端侧 LLM 推理 API。
- 未采用社区 OHPM `hllama@0.0.2`（非华为官方 SDK、旧包、只吃 GGUF，不是 Android 的 `.task`）。
- 结论：下载/取消/进度/试跑保持「该功能暂未适配」（不造假进度）；不单独做下载（无引擎可加载 `.task`，只白占 289–657 MB）。删除已有实现（unlink + 关开关 + toast「已删除」），真机无模型文件故本轮未验。
