# Bellnote 鸿蒙原生版（1:1 复刻 Android 3.22.0 · 进行中）

> **当前状态（2026-12-17 16:25 真机实测）**：占位页已删，源码是按 Android 3.22.0 原版 XML/Activity/strings/colors 复刻的
> **首页 + 抽屉 + 编辑页 + 快速记一条解析 + 设置页首轮**（`Index.ets`、`SettingsPage.ets`、`model/TodoModel.ets`、`parser/QuickParse.ets`），已用 Bellnote 独立 key 签名并装到 MatePad 11.5 真机。
> 真机已看到：竖屏首页/编辑页单屏（与 Android 原版同控件同文案）、横屏左右分列（左首页+右编辑表单、中间明显分界线、选中卡片描边）、抽屉、新建保存「模电实验」后列表出现并在重装后保留、快速记「明天下午三点交实验报告」→ 编辑页「交实验报告 / 2026-12-18 15:00 / 15 分」、横竖多轮旋转未保存标题草稿保持（临时方向驱动，已卸掉后重装干净包）。
> **设置页首轮（2026-12-17 真机对照）**：从抽屉「设置」进入；3.22.0 实际 8 组（识别方式/输入渠道/日历与同步/备份/跨设备同步/外观/版本信息/诊断与帮助）全部从收起开始，标题/展开收起+20dp 箭头 90°/150ms、展开后定位、页面滚动、底部「保存」、返回首页；4 个原版帮助弹窗（文案逐字，按钮「知道了」）已做，其中「其他入口」真机点开/关闭；所有未接能力的开关/选择器/只读输入/按钮保持原版外观与默认初始值，点按只提示「该功能暂未适配」，不写入任何配置（保存也不生效）；旋转时展开态/滚动保持（临时方向驱动验证后已删除并重装干净包）。**结构/文案已对照，细节未量测**；全部日程/对账/同步/冲突/体检/关于/隐私/引导/模型/ntfy 等页面和 OCR/AI/系统日历/提醒/同步仍未做；未做像素级并排量测；编辑已有保存与删除未真机点按验证。详见 `REPLICA_STATUS.md` 与 `evidence/`。
> 用户可见界面/文案里不出现「鸿蒙/原生版/平板版」等字样；只在开发文档里写 HarmonyOS。


## 跨设备同步首轮（2026-12-17）

- 新增 `entry/src/main/ets/sync/`（SyncModels/SyncMath/SyncCodec/SyncCrypto/SyncWire/SyncEngine）与 `pages/SyncPage.ets`；设置→跨设备同步显示真实摘要并「打开跨设备同步」真跳页。
- 已实现：仅 Bellnote 账本范围的新建/加入同步空间、BNSYNC1. 配对码、BNSYNC 端到端加密同步（HKDF-SHA256 + AES-256-GCM，BNSYNC-N1 分片经 ntfy 专用随机主题）、离线 `.bnsync` 导出/导入预览确认、版本向量三态合并/冲突保留、停用只清同步配置。
- 未做：系统日历全部待办范围（选项保留，选它只提示未适配）、处理冲突页（数据保留、按钮提示未适配）、分享配对码（提示未适配）、自动同步。详见 `REPLICA_STATUS.md` 的「跨设备同步首轮」节。
- **2026-12-17 19:21–19:36 第二轮真机（evidence 296–315）**：新建仅 Bellnote 空间→快速记一条测试待办→同步版本 1 个→立即同步成功（toast「同步完成：新增 0 / 修改 0 / 删除 0 / 冲突 0」，「上次成功」刷新）→导出 .bnsync 到下载（220 B）→删待办后导旧包预览 0/0/0（墓碑不复活）→停用→用配对码重新加入同一空间→导入旧包预览「新增 1 条」→确认→重启首页出现待办→再导 0/0/0→删待办/停用→`todo_ledger=[]`、`getEvents count=0`、首页干净。修：@Builder 按值传参不刷新（SyncPage 动态文案/按钮、Settings 摘要）、回首页未重读日历（Index.leaveSettings→refreshTodosFromCalendar，未回归）；首试「加入」报配对码不对，加 hilog 重试成功（根因未复现）。

## 目录结构

```
harmony/
  AppScope/app.json5                  bundleName=com.azure.bellnote，versionName=3.22.0，minAPI/targetAPI=26
  AppScope/resources/                 应用名 Bellnote、app_icon（Bellnote 自己的安卓图标）
  build-profile.json5                 compatibleSdkVersion "26.0.1"，runtimeOS HarmonyOS（API26）
  hvigorfile.ts / oh-package.json5 / hvigor/hvigor-config.json5
  entry/
    build-profile.json5               apiType stageMode，target default
    src/main/module.json5             EntryAbility，deviceTypes tablet/phone/2in1，无网络权限
    src/main/ets/entryability/EntryAbility.ets   Stage UIAbility，loadContent pages/Index
    src/main/ets/pages/Index.ets      首页（activity_main + item_header + item_todo + 抽屉）+ 编辑页（activity_edit）+ 设置页路由/返回
    src/main/ets/pages/SettingsPage.ets 设置页首轮（activity_settings.xml + SettingsActivity.kt；8 组折叠、原版控件外观、4 个帮助弹窗；未适配只提示）
    src/main/ets/pages/HealthPage.ets   运行体检页（HealthActivity + activity_health.xml + item_health.xml；真实日历权限/目标日历/通知权限，缺的 6 项不显示）
    src/main/ets/model/TodoModel.ets  待办数据、按天分组、今天进度、卡片进度、时间格式（对齐 DayGroups/TodoAdapter/TimeFormat）
    src/main/ets/model/UiState.ets    内存界面状态（当前页/抽屉/草稿/收展/滚动）——旋转重建时兜住
    src/main/ets/parser/QuickParse.ets  「记一条」本地中文时间解析（QuickParse.kt 移植）
    src/main/resources/base/media/    ic_menu/ic_send/ic_screenshot/ic_chevron_right/ic_nav_*.svg（从 Android 原 vector 转）
    src/main/resources/base/...       strings/color/profile main_pages.json
  scripts/sign_install.ps1            Bellnote 独立 key/cert/profile 签名 + verify-app + hdc install -r + 启动（本轮未运行安装）
  evidence/01_minimal_hap.jpeg        旧骨架启动截图（历史，只证明骨架能装；不代表当前复刻）
  .gitignore                          忽略 build/.hvigor/dist/*.hap/*.log 等
```

## 构建（hvigor，API26 工具链）

工具：`D:\deepseek-harness\杂项\ohos-sign\clt26full\command-line-tools`（hvigor 6.26.22，SDK HarmonyOS 26.0.1 / API 26）。
**注意**：restool 参数不能含非 ASCII 路径（原路径有「杂项」会报 restool ASCII 参数错误）。

```powershell
# 1) 把含中文的签名/工具目录映射成 ASCII 盘符（仅当前会话）
subst S: "D:\deepseek-harness\杂项\ohos-sign\clt26full"
# 2) hvigor/npm/pnpm 缓存不能写默认用户目录（会 EPERM），改到可写目录
$env:TEMP='D:\deepseek-harness\_tmp\hdc-temp'; $env:TMP=$env:TEMP
$env:HVIGOR_USER_HOME='D:\deepseek-harness\_tmp\hvigor-home'
$env:npm_config_cache='D:\deepseek-harness\_tmp\npm-cache'
$env:HVIGOR_PNPM_STORE_PATH='D:\deepseek-harness\_tmp\pnpm-store'
# 3) 在 harmony\ 下构建（本轮实测 BUILD SUCCESSFUL，日志 harmony\build_replica1.log）
cd harmony
& 'S:\command-line-tools\bin\hvigorw.bat' assembleHap --mode module -p product=default `
  -p module=entry@default -p buildMode=debug --no-daemon > build.log 2>&1
```

产物：`harmony\entry\build\default\outputs\default\entry-default-unsigned.hap`（未签名，build 目录 gitignore）。

### 受限环境（2027-01-01 实测）

- 在 DSH 沙箱里 `subst S:`、符号链接、Node 命名管道会被拒，上面的命令跑不通。工作区已备好 ASCII 工具链副本与包装脚本（`.hvigor-local\`，不提交，换机器需按 2027-01-01 回执做法重建），可直接：

  ```powershell
  powershell -NoProfile -ExecutionPolicy Bypass -File harmony\.hvigor-local\build.ps1 -Log ..\_build\harmony_xxx.log
  ```

  日志会打印 `EXIT=0` 与 `BUILD SUCCESSFUL`。常规桌面环境仍请用上面的 README 原命令复核一次。

## 签名、verify、安装到 MatePad（Bellnote 独立证书；本轮未执行安装）

- 包名 `com.azure.bellnote`，显示名 Bellnote；调试密钥别名 `bellnoteDebug`。
- 材料在仓库外 `杂项\ohos-sign\bellnote\`：`key.p12`、`debug.cer`、`debug.p7b`；口令只从 `C:\Users\Azure\.dsh-bellnote-ohos-sign\password.txt` 读取，脚本不回显/不打印，**不入库**。
- 脚本 `harmony\scripts\sign_install.ps1`：`hap-sign-tool.jar sign-app -mode localSign -keyAlias bellnoteDebug -appCertFile bellnote\debug.cer -profileFile bellnote\debug.p7b -profileSigned 1 -signAlg SHA256withECDSA -compatibleVersion 26`，再 `verify-app`，可选 `hdc install -r` + `aa start -a EntryAbility -b com.azure.bellnote`。
- 脚本默认通过 ASCII junction `D:\deepseek-harness\_tmp\ohos-sign` 找 `jdk17/clt26/bellnote`（或传 `-OhosSignRoot`）。创建：
  `New-Item -ItemType Junction -Path D:\deepseek-harness\_tmp\ohos-sign -Target D:\deepseek-harness\杂项\ohos-sign`
- 运行（仓库根目录；本轮在首页/编辑页/快速记/宽屏双栏已按原版落地并完成真机对照后执行了 `-Install -Launch`）：
  `powershell -NoProfile -ExecutionPolicy Bypass -File harmony\scripts\sign_install.ps1 -Install -Launch`
- 签名输出在 `harmony\dist\entry-default-signed.hap`（gitignore，不入库）。
- 设备：`hdc list targets -v` → `5HFUN26212G01023 USB Connected`（HUAWEI MatePad 11.5，API 26，HarmonyOS 7.0.0.130）。hdc 前设 TEMP/TMP 为可写目录。
- 上一轮实测（干净构建 `build_replica_final.log`，commit `d5e65c3`）：`BUILD SUCCESSFUL`、`verify-app success`、`install bundle successfully`、`aa start ... start ability successfully`；真机截图见 `evidence/31–35`、`41`、`42`、`50`、`51`。
- **设置页第一轮实测（2026-12-17）**：删除临时方向驱动后的干净构建 `build_settings_clean_final.log` → `BUILD SUCCESSFUL`；unsigned HAP 324606 字节 SHA-256 `C029E87D…49FE03`、signed HAP 365545 字节 SHA-256 `6A8A4D0E…FFD3E744`；`verify-app success`、`install bundle successfully`、`start ability successfully`。真机截图 `evidence/60–72b`（签到、8 组初态、引擎长组、收起、底保存、展开定位、AI 开关提示不变、帮助弹窗开关、保存提示仍留页、返回）+ `73–76`（临时驱动验证横竖旋转保持展开/滚动、进程存活）+ `77–79`（删驱动后的干净包：竖屏首页/设置初态/返回）。**结构/文案已对照，细节未量测，不是全量 1:1。**

## 已做 / 未做 / 已清除

- 已写真机可操作：Android 原版浅色 Ink 主题的竖屏首页（菜单/品牌名+v3.22.0/快速记一条输入+发送+截图圆按钮/两颗状态灯/空状态/分组列表含「已过期」默认收起、「今天」进度条、卡片进度铺色、时间列/时长/备注/点击编辑/长按删除确认）、抽屉（286dp、分组与 8 个原版入口顺序/文案/图标）、编辑页（标题/时间卡/选日期/选时间/时长/重复/备注/保存到日历/删除这条待办/确认弹窗/校验 toast）、快速记一条本地解析、竖屏原版单屏、横屏左右分栏（右栏常驻原版编辑表单）。
- 真机已验证：新建「模电实验」保存后首页出现，重装覆盖后仍在；快速记「明天下午三点交实验报告」→「交实验报告 / 2026-12-18 15:00 / 15 分」带入编辑页；横竖（1600×2456 ↔ 2456×1600）多轮旋转草稿「模电实验（草稿）」不丢、进程存活。未真机点按：编辑已有保存、删除确认、长按删除、空标题 toast。
- **设置页第一轮（2026-12-17 真机）已做**：抽屉「设置」进入/返回；8 组标题/顺序/初始全收起；展开收起+箭头 90°/150ms；展开后 `bringIntoView`（识别方式+日历与同步时标题滚到顶部附近，诊断长组尽可能向上滚到 clamp）；页面滚动到「保存」；「其他入口」帮助弹窗点开/「知道了」关闭；点已勾 AI 开关出现「该功能暂未适配」toast 且不变；点「保存」toast 且不保存、不退页；临时方向驱动下设置页横竖多轮保持展开态/滚动/进程，随后已删除驱动并重装 365545 字节干净包，12s 后仍竖屏。其余未适配控件未逐个真机点按（同 handler），其余 3 个帮助弹窗仅代码接线，不能算逐个通过。
- 未做（不冒充）：设置页的保存/偏好写入与所有底层能力（AI/OCR/模型/系统日历/提醒/ntfy/同步/对账/备份导出/配置码/主题换肤/更新检查/权限跳转/关于/隐私/引导/体检/日志）；全部日程、对账、同步/冲突、体检/关于/隐私/引导/导入导出/配置码/模型/ntfy 等其余原版页面与功能；OCR/截图识别/AI/ntfy/系统日历/提醒/权限/同步；状态灯真实计算（现为原版默认静态文案）；未做与 Android 的像素级并排量测（设置页仅结构/文案对照，细节未量测）。
- 已清除（此前被本人否决）：勾选完成、自创「横/竖」按钮、自创简化表单/卡片/副标题/配色、占位启动页与「鸿蒙原生版启动中」用户可见文案。`harmony/REPLICA_STATUS.md` 第二节列出反例与 grep 自查。


## 3.22.0 基线 + 系统日历数据底座（2026-12-17 17:20 真机）
- 蓝本换成 Android **3.22.0**（已发布 tag `v3.22.0`）：首页 `v3.22.0`、设置版本提示 3.22.0、`AppScope/app.json5` `versionName 3.22.0`/`versionCode 32200`；`REPLICA_STATUS.md` 第 〇 节列了 3.21.9→3.22.0 的实际用户可见差异（新增同步页/冲突页/设置跨设备同步组）。
- 新增 `harmony/API_PROBE.md`（按 SDK d.ts 实测/核对官方能力：CalendarKit、ReminderAgent、NotificationKit、Preferences、权限授予方式）。
- 新增 `entry/src/main/ets/data/CalendarStore.ets`：**真实读写系统日历**（`calendarManager.getCalendarManager(ctx).getCalendar()` 默认日历；`getEvents()`；按 description 的 `[bellnote]` 标记筛本应用待办；`addEvent`/`updateEvent`/`deleteEvent`；`reminderTime` 取 Preferences `remindMinutes` 默认 1440,60）。`module.json5` 声明 READ_CALENDAR / WRITE_CALENDAR（user_grant，运行时申请）+ PUBLISH_AGENT_REMINDER。`Index.ets` 的读/新建/改已有/删全部改走系统日历；旧 Preferences `todos` 一次性搬进系统日历（本轮无旧数据、未验迁移）。
- **真机已验**（截图 `evidence/80–94`，hilog tag `BellnoteCal`）：权限弹窗→允许；空列表；新建「日历自测-数据底座」→ `addEvent id=273` → 首页出现；重启/重装后 `getEvents count=1` 仍在；点卡片回填编辑→保存→`updateEvent id=273`、count 仍 1；确认弹窗→删除→`deleteEvent id=273`、count=0、首页空；快速记「明天17:17 提醒自测」→编辑回填→保存 `addEvent id=274`。测试事件 274/275 最终删光，`getEvents count=0`（94，停在干净首页）。
- **提醒未通**：日历事件 `reminderTime` 已写；到点系统日志 `ANS_REMINDER: Not allow to notify[com.huawei.hmos.calendar]`，截图无通知（系统日历 App 通知被系统关）；改试 `reminderAgentManager.publishReminder` 报 `1700002`（普通应用需在 AGC 申请「代理提醒」开放能力，否则上限 0）。最终代码回到 Android 模型写日历 `reminderTime`（不调 reminderAgentManager；提醒代理试验代码与未使用的权限声明已移除，等权益批了再做）。**等本人选：打开系统日历通知 / AGC 申请代理提醒权益。**
- 构建：`build_data_final.log` `BUILD SUCCESSFUL`；unsigned 366,968 B sha256 `546714D0…`；signed 403,130 B sha256 `FF3A8C12…`；`verify-app success`、`install bundle successfully`。**不是全量 1:1；设置保存/其余页面未做；独立审查未审查（子代理配额失败）。**

## 独立审查返工（2026-12-17 17:30）
- `harmony-data-review` 对 `65201c0` 给出 **5 个阻塞**；下一提交已修：重复规则用 `EventFilter.filterByTime`+`eventKeys(recurrenceRule)` 能读回（真机：每天→重启仍每天→改回不重复会 delete+readd 清掉）；`addCalendarTodo` 同标题+同开始时间去重；`loadCalendarTodos` 返回 ok/items，读失败保留旧列表并提示；hilog 不再打标题/备注；保存/删除防连点。
- 证据 `harmony/evidence/95–101`（重复每天→重启→回填→改回不重复→清理）；最终 `getEvents count=0`。**提醒仍被系统权限/AGC 权益阻塞，等本人选路线；权限拒绝/迁移/其余重复频率仍未真机验。**

## 第二轮复核返工（2026-12-17 17:33，`7daf183`）
- 复核 `b5fc000` 仍有 4 阻塞：改回不重复 delete→add 非原子（丢数据）；按同标题+同时间查重吞合法重复待办；带 key 读失败静默降级丢重复语义；更新后核对读失败仍报成功。`7daf183` 已改：先 add 新后 delete 旧（失败回滚）；迁移用 identifier 幂等、普通新建不去重；读失败不降级 ok=false；核对失败返回失败。真机回归 evidence 102–104（每天→重启→改不重复→新 279 建好删旧 278→freq=-1→删 279→count=0）。失败注入/真实旧数据迁移未验，等第三轮复核。

## 第三轮复核返工（2026-12-17 17:35，`0391f35`）
- 复核 `7daf183` 仍有 1 阻塞：先 add 后 delete 的崩溃窗口会留两条重复待办。`0391f35` 改为先持久化 pending `{oldId,newIdentifier}` → add 新（带 identifier）→ delete 旧；载入/启动时 `reconcilePending` 对账收尾（新旧都在删旧；新不在保留旧；旧不在清 pending）。真机 evidence 105–106：每天 280→重启仍每天→改不重复→新 281 建好删旧 280→freq=-1→删 281→count=0。失败注入/崩溃恢复未真机验，**第四轮复核：无阻塞（0391f35，审查员 harmony-data-review）**。

## 设置页保存局部真接线（2026-12-17 17:40）
- 参考 `SettingsActivity.saveSettings()`：**提醒列表**输入（TextInput，按 `, ， 空格 、` 切分、>0 去重最多 3、空退 `1440,60`，写 `remind_list`）与**「显示今天进度条」**复选框（写 `day_progress_visible`，首页今天进度条按它显示）已经真写 Preferences 并在首页生效；「保存」→ flush → toast（「设置已保存（提醒：… 分钟前）」，缩短诚实版）→ 回首页。
- `CalendarStore.readRemindMinutes()` 改读 `remind_list` 并同样解析/默认，新建/改事件写 `reminderTime` 时用新值。
- 真机 evidence 110–130：勾掉→保存→首页进度条消失；重进未勾；输入 `1440,60,30,5`→规范化 `1440,60,30`；long-press 全选改回 `1440,60`；勾回→进度条恢复；杀进程重启后设置仍在（129）；测试待办 282 已删（130）。
- 其余控件（截屏监听、对账、目标日历、AI/主题/更新/权限按钮等）仍未适配，保持原版外观+「该功能暂未适配」；不写假开关。

## 「关于 Bellnote」页（2026-12-17 17:45）
- 新增 `pages/AboutPage.ets`（AboutActivity + activity_about.xml 对齐）：深色 ActionBar「关于 Bellnote」+ 返回；图标/名称/版本 3.22.0 (32200)/tagline；信息卡 5 行（版本、开发者 Mentos、反馈入口、项目主页、MIT License）；隐私说明；「反馈问题（附诊断包）」按钮（FeedbackActivity 未做 → 保留原文案，toast 未适配）；「在 GitHub 上查看」；版权 © 2026 Mentos。
- 设置→版本信息→关于 Bellnote 进入；返回回到设置且保留展开/滚动；系统返回回首页。反馈/项目链接 `UIAbilityContext.openLink`，失败按原版 toast/复制剪贴板。
- 真机 evidence 131–136；构建 build_about1.log；HAP unsigned 421,913 B `81FFBE9B…` / signed 462,966 B `3E272EBC…`。未验：openLink 拉起浏览器、剪贴板回退、像素同 Android 并排。

## 隐私政策页 + 提醒打通（2026-12-17 17:50）
- 新增 `model/PrivacyText.ets`（正文逐字取自 Android 3.22.0 PrivacyText.BODY，3517 字）与 `pages/PrivacyPage.ets`（activity_privacy.xml）：ActionBar「Bellnote」+ ←、`隐私政策` 24 bold、`最后更新：2026-11-12`（照 XML 静态字）、可滚动正文 14sp、底部「我知道了」→ 回设置。设置→诊断与帮助→隐私政策 真跳页；返回保留设置展开与滚动。evidence 137–140。
- **提醒（本人选 A）**：平板 设置→通知和状态栏→应用→「日历」打开通知（evidence 148）。再建「明天17:50 通知回归2」（reminderTime=[1440,60]），17:50 截到日历提醒横幅「通知回归2 / 明天 17:50-18:05 / 不再提醒 / 稍后提醒」（`155_reminder_banner_5.jpeg`）。**「双提醒」现在能真实弹**（依赖系统日历通知开关）；测试事件 283/284 已删（156）。
- 构建 build_privacy1.log；HAP signed 486,817 B `5C4803BF…` / unsigned 447,054 B `09814C28…`。

## 全部日程页（2026-12-17 17:55）
- 新增 `pages/AllEventsPage.ets` + `CalendarStore.loadAllCalendarEvents/deleteAccessibleEvent`：抽屉「全部日程」真跳页；读 [-7天, +120天] 全部可访问日历事件（getAllCalendars 只含本应用可访问日历 → summary 诚实写「来自 Bellnote 可访问的日历」）；按天分组、卡片显示标题/时间/来源；点卡片 ActionSheet 编辑/删除（非本应用事件多「纳入 Bellnote 管理」→ 未做账本 → toast 未适配）；编辑复用编辑页，返回/保存回全部日程；删除弹原版确认并真删。
- 真机 evidence 157–164：空态→快速记建事件→列表 1 条→ActionSheet→编辑并返回→确认删除→空态→首页。构建 build_alle1.log；HAP unsigned 500,799 B `3F716765…` / signed 540,589 B `D8F59773…`。未做：纳入管理、非本应用事件、全天、长列表滚动、编辑保存路径、像素并排。

## 设置页「检查更新」手动检查（2026-12-17 18:00）
- 设置→版本信息→检查更新 改为 `SettingsPage.checkUpdate()`：http GET Gitee 固定 version.json（UA Bellnote/3.22.0，8s 超时）→ 已是最新 toast「已是最新版（3.22.0）」/ 失败原版提示 / 有新版弹「发现新版本」（去下载 openLink、以后再说）。`module.json5` 加 ohos.permission.INTERNET。
- 真机：165 截到「已是最新版（3.22.0）」。未验：失败/有新版/去下载。**没做**：启动自动查更新、更新日志、新版卡片。

## 启动自动检查更新（2026-12-17 18:05）
- `Index.aboutToAppear` → `autoCheckUpdate()`：写 `run_version_code`=32200，静默 GET Gitee version.json（8s），存 `update_latest_*`；`versionCode<=32200` 不弹；有新版且未 dismissed → AlertDialog「发现新版本」/去下载（openLink）/以后再说（记 update_dismissed_code）。失败只写 hilog BellnoteUpdate。
- 真机冷启动 hilog `auto check latestCode=32200 lastRun=0`；无弹窗（已是最新）。
- **没做**：刚更新完弹更新日志；有新版/失败/去下载等分支未真机验。构建 build_update2.log；HAP signed 561,508 B `40CB4F5C…` / unsigned 520,068 B `EE5D1D75…`。

## 外观「进度条」样式（2026-12-17 18:05）
- 设置→外观→进度条 可点 ActionSheet「整卡铺色 / 条状进度条」，选中即写 `ended_style` 立刻生效（对齐 Android setupEndedStyleSpinner）。
- 首页 bar 模式：整卡铺色透明，底部 3vp 进度条（进度百分比宽；结束 MUTED 0.55，否则 PRIMARY 0.95），已结束显示「已结束」；wash 原样。Index 读 `ended_style` 并在 leaveSettings 重读。
- 真机 evidence 167–173：进行中卡片 wash→改 bar→底部进度条+整卡铺色消失→改回 wash→删测试待办 count=0。未验：已结束文字/灰条、重启保留、像素并排。构建 build_style1.log。
- 补验（evidence 174–177）：已结束待办 wash 整卡灰铺色→bar 底部灰线+「已结束」→杀进程重启仍 bar→切回 wash 并删测试待办 287（count=0）。

## 更新完弹更新日志（2026-12-17 18:05）
- `Index.autoCheckUpdate`：lastCode>0 且 32200>lastCode → delay 600ms 弹「已更新到 3.22.0」+ prettify(CHANGELOG_3220) + 知道了；新增 `model/Changelog.ets`（CHANGELOG 3.22.0 节原文）。aboutToAppear 异步链里立刻 show 弹不出（踩坑），所以延后 600ms。
- 真机模拟：hdc 拉 Preferences 改 `run_version_code=32109` 推回再启动 → 弹窗（179）→ 知道了（180）→ prefs 回 32200，hilog lastRun=32109。**AlertDialog 长正文底部被截（Android 是滚动对话框）→ 已知差异，未做滚动。**

## 「运行体检」页（2026-12-17 18:14）
- 新增 `entry/src/main/ets/pages/HealthPage.ets`（`HealthActivity` + `activity_health.xml` + `item_health.xml` 对照）：深色 ActionBar「运行体检」、summary 卡、条目卡、最近状态、重新检测、检测时间。设置→诊断与帮助→运行体检、首页健康 chip 都进该页；从设置进返回回设置（保留展开/滚动），从首页进返回回首页；系统返回同。
- 只做鸿蒙官方 API 能真实判定的 3 项：日历权限（`abilityAccessCtrl.checkAccessToken`）、目标日历（`calendarManager.getCalendar()`）、通知权限（`notificationManager.isNotificationEnabled()`），文案/状态按 HealthCheck 规则；另显示「最近状态」三行（读 Android 同名 Preference 的默认值）。**不显示/不仿造**：截屏服务、云端模型、本地模型、自动补查、后台、自启动（缺 6 项）。读失败显示「无法判定」，总览标题「有 N 项无法判定」（Android 的 else 会显示一切正常，这里为诚实改了）。
- 真机 evidence 181–194（181 首页 chip 进页真实三项正常；182 重新检测时间变 18:11；184–187 设置路径与返回；188 系统返回；189–192 临时模拟开关验通知关/日历拒/读失败 UI 分支，之后开关源码已删、测试键清掉并重装干净包；193/194 干净包最终体检页与首页）。hilog `BellnoteHealth: health checked count=3`。
- 构建 `build_health_final.log` BUILD SUCCESSFUL；unsigned 606,272 B SHA-256 `BA31C5DD…F815954A4`、signed 641,815 B `B78638D9…7E597C2`；verify-app success、install bundle successfully。
- 未做/未验：真实去系统设置关权限/通知（只验了模拟 UI 分支）、空态截图、点条目弹窗、像素并排、首页 chip 文字未接真实结果。

## 「日历对账」页 + 本地账本（2026-12-17 18:30，第 12 轮）
- 新增 `entry/src/main/ets/model/ReconcileModel.ets`（`LedgerEntry` / `DiffItem` / `ReconcileReport` / `compare` / `describeChange` / `sameTitle`，逐行照 Android `Reconciler.kt` + `TitleKey.kt`）、`data/TodoLedger.ets`（Preferences `bellnote_harmony` 里的 JSON 键 `todo_ledger` 账本 + 基线/上次对账键）、`data/ReconcileEngine.ets`（`runReconcile` + `applyMissing/Extra/Changed/Removed`）、`pages/ReconcilePage.ets`（`ReconcileActivity` + `activity_reconcile.xml` + `item_diff.xml` 对照）。
- **账本**：`[{id,title,startMillis,durationMinutes,note,repeat,eventId,source,createdAt,updatedAt}]`，字段对齐 TodoSpec + 日历事件 id。首次对账（`reconcile_baseline_done=false`）把日历里现有本应用待办收为 `source=baseline` 基线；App 内新建/编辑/删除（含「全部日程」里删除）成功后同步账本：`recordLedgerNew` / `ledgerAfterUpdate` / `ledgerRemoveByEventId`（对齐 Android `TodoStore.record/updateByEventId/markDeletedByEventIds`）。未做同步 → 不存墓碑/同步版本、无 pendingSyncIds。读账本失败 (`loadLedger → null`) 不当空账本。
- **对账**：读日历失败不当作空；首次基线导入 → 比对 → 写 `reconcile_last_at`/`reconcile_last_summary`（Android 同名键，HealthPage「最近状态」可读）。四类差异（缺/改/多/删）徽章颜色、文案、排序照 Android；四个修复按钮按类型有才亮，点击后真的写/删/改系统日历并回写账本，toast `已补齐/已清理/已修正/已从清单移除 N 条`。缺权限态文案照 Android；读失败会清空旧差异并把按钮置灰（比 Android 保守）。
- **入口**：抽屉「对账」→ 返回回首页；设置 → 日历与同步 →「立即对账」→ 进对账页（`SettingsPage.onOpenReconcile`），返回回设置并保留展开/滚动（`UiState.reconcileFromSettings`）。
- 真机 evidence `harmony/evidence/195–226`（27 张）：首次空/新建一致（195/196）、首次基线导入（197，hilog `baseline imported=1`）、四类差异（198，hdc 改 `todo_ledger` 造）、四个修复逐个生效（201–206，hilog `addEvent 290` / `recreated 288→291` / `deleteEvent 289` / `applyRemoved done=1`）、设置入口与返回（208–210）、真实缺权限态（`atm perm -r -b com.azure.bellnote`，212）与重新允许（213）、读失败只用临时开关验过（215/216，源码已删 grep 0、测试键已清、重装干净包）、App 内编辑同步账本（293→294，224）、最终空账本空日历一致（225/226）。测试事件 288–294 已全部删除、账本 `[]`、设备停在干净首页。
- 未做/未验：定时对账（设置里复选框/间隔仍静态）、有差异发通知、修复失败分支/多条同类差异一次修、真实在系统日历 App 手改手删造差异、像素并排、对账页旋转专项。**独立审查：未审查（待总管派）**。
- 构建 `harmony/build_reconcile_final.log` BUILD SUCCESSFUL；HAP 指纹见回执 `回执/2026-12-17_1845_鸿蒙原生版_对账.md`。

## 对账独立审查返工（2026-12-17 18:45，第 12 轮返工）
- 审查员对 `9e84477` 提 **2 个阻塞**（均应修）已修：① 日历写成功、账本没写成功时仍 toast 成功 / `ledgerAfterUpdate` 找不到行默默返回 true / 对账修复写账本失败只 hilog，下一轮会拿旧账本把合法待办判成「多 / 已删」；② 账本 JSON 语法合法但结构不对（非数组 / `[null]` / 缺字段 / 字段类型错）被当空账本 → `baseline_done=true` 时日历事件全判「多」可被清理。
- **① 可恢复写入**（新增 `data/TodoOps.ets`，改 `TodoLedger.ets` / `CalendarStore.ets` / `ReconcileEngine.ets` / `Index.ets` / `AllEventsPage.ets` / `ReconcilePage.ets`）：
  - 新建 / 编辑 / 删除（含全部日程删除、对账四个修复）统一走 TodoOps：**写日历前**把 `{op, oldId, newId, identifier, 完整 TodoSpec, ledgerId, calendarDone}` 落 Preferences `todo_pending_ops` → 日历成功记 `newId/calendarDone` → 写账本 → 成功才清 pending。日历写用稳定 identifier（复用已有 `addCalendarTodo` 的 identifier 认领 / `updateCalendarTodo` 重建清重复时带同一 identifier）。
  - `recoverPendingTodoOps`：启动（`Index.loadTodos`）、进对账（`runReconcile`）、再次保存/删除前调用；按 eventId / identifier 在日历找回事件，按 ledgerId / oldEventId 回填账本 eventId（幂等）；add/update/delete 分别收尾（日历没落地就撤 pending；日历已删就补删账本）。仍有 `remaining>0` 或 pending 存储读失败 → `runReconcile` 返回 `error='pending'`，页面清空差异、4 个修复按钮全灰（**不拿旧账本启用「多/已删」修复**）。
  - 日历成功但账本失败：`TodoOpResult.calendarWritten=true` 且 `ok=false`；Index 不再 toast 成功，改为「日历已写入，但本地清单没记上，稍后再试」/「日历已更新，但本地清单没记上，稍后再试」/「日历已删除，但本地清单没删掉，稍后再试」（全部日程删除同）。
  - `ledgerAfterUpdate` 改返回结果码：找不到 oldEventId 的行返回 `LEDGER_WRITE_NOT_FOUND`（不再默默 true）；TodoOps 显式改为按新 eventId `recordLedgerNew` 记一行（日志 `ledger row missing for old event; record new instead`），不 toast 一个静默成功。对账修复按 `ledgerId` 精准回填（同标题同时间的合法重复不串行）。
  - `updateCalendarTodo` 改返回 `CalendarWriteResult{status: OK | FAILED | UNVERIFIED, eventId}`：`updateEvent` 抛错=没写（FAILED，撤 pending）；updateEvent 成功之后的核对读失败 / 旧事件删没删清不楚 / 重复没清掉=已写入但未核实（UNVERIFIED，继续回填账本但 toast 改为「日历已更新，但没核对成功，请稍后重新对账确认」，不报「已更新」）。修改 `updateCalendarTodo` 的 `identifier` 可由上层传入，保证重建时 pending 与 TodoOps 同一个 identifier。
  - 审查员非阻塞：`baselineDone` 改三态（true/false/null），读到非布尔或读失败 → `error='baseline'` 整轮报错（不当首次重新导基线）；点修复前先重新对账（`ReconcilePage.repair` 先 `reconcileAndRender` 再取最新 `this.diffs` 目标，不用点击前缓存）；修复部分失败 toast `已补齐 N 条，失败 M 条`（四个 apply 改返回 `RepairResult{done,failed,error}`）；读失败时 summary 改「对账失败」。`compare` 与 Android `Reconciler` 一样只比 标题/开始时间/时长/重复，**不比 note**（已在 ReconcileEngine 头部如实记录，未改 Android 对齐口径）。
- **② 账本强校验**：`loadLedger` 解析后强制 `Array.isArray`，逐条必须是非 null 对象且 `id/startMillis/durationMinutes/createdAt/updatedAt` 为有限 number、`title/note/repeat/eventId/source` 为 string；**任一条不合格整份返回 null**（不跳过坏元素），走既有「读账本失败」路径：`error='ledger'`、清差异、4 个修复按钮灰、不进修复。空串（从未写过）仍为 `[]`。
- **真机回归**（MatePad 11.5 / API26，2456×1600，evidence `227–239`）：新建「ReworkT1」→ 账本 `eventId=295` / pending `[]`（227）；编辑时长 60→160 → 账本跟到 `eventId=296`、pending 空（228）；对账 `清单 1 条 · 日历 1 条`、一致（229）；hdc 改 `todo_ledger` 为 `[null]` / `{"a":1}` / `{"}` 三种 → 均显示「对账失败 / 对账失败：读账本出错了，稍后再点一次」、summary「对账失败」、无差异、4 修复灰（230–232）。
- **失败注入**（临时把 `saveLedger` 改成 `return false`，`build_rework_inject.log`；**随后已删除注入并重建干净包**，grep `FAIL-INJECTION` 0）：新建「ReworkFail1」→ 日历 `addEvent id=297` 已成功、账本仍只有旧行、pending 里 `{op:add, newId:297, identifier:…, calendarDone:true}`（233 toast「日历已写入，但本地清单没记上，稍后再试」）；进对账 →「对账失败：上次的修改还没记进本地清单，稍后再点一次」，**无差异、4 个修复按钮全灰**（234）；换回干净包重装重启 → 启动收尾自动把 `eventId=297` 回填账本、pending 清空（235 对账 `清单 2 条 · 日历 2 条` 一致）。另用 hdc 删掉一条账本的 eventId 行后编辑该待办 → hilog `ledger row missing for old event; record new instead`、账本按新 eventId（298）重记一行（236）。
- 删除回归：App 内逐个删除两条测试待办 → 账本逐条移除、pending 空；最终 `todo_ledger=[]`、`todo_pending_ops=[]`、`reconcile_baseline_done=true`、`reconcile_last_summary=一致`，hilog `getEvents count=0`、`reconcile local=0 calendar=0 diffs=0`（237/238/239，设备停在干净首页）。
- 纯逻辑脚本：`harmony/scripts/reconcile_rework_logic_check.py`（Python 镜像 `loadLedger` 强校验 / baseline 三态 / pending 收尾状态机，无第三方依赖）→ `PASS 27/27`。**注意它是镜像清单、不是编译后的 ArkTS 单测**；真机证据见上。
- 构建 `harmony/build_rework_final.log` BUILD SUCCESSFUL；最终干净 HAP：unsigned 782,349 B SHA-256 `D45E599E617CFCC916A1C0BE35AA5EBA8CF67941168D78175D555FDE2CD78864`；signed 823,366 B SHA-256 `42420D9BCC88CFBF64CB89739C656E15E22BB628EA5B3CE5D7B1139865ACE4EE`；`verify-app success`、`install bundle successfully`。
- **未验 TODO**：真实账本 Preferences 写失败（注入是让 `saveLedger` 返回 false，不是磁盘/权限异常）；日历 `updateEvent` 抛错、核对读失败（UNVERIFIED）分支未真机触发（代码有）；日志/中断在 pending 各阶段之间崩溃的每种时序未逐一注入；账本读失败只验了 `[null]` / `{"a":1}` / `{"}` 三种，空字段/类型错等其余形态由脚本镜像覆盖；`baselineDone` 读失败/非布尔未真机触发；修复前重新对账与部分失败 toast 未造多差异真机点按；`compare` 不比 note 为 Android 对齐口径。**独立审查：待复核（本轮为审查返工，未 push、未改版本号）。**

## 首次隐私同意 Gate + 新手引导（2026-12-17 18:58，第 13 轮）
- 新增 `entry/src/main/ets/pages/OnboardingPage.ets`（Android `OnboardingActivity` + `activity_onboarding.xml` 的六页：记法 →「如何实现」900ms 原地换词「先授权，再开始」+ 权限清单 → 截图识别（可选；DeepSeek API Key / 视觉模型，prefill `deepseek_api_key` / `deepseek_vlm_model`）→ 写进哪个日历（+ 原版「日历不止一个？」帮助弹窗）→ 用着不顺手，随时说 → 可以开始用了）；底部进度点 +「下一步」/「开始使用」；完成写 `onboarded=true`（Android 同键）。新增 5 个从 Android vector 转的 `ic_onb_*.svg`（只需 48dp 的 primary 着色版）。
- 启动流程：`Index.aboutToAppear → bootstrap()` 先读 `privacy_accepted`；没同意只显示隐私弹窗（不 `loadTodos`、不申请权限、不查更新）。弹窗标题「隐私与数据」、正文逐字 `PrivacyGate.SUMMARY`、按钮「查看全文 / 不同意 / 同意」；「同意」写 `privacy_accepted=true`；「查看全文」→ `PrivacyPage` gate 模式（底部按钮变「同意并继续」，点了记同意；返回/系统返回不记同意，弹窗仍挡）；系统返回键在弹窗期间被 `onBackPress` 拦；「不同意」→ `UIAbilityContext.terminateSelf()` 真退到桌面（Android `finishAffinity`），再启动仍弹。同意后：`onboarded=false` → 自动进引导（对齐 Android `MainActivity.onCreate` 的 `if (!Prefs.onboardingDone) startActivity(OnboardingActivity)`）；`onboarded=true` → 正常加载首页。
- 接线：日历读写 → `abilityAccessCtrl`（复用 `ensureCalendarAccess` / `hasCalendarAccess`）真系统弹窗，允许后行变「已开启」；未开时「下一步」灰 0.4，点按 toast「先把日历权限开了才能继续」。通知 → `notificationManager.requestEnableNotification` 真弹窗，状态变「已开启」。读取相册 / 截屏服务（无障碍）/ 选日历 / 「打包诊断并反馈」保留原文案，点按 toast「该功能暂未适配」。完成时非空 API Key、模型写 Android 同名键并 `onboarded=true`。设置→诊断与帮助→「新手引导」改走 `tonalButtonOpen('onboarding')` 真进页；返回回设置并保留展开/滚动；「开始使用」一律回首页。
- 真机（MatePad 11.5 / API26 / 2456×1600 横屏；evidence 240–289，提交前细表见回执）：卸载重装 → 首启 Gate（240）→ 返回键仍挡（241）→ 不同意退出桌面（242）→ 再启仍 Gate（243）→ 查看全文/同意并继续（246）→ 返回仍 Gate（247）→ 同意 → 引导 6 页（248–264）→ 开始使用回首页（265）→ 杀进程重启只进首页（266）；设置→诊断与帮助→新手引导 进/返回保展开（270/271）、走完回首页（274）；模拟已有用户（`onboarded=true`、`privacy_accepted=false`）→ Gate → 查看全文 →「同意并继续」→ 直接回首页不再引导（275–277）；`atm perm -r` 真重置日历权限 → 首页提示（279）→ 引导日历「未开启」/下一步被拦（281a/281）→ 行内系统弹窗允许 → 已开启（285）→ 走完回首页（286）→ 重启后 clean home（287）；首页体检 chip 仍进/返回（288/289）。
- 实测踩坑并已修：ArkUI `@Builder` 按值传参不随 `@State` 刷新 → 步骤 2 标题停在「如何实现」、允许后行仍「未开启」（`251_before_fix_builder_param_stale_after_allow.jpeg` 是修前）；把标题和行内状态文本改为 builder 内直接读 state 后修好（253b / 285）。
- 已知缺口（未做/未验）：Android 的逐元素淡入/上浮错峰动画（`staggerContent` / `popHero` / 页面滑入）与左右拖动整页跟随/回弹（`SwipeDeck`）未做，只做了按钮 + 进度点；「选日历」只显示本应用默认「待办」日历（`getCalendar()` 只给 id、无 displayName；不能选别家日历），点按 toast 未适配，无「＋ 新建本地日历…」项；反馈未接 FeedbackActivity；未申请相册/无障碍；**真机实测系统里拒绝日历权限一次后，再 `requestPermissionsFromUser` 不再弹窗**（同日首页拒绝后引导页点行无弹窗、返回 false）→ 当前只能去系统设置手动开，未做设置跳转；未做旋转/竖屏专项、与 Android 同尺寸并排/像素量测；自定义 API Key/模型输入保存未真机键入验证（完成时写入了默认 `deepseek_vlm_model=deepseek-flash`）；`onboarded=false` 只在冷启动自动进引导，引导被返回后本次进程不再自动弹（避免 Android `onResume` 循环）；隐私弹窗是页内自绘（不是系统 `AlertDialog`），非像素级；隐私页正文照抄 Android 原文（含「手机」「SharedPreferences」等词）未改。**独立审查：未审查（待总管派）。**
- **2026-12-17 19:42–19:52 审查返工（evidence 316–322）**：`SyncLocalException` 错误分类（本机错不 markSeen、游标不动、ok=false）；所有同步入口先 recoverPendingTodoOps（pending 未清 → pending-unsynced）；模块级 AsyncMutex 串行 create/join/disable/recover/export/inspect/apply/sync + syncing 时 UI 禁用导出/导入/停用；新增 SyncGuard 把冲突未决的本地改/删在 TodoOps 入口拒绝并 toast（Index/ReconcilePage 提示）；ApplyReport 保留真实成功数、部分失败报「N 条没写进日历/账本，会重试」且 syncNow ok=false/apply-partial；loadLinks/loadBaseline/loadVersions fail-closed。真机：新建→快速记→立即同步成功（316）；坏 links/baseline/versions/pending 注入各自报真实失败（317–319）；注入并发版本后删除/编辑均被拒并 toast（320）；清理回干净首页（321）。未真机验：并发互斥点按、日历写失败部分落账；未改：ledgerId 复用、自动同步文案、自动同步/冲突页。
- **2026-12-17 19:53–20:00 复核残留返工（evidence 323–327）**：错误分类改白名单（白名单外一律本机错误不 markSeen/游标不动/ok=false）；loadVersions 加语义校验→version-read-failed；SYNC_GATE 抽到 sync/SyncGate.ets，TodoOps 公开入口与 ReconcileEngine 4 个 apply 也走同一闸门（SyncEngine/Reconcile 持闸门时调 *Core）；applyRemoved/applyMissing 每条 ledgerId 查冲突、命中跳过并返回 conflict-pending；SyncGuard 改返回码，读不出状态→sync-state-unreadable 保守拒绝，Index/AllEvents 提示；describeNetError 补本地错误人话。真机：新建→快速记→同步成功（323）；语义坏 versions→读取失败页（324）；bad links/pending 仍拒；冲突注入删除被拒（325）；清理回干净（326）。未真机验：并发互斥、对账冲突跳过、unreadable 写入口。未改：ledgerId 复用/自动同步文案/分片上限。
- **2026-12-17 20:02–20:06「处理冲突」页（round 17，evidence 328–334）**：新增 `pages/SyncConflictPage.ets`（照 Android SyncConflictActivity + activity_sync_conflict/item_sync_version：版本 A/B 卡、整条内容 describe、确认框「就选它」、空态「没有待处理的冲突。」）；`SyncMath.SyncLedger.resolve` + `SyncEngine.conflictOutcomes()/resolveConflict()`（选 head→新版本覆盖所有旧分支→materialize 写回日历+账本）；`SyncPage`「处理冲突」→ `Index.screen='syncConflict'` 路由/返回刷新。真机：注入并发冲突→进页见 A/B→选 B→确认→toast「已选用 版本 B…」→空态→同步页冲突 0/版本 3→首页标题变 B（328–332）→立即同步成功→删待办/停用回干净（333）。未真机验：选 A/墓碑/>2 版本/apply-partial 等。
- **2026-12-17 20:08–20:13 自动同步（round 18，evidence 335–337）**：新增 `sync/SyncAuto.ets`（1500ms 防抖、单飞+rerun；runner 在 SyncEngine 注册，isEnabled→syncNow；失败静默写 prefs）；触发：Index.aboutToAppear/onPageShow（启动/前台）与 leaveSettings（回首页）、TodoOps 公开 add/update/delete/recoverPending 成功、SyncPage 新建/加入/导入成功、SyncConflictPage 选用成功、ReconcilePage 修复成功。真机：新建空间→等 4s 即已发送；保存快速记「R6自动同步待办」不点立即同步→prefs success 时间更新、同步页显示上次成功（335）；杀进程重启 6s 内 success 时间再更新（未开同步页）；停用后加待办 5s 无成功记录（不再自动同步）；删两条测试待办、ledger/pending 空、getEvents count=0（336）。未验：后台恢复 onPageShow、断网失败静默、并发排队/防抖合并。
- **2026-12-17 20:15–20:18「系统日历全部待办」平台探明（round 19，evidence 338–341）**：SDK 注释 getAllCalendars 只返回本应用创建/默认日历；真机探针（新增 sync/CalendarScopeProbe.ets）读到 1 本 phone/local/Phone，试建本应用第二本本地日历「同步日程」成功（建后 2 本）并已删除、再探针回到 1 本。结论：鸿蒙普通应用读不到其它应用/系统账号日历 → Android「系统日历全部待办」范围**平台限制未实现**（保留单选入口 + 红色提示 + 点新建弹窗说明实测数字；v2 配对码加入仍 calendar-unsupported）；不伪造。createCalendar 已证可行（将来可作「同步日程」镜像落点）。
- **2026-12-17 20:18–20:22「分享配对码」（Share Kit，round 20，evidence 342–344）**：`SyncPage.shareCode()` 用 `@kit.ShareKit` systemShare：SharedData(plain-text record：原 Android 分享文案含配对码) + ShareController.show(ctx,{}) → 系统分享面板（华为分享/微信/QQ/备忘录/DSH Go/MeoW/复制…）；失败 catch → copyCode()（剪贴板+原 toast）。不写文件/日志。真机：新建空间→点分享→面板弹出（342，背景配对码区域已涂灰）→返回关闭→同步页→停用→首页干净（343）；未验：真正发给另一设备、兜底路径、面板内复制。

## 明暗换肤（2026-12-17 20:29–20:45，第 21 轮，evidence 345–370）

- **设置→外观→明暗** 真接线：跟随系统 / 浅色 / 深色（Android 原文案），选中即写 `theme_mode` 并立即换肤（toast「外观：<label>」）；「配色主题」仍静态「墨黑（默认）」，本轮未动。
- 新增 `entry/src/main/ets/theme/Theme.ets`：Ink overlay 浅/深两套色值（primary/primaryDark/onPrimary/accent/windowBg/surface/card/cardStroke/divider/textPrimary/textSecondary/chipBg/iconBg/danger/ok/warn/muted/navBg），页面颜色统一读 `T.*`；Index 用 `bellnoteThemeEpoch` 奇偶分支整套重建（≈AppCompat recreate，设置展开态/滚动保留）；EntryAbility `bootTheme` 首帧前定色 + `onConfigurationUpdate`/`onForeground` 跟随系统深浅（`configuration.colorMode`），`ctx.setColorMode` 同步系统控件；状态栏底色/字色跟主题。
- 已覆盖（深色真机截图）：首页/编辑（宽屏同屏）、设置、关于、隐私、全部日程空态、对账一致空态、体检、同步未开启表单、冲突空态（临时入口验证后已还原源码并重新干净构建/安装）、引导第 1 页；浅色截图：首页、设置外观、toast。杀进程重启保留深色、改回跟随系统（默认）；系统由深切浅、由浅切深时 App 自动跟（hilog `BellnoteTheme` config update → effective dark）；终态 `theme_mode=system`、ledger/pending 空、getEvents count=0，系统显示模式已还原为深色。
- 已知差异/未验：底部全面屏手势小横条无 API 改色（`navigationBarColor` 只对三键导航有效；冷启动后仍是系统默认色）；ActionSheet/AlertDialog 是系统浅色组件；未逐态截图同步已开启态/冲突卡片态/引导 2–6 页/对账有差异态/全部日程有数据态；未与 Android 同尺寸并排量测；配色主题 6 套未做；独立审查未派。
- 构建 `build_theme_final.log` BUILD SUCCESSFUL；unsigned 1,550,997 B SHA-256 `4EBC6A5C43024844371FED2B095A1B932F45FFDFA2A1A1721C5AA7183C8BEE89`；signed 1,611,465 B SHA-256 `166B9349D9DFBCEE1ED150889FA40A355E9AA7B6E17BBAE19F5EE7E6D54B1149`；`verify-app success`、`install bundle successfully`。

## 配色主题 6 套（2026-12-17 20:50–21:02，第 22 轮，evidence 371–418）

- **设置→外观→配色主题** 真接线：墨黑（默认）/ 靛蓝 / 青绿 / 暖沙 / 胭脂 / 樱粉（`ThemeManager.palettes` 原文案与顺序）；选中写 `theme_palette`（默认 `ink`）→ toast「已换成「<label>」」→ 立即换色；「明暗」不变。桌面图标随配色（activity-alias）未做。
- `Theme.ets`：`PALETTES` + `PALETTE_DAY/NIGHT` 6×2 组、20 字段/组逐字取自 values(-night)/themes_palettes.xml 六个 ThemeOverlay（含 cardEdge/ripple/navBg）；`bootTheme` 读 `theme_palette`+`theme_mode`；`setThemePalette` 保持当前深浅；`setThemeMode`/`onConfigurationUpdate` 保持当前 palette。修正第 21 轮：卡片→`T.card`+`T.cardEdge`（bg_card 的 bnCard/bnCardEdge），抽屉→`T.navBg`；输入/tonal 按钮/状态 chip 仍 `T.surface`+`T.cardStroke`。
- 真机 evidence 371–418：6 套 ActionSheet 原文案（372）；每套深色 设置/首页+编辑/关于（374–391）、每套浅色 设置+首页（395–406）；toast「已换成「…」」；青绿 force-stop 重启保留（392→393）；青绿 + 明暗=浅色/跟随系统、系统深↔浅自动跟随（20:56–20:57 hilog `apply palette=teal dark=false/true`）；切回墨黑、明暗改回跟随系统，最终重启 `boot mode=system palette=ink configColorMode=0 dark=true`（418），`theme_palette=ink`、`theme_mode=system`、ledger/pending 空、getEvents count=0，干净首页。
- 未做/未验：桌面图标换色未做；各主题只逐套截了设置/首页/关于（+青绿浅↔深切换），其它页未逐套截；ActionSheet 系统浅色、底部手势条无 API 改色同 Round 21；未做 Android 同尺寸并排量测；独立审查未派。
- 构建 `build_palette1.log` BUILD SUCCESSFUL；unsigned 1,567,805 B SHA-256 `98108ADBDF5C1614D91D2389ED2B061B4B1DC4C977DACC697BAAF0CFD7C87A40`；signed 1,612,637 B SHA-256 `9E9DDA306E5589BF27BA813D216BECE19D75F91C41B895E4A84FC31BDE5D59D4`；`verify-app success`、`install bundle successfully`。

## 识别方式 · 模型设置（2026-12-17 21:04–21:16，Round 23，evidence 419–459）

- **设置 → 识别方式** 真接线：`ai_allow`（默认 true）、`ai_text`（默认 false）、`ai_image`（默认 cloud||local）三个开关点按即写 Android 同名 Preference 并刷新勾选/灰态；总开关关时子项 alpha 0.45 且点不动，点模型卡 toast「先打开上面的「允许用 AI 识别」」；云端/本地两卡状态照 `renderEngineCards`（未启用 / 已开 · 缺 Key / 已启用 · 模型名；未启用 / 已开 · 未下载 / 已启用 · 短名）并真的亮/暗+打勾。
- 新增 `pages/CloudModelPage.ets` + `pages/LocalModelPage.ets` + `model/AiSettings.ets` + `model/CloudModelList.ets`：云端页保存 `cloud_model_enabled` / `cloud_base_url` / `deepseek_api_key` / `deepseek_vlm_model`，地址校验照 `CloudEndpoint`（空→默认、去尾斜杠、只写主机名按私网补协议、公网 http 拒绝、局域网 http 弹原版明文确认），状态/警告文案照 `CloudModelActivity.renderState`，API Key 掩码；「读取模型列表」真 GET `{base}/models` 并按 `CloudModels.inspect` 标看图词（假 Key 真机弹 401）。本地页可开关 `local_model_enabled`、ActionSheet 切换 `local_model_id`（三模型原文案/大小照 `LocalModels.kt`），副标题/状态/按钮随选择联动。
- **未做**：识别调用引擎（截图/文字 AI、本地 OCR、本地推理）未移植，保存设置不会真调用模型；本地模型下载/取消/进度/试跑未移植——点「下载模型 / 开始下载 / 试跑一次」只 toast「该功能暂未适配」，不伪造进度或结果；无本地模型文件，`删除模型` 按原版隐藏。读取模型列表仅真机验了假 Key→401，成功列表/选择/空列表/404/超时未验；`harmony/scripts/model_settings_logic_check.py` 镜像 **PASS 40/40**（不是 ArkTS 单测）。
- **真机**（MatePad 11.5 / API26，2456×1600）：默认展开→文字 AI 开→总开关关灰且卡 toast→云端输入假 Key、纯文本模型红字警告、保存/掩码/401 读取失败/非法地址校验/公网 http 拒绝/局域网明文确认/云端关→force-stop 重启仍保留→清空假 Key 恢复默认 `https://api.deepseek.com`、`deepseek-flash`；本地开关开→「还要下载模型」→开始下载 toast 未适配→切换 Qwen 联动（521 MB）→两卡亮→重启保留→切回 Gemma 1B 并关；`ai_text` 恢复未勾。最终 prefs：`cloud_model_enabled=true`、`cloud_base_url=https://api.deepseek.com`、`deepseek_api_key=''`、`deepseek_vlm_model=deepseek-flash`、`ai_allow=true`、`ai_text=false`、`ai_image` 无键、`local_model_enabled=false`、`local_model_id=gemma-1b`、`todo_ledger=[]`、`todo_pending_ops=[]`，设备停在干净首页（459）。证据 `evidence/419–459`。
- 构建 `build_models_final.log` BUILD SUCCESSFUL；unsigned 1,737,114 B SHA-256 `E06810D398AA00152AE1BB56E99A41C4ED1829A666B08A286AF1A95B6EDE73DF`；signed 1,790,125 B SHA-256 `E64B790566D10EA2CA18AF9369B27B8FBE4269B0D371C8A59ACFC38248B27FEC`；`verify-app success`、`install bundle successfully`。未 push、未改 Android、未改版本号；独立审查未派。

## 备份组（导出 .ics / 备份账本 / 配置码）（2026-12-17 21:17–21:30，Round 24，evidence 460–487）

- **设置 → 备份** 四个按钮真接线（不再统一提示「该功能暂未适配」），新增 `data/BackupCodec.ets`（纯逻辑，逐字对齐 `util/ConfigCode.kt`、`util/IcsExport.kt`、`util/LedgerBackup.kt`）和 `pages/ConfigCodePage.ets`（对齐 `ConfigCodeActivity.kt` + `activity_config_code.xml`）；`SettingsPage` 的备份组改为 `backupButton`，`Index` 增加 `screen='configCode'` 路由/系统返回（保留设置展开与滚动），`UiState` 暂存 `configCodeMode`。
- **导出 .ics**（`SettingsActivity.exportIcs`）：读本地账本（`TodoLedger.loadLedger`）→ 空账本 toast 原文「账本是空的，没什么可导出」不弹选择器；非空按原版拼 `VCALENDAR/VEVENT`（CRLF、UTC `yyyyMMdd'T'HHmmss'Z'`、UID `bellnote-<id>-<startMillis>@local`、SUMMARY/DESCRIPTION 转义 `\ ; ,` 与换行、空备注不写 DESCRIPTION、重复→`RRULE:FREQ=DAILY/WEEKLY/MONTHLY/YEARLY`）→ `DocumentViewPicker.save` 默认名 `bellnote-<yyyyMMdd-HHmm>.ics` → UTF-8 写入 → toast「已导出」；失败「导出失败：…」；取消静默返回。
- **备份账本**（`backupLedger`）：与 Android 一样**空账本也弹选择器**，文件名 `bellnote-ledger-<yyyyMMdd-HHmm>.json`；JSON 字段顺序/缩进/转义逐字照原版（`app/exported_at/count/items` → `title/start_millis/duration_minutes/repeat(枚举名 NONE/DAILY/…)/source/event_id(数字)/note(空则 null)`）；只导出不导入。
- **生成配置码**：读 `theme_palette`（默认 ink）+ `ntfy_topic`（Android 同名键，默认空）；`BN1.<CRC32 后 4 位十六进制小写>.<base64url 无填充>`，内容 `v=1\x01t=<theme>\x01n=<topic>`；intro/提示/按钮文案照原版；「复制配置码」→ 系统剪贴板 + toast「已复制，粘给朋友就行」；「发给朋友」→ ShareKit 系统分享面板（文本 `用 Bellnote 的「设置 → 备份 → 导入配置码」粘贴这串：\n<code>`），面板失败退回复制。
- **导入配置码**：粘贴即校验/预览，失败原因与预览逐字照 `ConfigCode.decode` + `ConfigCodeActivity.render`（去空白、BN1. 前缀不分大小写、三段、CRC、v=1、配色必填、未知配色红字、配色/ntfy 预览）；只有通过且配色存在才启用「导入这些设置」；确认后写 `theme_palette` → `setThemePalette` 立即换肤 → toast「已导入：<label>」→ 返回设置。不改待办、日历、API Key。
- **诚实边界（ntfy 未适配）**：鸿蒙没有 ntfy 收件设置，没有可填的 ntfy 主题 → 生成时 topic 恒空、配置码只带配色（intro 仍用原版「没填 ntfy 主题，所以只带配色」）。导入别人带 ntfy 主题的码时预览写「…（ntfy 模式未适配：导入只改配色）」（**不写**原版「会打开 ntfy 模式」），只写 `theme_palette`，不写 `ntfy_topic`/`ntfy_enabled`，toast「已导入：暖沙（ntfy 主题未适配，未导入）」。
- **真机**（MatePad 11.5 / API26 / 2456×1600 / dark，evidence 460–487，详见 `evidence/487_backup_round24_verification.txt`）：备份组展开四按钮（463）；空账本 .ics toast（464）；空账本备份账本 → 选择器（465）→ 保存「已导出」（466）→ 取回 88 B JSON（467）；hdc 注入明显假账本 2 条（id 9001/9002，标题「备份自测-假数据A/B」）重启后导出：.ics picker 默认名 `bellnote-20261217-2123.ics`（468）→ 已导出（469）→ 取回 589 B（470），与 Android 算法独立期望（470b）仅 DTSTAMP 不同、其余逐字节一致；JSON picker `bellnote-ledger-20261217-2123.json`（471）→ 已导出（472）→ 取回 496 B（473），与期望 473b 仅 `exported_at` 不同、其余逐字节一致。
- **配置码真机**：生成页 ink 取出码 `BN1.c56e.dj0xAXQ9aW5rAW49`（474 布局 dump，等于独立向量）；复制 toast（475）+ 键盘剪贴板建议条显示同一串（478 截图）；分享面板出现（476）；导入页空态「先把配置码粘贴进来」+ 按钮禁用（477）；坏校验 `BN1.00000000.abc` → 原文失败原因 + 禁用（478）；teal 码预览「配色：青绿 / ntfy 主题：不带（导完还是你现在填的）」→ 导入 toast「已导入：青绿」、整页立刻变青绿、prefs `theme_palette=teal`（479/480）；再生成得 teal 码 `BN1.e53e.dj0xAXQ9dGVhbAFuPQ`（481）；带 ntfy 的 sand 码预览含「（ntfy 模式未适配：导入只改配色）」→ 导入 toast 诚实、prefs `theme_palette=sand`、无 ntfy 键（482/483）；未知配色 `unknown` 红字 + 禁用（484）；导入 ink 码恢复默认（485）。清回 `todo_ledger=[]`、`todo_pending_ops=[]`、`theme_palette=ink`，重启后干净首页（486）；设备 Download 里 3 个导出测试文件已删。
- **逻辑核对**：`harmony/scripts/backup_logic_check.py` → **PASS 47/47**（Python 镜像 ConfigCode/IcsExport/LedgerBackup + 与真机导出 470/473/467 对照；不是 ArkTS 单测）。
- **未做/未验**：ntfy 收件未移植（生成永远只带配色；带主题的码只导配色并写明）；配置码页未做旋转专项/未与 Android 像素并排；分享面板未真发出去；剪贴板内容只由输入法剪贴板建议条佐证；导出取消/写失败/读账本失败 toast 分支未真机触发；本轮导出用注入假账本验格式，未重走「新建→导出」UI 链路；只截 ink/teal/sand 深色；未 push、未改 Android、未改版本号；**数据类高风险，独立审查待派**。
- **构建/产物**：`build_backup2.log` BUILD SUCCESSFUL；unsigned 1,816,324 B SHA-256 `B62A6FCD8644DABEB42A7D3EDBEED59299456D645BD1C600DEB06F792C2DAC59`；signed 1,869,150 B SHA-256 `F84A273C75CFA635D3BE951211701FEB067D3C1EC1DE50005AFE056319BFBC73`；`verify-app success`、`install bundle successfully`。

## 截屏提醒（2026-12-17 21:34–21:42，Round 25/26，**平台限制，未实现**，evidence 488–492）

- **Android 3.22.0 蓝本**：`ScreenshotWatcher.kt` 靠「相册 MediaStore 变化监听」——`registerContentObserver(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, true, …)`（需相册权限与 `shot_watch_enabled` 开关）→ 相册一变就按 0/800/2000/4000/7000ms 重查最近 30 张图（4 小时新鲜窗口），文件名像 screenshot/截屏/截图就发高优先级通知「识别这张截图？」→ 点「识别这张」打开 `ImportActivity` 自动识别。后台兜底 = 常驻无障碍服务 `ScreenCaptureService` 保活 + App.onCreate / MainActivity.onResume 各补查一次。它不是通知监听、不是无障碍截屏。
- **Harmony 官方 API（本机 SDK API 26）**：`photoAccessHelper.registerChange`（@since 10）/ `photoAccessHelper.on('photoChange')`（@since 20）是相册变更通知；`getAssets` 与新版 `photoChange` 要 `ohos.permission.READ_IMAGEVIDEO`（PermissionDefinitions：`user_grant` + **`system_basic`** 受限权限，普通调试 Profile 无 ACL）；旧 `ohos.permission.READ_MEDIA` 是 `normal` 但已废弃（since 22）。`Window.on('screenshot')` / `on('screenshotAppEvent')` 只监听「本应用窗口被截屏」，不是系统级截屏广播；`AccessibilityExtensionAbility` 存在但没有第三方收系统截屏广播的公开能力；`backgroundTaskManager` 也没有「相册监听」这种合法常驻类型。
- **真机探针（MatePad 11.5 / HarmonyOS 7.0.0.130 / API 26）**：① 声明 `READ_IMAGEVIDEO` → 构建/签名过、`hdc install -r` 报「grant request permissions failed. PermissionName: ohos.permission.READ_IMAGEVIDEO」，装不上；② 声明旧 `READ_MEDIA` → 能装、系统弹窗（evidence 489）点允许后 `READ_MEDIA=0 / READ_IMAGEVIDEO=-1`，`getAssets` 与新版 `photoChange` 都 `{"code":"201"}`，只有旧 `registerChange` 能注册；③ App 在前台时 uinput 截屏 → `registerChange` 真收到 URI（`…/screenshot_20261217_213718_com.azure.bellnote.jpg`，文件名可认）；④ 按 HOME 退后台后连截两张 → 系统有截屏预览（evidence 490）但 Bellnote **再也没有回调**（进程还在、后台被冻结），回前台也读不了相册（201）→ 做不了 Android 那种「别的 App 截完图回来弹提醒 / 回来补查」。详见 `evidence/488_shot_reminder_probe.txt`。
- **结论与 UI**：判定为**平台限制，本轮不改功能代码**。设置 → 输入渠道里「截完图提醒我识别」（默认勾选外观、静态）与「允许读取相册」保留原中文案/外观，点按只 toast「该功能暂未适配」、不写 `shot_watch_enabled` 或任何设置（`SettingsPage.ets` 1295–1296 静态 `checkboxRow`/`tonalButton`；全工程无 `shot_watch` 写入）。真实 OCR/截图识别也不在本轮。证据 491/492 为探针还原后的干净包设置页（入口仍在、点按 toast）。探针代码已还原（git diff 为空），重新干净构建/签名/安装。
- **产物**：`build_shot_final.log` BUILD SUCCESSFUL；signed `dist/entry-default-signed.hap` 1,869,155 B SHA-256 `483B9C0FF77C43EB61809A1BB610B7DE571864AA982A87BB5950C16AEB1768C4`；`sign_shot_final.log` verify-app success、install bundle successfully。未 push、未改 Android、未改版本号。
- **未验/残留**：只测一台 MatePad、API26、深色；未验 API<20 或其它机型旧 `registerChange` 行为；未验「若将来 AGC 给 READ_IMAGEVIDEO 的 ACL」后的 `photoChange` 与后台表现（现在无权限可试）；探针期间设备相册留下 4 张测试截图、READ_MEDIA 已授权状态未清（最终包不声明该权限）；未逐个点完该组全部按钮；文档级改动，独立审查未派。

## 设置 → 诊断与帮助剩余项（详细日志 / 崩溃日志 / 诊断与反馈）（2026-12-17 22:10–22:25，Round 27，evidence 493–516）

- **详细日志**：`util/VerboseLog.ets` 对齐 `util/VerboseLog.kt`——同名 Preference `verbose_log_since`（默认 0/关）、24 小时过期（`isEnabled` 自动写 0 并删 `files/diag/verbose.log`）、关掉开关立即删文件、`append` 单行 `yyyy-MM-dd HH:mm:ss [tag] …`（≤600 字）、超 512KB 只留最近 2000 行。设置页 `verboseRow()` 读真实状态；关→开先弹原版「打开详细日志？」（打开/取消），开→关直接关并删；提示 `verboseHintRow()` 直接读 @State（原来 `@Builder` 传值不刷新，真机发现后修）。**未做**：Harmony 没有 ntfy 收件/消息入库，没有业务点调用 `verboseAppend`，所以正常使用不会产生 verbose.log（不伪造日志）。
- **崩溃日志**：`util/CrashLog.ets` 对齐 `util/CrashLog.kt`——`files/crash_last.txt`、20,000 字、新记录在前；`EntryAbility.onCreate` 调 `errorManager.on('error', observer)` 自捕获（对应 CrashLog.install）；设置页「崩溃日志」读文件：无记录 toast 原文，有记录弹「最近的崩溃」+ 知道了/清空（清空删文件 toast「已清空」）。
- **诊断与反馈页**：新增 `pages/FeedbackPage.ets`（`FeedbackActivity.kt` + `activity_feedback.xml`）+ `data/Diagnostics.ets`（`Diagnostics.kt` + `FeedbackBundle.kt`）：intro/privacy/包内预览（180dp、等宽 10sp、首 6000 字加原版截断提示）/「包含详细日志（含消息内容）」+ 原版确认框/四个按钮。预览与 zip 的 `diagnostics.txt`：同结构同标签（应用/设置快照/权限状态/统计/最近的消息记录/最近没写进日历的推送/崩溃记录/日志），`maskSecret` 只报是否配置与位数，`redact` 去 URL 路径参数、Bearer/sk-/todo-/长十六进制/查询参数；`crash.txt` 只留异常类名 + at 帧 + Caused by 类名，不带异常消息；`README.txt` 逐字照原版。「打包并发送」写 `cacheDir/feedback/bellnote-feedback-<yyyyMMdd-HHmm>.zip`（只留最近 5 个）→ ShareKit `systemShare` 带文件 URI 分享；「在 GitHub 提 Issue」toast 原文 + `openLink`；「仅保存到文件」DocumentViewPicker 存同一 zip → toast「已保存：<name>」；「复制诊断文本」系统剪贴板 → toast 原文。`SettingsPage` 诊断与反馈按钮、`AboutPage` 主反馈按钮都路由到 `FeedbackPage`（`Index` 的 `screen='feedback'` + 系统返回回原页）。**诚实边界**：没有 ntfy/消息记录库/无障碍/相册/电池等能力，诊断里对应行写「未适配」，不伪造；「【日志】」写不收集系统日志（无 logcat）。
- **真机**（MatePad 11.5 / API26 / 2456×1600 / dark，evidence 493–516，详目见 REPLICA_STATUS Round 27）：锁屏时 aa start 报 10106102，唤醒等 lead 解锁后继续；详细日志确认框/打开/写 prefs/force-stop 重启仍开/提示分钟数/关闭归零；用**临时**验证代码写 `files/diag/verbose.log`（含 URL、假标题正文）与 `files/crash_last.txt`（假异常+假密钥）后：反馈页预览、保存 zip（3100 B：diagnostics.txt/crash.txt/README.txt，无 verbose，`testzip()=None`，诊断里假异常消息与 sk- 已去掉），勾选并确认后 zip 3430 B 多 `verbose.log`(115 B) 即注入内容；ShareKit 面板（标题 Bellnote 反馈 v3.22.0、发送日志包、ZIP 图标）；复制 toast；GitHub Issue 浏览器打开；崩溃弹窗/清空 toast 且文件删除；临时把 `verbose_log_since` 设 25 小时前 → 提示回默认、prefs=0、文件被删；撤掉临时代码后 `build_diag_final.log` BUILD SUCCESSFUL、重装验证默认关闭 + 无崩溃记录 toast 原文 + 干净首页（516）。设备 Download 测试 zip、cache/feedback、files/diag 内容、crash_last.txt 已清，prefs `verbose_log_since=0`、`todo_ledger=[]`、`todo_pending_ops=[]`。
- **未验/未做**：未真触发 JS 崩溃验证自捕获；未把分享包真发给另一个 App；剪贴板内容未读回；保存取消/写失败/打包失败分支未真机触发；未点「关于→反馈问题」入口；未做旋转专项与 Android 像素并排；没有独立审查。最终产物：unsigned 1,976,829 B SHA-256 `3FB98DC61484BABD61A08981B34426BE1AEE8E12CEBD85223619F879093775A8`；signed 2,026,343 B SHA-256 `EF1FA2032FD2D31F49E4DB1C1372AA108E14EA9B97E4A57467CB2B3D318F0CED`；未 push、未改 Android、未改版本号。

## 识别引擎最小垂直切片（真实 OCR / 云端文字与视觉调用）（2026-12-17 22:26–22:39，Round 29，evidence 517–543）

- 新增 `entry/src/main/ets/ai/TodoAiExtractor.ets`（`TextExtractor.kt` / `VisionExtractor.kt` 移植：OpenAI 兼容 `/chat/completions` 文字与 JPEG vision 调用、超时/重试/错误文案、systemPrompt 原文、`stripFences`、`parseSpecs`、tidy/repair、400 模型名自动换）、`ai/LocalOcr.ets`（**Core Vision Kit `textRecognition` 本机 OCR**，PixelMap RGBA_8888、长边 1600、无额外权限/弹窗；ImageKit 解码 + ImagePacker JPEG 85 + Base64Helper）、`parser/ScreenTextParser.ets`（`ScreenTextParser.kt` 移植：行清洗/噪音/邻近时间/QuickParse/明天 9:00 兜底）、`pages/RecognizePage.ets`（`activity_import.xml`：截图识别待办、选择截图→DocumentViewPicker→预览→自动识别→第一结果带入编辑页确认）。`Index.ets`：首页截图圆钮/抽屉「拍照识别」→该页；编辑页 `ai_allow && ai_text` 显示「✦ 让 AI 再认一次」，云端返回第一条回填标题/时间/时长/备注/重复；未就绪弹原版「AI 还没准备好」。
- **真机**（MatePad 11.5 / API26 / 2456×1600 / dark，517–543）：518–524 选自造测试图→Core Vision OCR 成功（**未配 Key 走本机 OCR**）→编辑页回填「交实验报告 / 2026-12-18 15:00 / 15 分 / 不重复 / 备注原文」→保存 `addEvent id=307`；526–530 临时设本地 mock 端点 `http://127.0.0.1:18080/v1`（hdc rport）、假 Key `sk-test-fake-rec-key`、模型 `mock-vision`，打开 `ai_text`；532–534 编辑页输入文字→「✦ 让 AI 再认一次」→真 POST `/chat/completions`（mock 日志 `is_vision:false, model:mock-vision, payload_bytes:2229`）→回填「交实验报告 / 2026-12-18 15:00 / 45 分 / 每周 / 两行备注」→保存 `addEvent id=308`（`freq=2`）；535–537 云端视觉路径真发 JPEG base64（mock 日志 `is_vision:true, payload_bytes:82914`）→编辑页回填第一条「时长 30 / 不重复 / 带实验记录本」；538–540 长按两条测试待办确认删除→`deleteEvent 307/308`→`getEvents count=0`；541–543 恢复默认云端设置、清空假 Key、关闭 `ai_text`、重启干净首页。
- **清理/未做**：设备 prefs `cloud_base_url=https://api.deepseek.com`、`deepseek_api_key=''`（无 `sk-test-fake`）、`deepseek_vlm_model=deepseek-flash`、`ai_allow=true`、`ai_text=false`、`ai_image` 无键、`local_model_enabled=false`、`local_model_id=gemma-1b`、`todo_ledger=[]`、`todo_pending_ops=[]`；测试图 `Download/bellnote_ocr_test.png` 已删、mock server 已停、rport 已删。**未做**：LocalLlm 本地推理/本地模型回退、多条批量写入/上次结果恢复/分享/相机拍照、「语音说一条」仍提示未适配。**未验**：云端成功路径仅用本地 mock（未用真实 Key/公网 DeepSeek）；401/超时/5xx/400 自动换模型/非法 JSON/时间 repair/云端失败回退本地 OCR/「AI 还没准备好」弹窗/保存失败/多结果 toast 未真机验；旋转/像素并排/独立审查未做。
- 构建 `build_recognize3.log` BUILD SUCCESSFUL；unsigned 2,122,702 B SHA-256 `95D3A06F4C631CE46774020F5FA9C1641ECC796943B5AAF667CAFA0950EC0E41`；signed 2,169,297 B SHA-256 `2625D9F32471D31578935CEE5854955AA697E70CC00459F34994A23DA04D774A`；`build_recognize_sign1.log` verify-app success / install bundle successfully / start ability successfully。未 push、未改 Android、未改版本号。
- **2026-12-17 22:39–22:46 输入渠道「第三方通道/ntfy 模式」最小切片（Round 31，evidence 544–549）**：新增 `ntfy/NtfyReceive.ets`（ntfy.sh 主题 JSON NDJSON 拉取→解析最小 JSON 推送→addTodoWithLedger；游标 since；严格识别；失败如实摘要）、`pages/ThirdPartyPage.ets`、`pages/NtfyPage.ets`；设置 输入渠道「第三方通道」真跳页 + ntfy 摘要；Index 路由。真机：随机测试主题 POST 消息→立即补查 拉到 2 写 2→首页出现；再拉 1 写 1；非 JSON 拉到 1 写 0 没写 1；删 3 条测试待办、删 bellnote_ntfy 偏好重启→干净首页（544–549）。未做：后台定时/通知监听(平台限制)/消息记录/测试推送/删除移动/纯文本自然语言解析/多主题。
- **2026-12-17 22:47–22:53 ntfy 收件 3 阻塞返工（evidence 550–553）**：写前按「同标题+同开始时间」去重（同内容跳过/不同 updateTodoWithLedger）、模块级 ntfyRunning 单飞、游标 per-topic 且整批成功才推进、autoImport 关不推进；duration 默认 15/floor/限 5–1440/接受数字字符串/非法回退 15；去掉「必须未来」丢弃（过去时间照写进已过期组）；主题校验+URL 编码、title/note 上限、消息 title 兜底、resp.result 非 string 失败、UI 文案改正。真机：重复 POST 两次→写 1 没写 1；再发→写 0 没写 1；同标题时间 duration 30→写 1 更新（ledger 1 条 30 分）；4 条（过去/9999/abc/1）→写 4，ledger 15/1440/15/5；首页见已过期组（550/551）；清理回干净（552/553）。
- **2026-12-17 22:55–23:26 ntfy 后台定时轮询 WorkScheduler（Round 33，evidence 554–555）**：新增 `ntfy/NtfyWorkSchedule.ets`（workScheduler.startWork id 4201 / NtfyWorkAbility / NETWORK_TYPE_ANY / isPersisted / isRepeat / repeatCycleTime 20 分钟; 开关+主题非空注册，关掉 stopWork，obtainAllWorks 防 already added，800ms 防抖）、`ntfy/NtfyWorkAbility.ets`（WorkSchedulerExtensionAbility→onWorkStart 调 catchUpNtfy→写 last_summary 只 hilog）、NtfyPage「后台定时：已注册/未注册」、Index 排班；refreshNtfyPrefs 修跨进程 prefs 缓存。真机：15 分钟被拒(需≥20 分钟)→20 分钟；22:59:16 sheduled→22:59:23 work 进程 start→22:59:25 done fetched=1 wrote=1→ledger 新增后台待办(eventId 319)；手动立即补查照常（318）。未验：第二次周期触发（23:19 未见到 23:26，可能待机延后）、refresh 修复后的 last_summary；**锁屏停：2 条测试待办/ntfy enabled+随机主题/work 4201 未清**。
- **2026-12-17 23:29–23:54 ntfy 后台轮询跨进程返工（Round 33 返工，evidence 556–558）**：refreshNtfyPrefs 清 bellnote_ntfy + bellnote_harmony（catchUpNtfy/NtfyPage.reload/persist；Index.onPageShow→reloadAfterForeground→loadTodos）；fileIo 文件锁 tryLock(true) 跨进程互斥（拿不到 skipped），失败 stopWork 预检、主题合法性校验、note trim。洁净重装后真机：work start 23:48:26→done fetched=1 wrote=1（后台复审待办）；不杀 UI 回首页看到；对账 1/1 一致（556）；UI 新建后两条都在；同标题+时间重复推送手动补查写 0 没写 1；关 ntfy→stopped、删两条→ledger=[]、删 bellnote_ntfy→重启干净（557）。未验：文件锁并发竞争、第二次重注册后系统 connect failed、onPageShow 重载。
- **2026-12-17 23:57–2026-12-18 00:03 Index.this.prefs 旧实例回写修复（Round 35，evidence 559–561）**：Index 新增 freshHarmonyPrefs（每次 getPreferences）；persistTodos/reloadDisplayPrefs 每次现取（不再长期持有 this.prefs）；obtainAllWorks 抛错且 should=false 仍尝试 stopWork。真机：手动补查→回首页→折叠/展开分组→ledger 仍有该条（①）；洁净重装后后台 work 写「后台分组测试待办」→不杀 UI 回首页→折叠/展开→ledger 仍有后台条（559，②）；删待办/关 ntfy/删 bellnote_ntfy→重启 ledger=[] pending=[] getEvents=0（560，③）。未验：文件锁并发、二次周期触发、onPageShow 重载。

## 「语音说一条」（Core Speech Kit 离线识别 + AudioCapturer 麦克风）（2026-12-18 00:04–00:09，Round 36，evidence 562–571）

- 蓝本 Android `MainActivity.kt` 的 `voiceLauncher` / `startVoiceInput`：系统 `RecognizerIntent` zh-CN、`EXTRA_PROMPT=说一条待办，比如「明天下午三点交作业」`；结果为空「没听清，再说一次」，否则 `etQuick.setText(spoken); submitQuick()`。Harmony：Core Speech Kit `speechRecognizer` 只吃 `writeAudio` 的 PCM（`online:1` 离线、zh-CN、16k/单声道/16bit），故新增 `entry/src/main/ets/ai/VoiceInput.ets`（`createEngine` → `setListener` → `startListening` → 等 onStart ≤5s → AudioKit `AudioCapturer` `SOURCE_TYPE_MIC` 16k/CHANNEL_1/S16LE/RAW，`read(640,true)` 每 20ms `writeAudio`；再点一下 stop/release → `finish` → `onComplete` 取 `isFinal` 结果 → shutdown；取消/离开 `cancel`+释放；`onError` 如实报）；新增 `pages/VoicePage.ets`（标题「语音说一条」、prompt 原文、大麦克风按钮、中间识别文字、错误时「去输入框打字」）；`Index.ets` 抽屉 `voice` 路由、系统返回回首页、`onRecognized(text)` 走 `quickText=text; submitQuick()`；`module.json5` 加 `ohos.permission.MICROPHONE`（user_grant，reason `perm_microphone_reason`），`string.json` 加「用于把您说的一条待办转成文字，语音只在本机识别」。
- **真机**（MatePad 11.5 / API26 / 2456×1600 / dark，562–571）：562 起始首页→563 抽屉「语音说一条」→564 语音页→565 点麦克风弹「允许“Bellnote”访问你的麦克风？」+ reason → 允许 → **566 真正在听**（麦克风亮、状态「正在听…说完再点一下」、中间结果「我啦」）→ 567 再点一下结束，编辑页回填「我啦。」/ `2026-12-18 01:00` / 60 分（QuickParse 未认时间，走 `submitQuick` 编辑页兜底）→568 保存 `addEvent id=324`，首页出现「01:00 我啦。」→569 长按删除确认→570 `deleteEvent id=324`、`getEvents count=0`→571 force-stop 重启干净首页。终态 `todo_ledger=[]`、`todo_pending_ops=[]`、无假 Key；麦克风权限保持已允许；语音识别离线未用 AI Key。**「语音说一条」不再提示未适配**。
- **未验**：没测到「完整一句话含日期时间 → QuickParse 认出时间」的语音路径（真机只收到环境里的「我啦」两字，走没认出时间兜底；QuickParse 认时间此前用文字验过）；静音/超时、说到一半取消、onComplete 前离开、`aboutToDisappear` 释放、拒绝麦克风提示、无语音服务/`createEngine` 失败、`onError`（含 60s 上限）、来电/音频焦点打断、噪音/方言均未真机验；编辑页与 Android 一样没有独立语音按钮；旋转/像素并排/独立审查未做。
- 构建 `build_voice1.log` BUILD SUCCESSFUL；unsigned 2,299,945 B SHA-256 `1D35212E284313BF842288E91B5C8F2D1B2A9E3937B459CE071EC196C034D036`；signed 2,349,907 B SHA-256 `92BAF0885E9A6C7B7599D0FDC06A888C401E60BE9F7CFC268D4B77B82F571B56`；`build_voice_sign1.log` verify-app success / install bundle successfully / start ability successfully。未 push、未改 Android、未改版本号。

## 「拍照识别」（CameraKit 系统相机选择器）（2026-12-18 00:09–00:21，Round 37，evidence 572–582、596–597）

- Android 蓝本 `MainActivity.takePhoto/takePicture`：抽屉「拍照识别」→ cache/photos/photo-<millis>.jpg + FileProvider → 系统相机 → 成功 `ImportActivity.intentForScreenshot(uri, auto=true)` 自动识别；失败 toast「打不开相机：<消息>」；首页截图圆钮仍是选图入口，ImportActivity 无相机按钮。Harmony 用 `@kit.CameraKit` 的 `cameraPicker.pick(ctx, [PickerMediaType.PHOTO], PickerProfile{cameraPosition: BACK, saveUri: fileUri.getUriFromPath(cacheDir/photos/photo-<millis>.jpg)})`（系统选择器，无需 CAMERA 权限）。`Index.ets` 新增 `takePhotoFromHome()`，`handleNav('camera')` 改调它；成功后把 `resultUri` 作为 `RecognizePage.initialUri` 并 `autoRecognize=true`，由 `aboutToAppear` 预览+320ms 后 `recognize()`（复用 Core Vision OCR / 云端视觉 → 编辑页）；首页截图圆钮重置这两个值。失败 catch toast「打不开相机：…」。
- **真机**（572–582、596–597）：572 起始首页；首次 `new PickerProfile()` 赋值失败 → 574 toast「打不开相机：Cannot assign to read only property」；改对象字面量后 **575 系统相机真拉起**（「安全访问相机」、快门/翻转/关闭）；576 快门 → ✓；**577 确认后回 RecognizePage 显示拍照图并自动 OCR 中**；**578 本体 OCR 跑完→「识别失败：本地：没认出待办」**（拍到暗画面无文字，如实失败，不伪造回填）。终版加 `saveUri` 到 app cache（对齐 Android、避免进相册）：580 再拉起→581 返回+自动 OCR→582 同样没认出待办；cache 图 `photo-1797524212681.jpg` 已 hdc rm，cache/photos 空；597 force-stop 重启干净首页、`todo_ledger=[]`、`todo_pending_ops=[]`、`getEvents count=0`。**首批未传 saveUri 的两张暗图进了系统相册**（Photo/6 `IMG_1797524182_022.jpg`、Photo/7 `IMG_1797524192_023.jpg`，00:14）：相册确认后删除（图库 13→12、今天区消失），但「最近删除」要人脸/密码验证，未猜密码、未清最近删除（文件仍在 Photo/6、7；正常图库列表看不到）；清理中相册截图含私人照片，已从 evidence 删除未入库。之后改用 saveUri 无新增相册文件。
- **未验/未做**：没拍到带文字样本 →「相机图片→OCR/云端→解析→回填编辑页」的真机样本未走通（同一 `recognize()` 在 Round 29 用文件选择器验过 OCR/云端→编辑页）；未验翻转/前置/闪光灯/缩放、取消相机 picker、resultCode=-1、无相机/占用提示、云端视觉路径（本轮无 Key）、旋转/重建、像素并排、独立审查。
- 构建 `build_camera3.log` BUILD SUCCESSFUL；unsigned 2,305,254 B SHA-256 `BF08B65367DB911EC96D90EBE6DE7D2D87FBAEAA203C491D3E434E5990DDF277`；signed 2,354,962 B SHA-256 `694E6BB3BB7EC10ADE766C8FDEC776CC3E2C08BBF343C6B7F06E871A4E5C1810`；`build_camera_sign3.log` verify-app success / install bundle successfully / start ability successfully。未 push、未改 Android、未改版本号。

## 多条识别结果批量勾选/写入（2026-12-18 00:21–00:26，Round 38，evidence 598–609）

- **蓝本**：Android `ImportActivity.confirmBatch/showBatchDialog/saveAll`——多条时按「同标题+同开始时间」查日历重复（有则「（已在日历里）」默认不勾），全重复时「这几条日历里都有了，没有重复写入」/toast「这几条日历里都有了」；弹窗标题「识别到 N 条待办」，行标签 `标题｜MM-dd HH:mm · N 分钟`，按钮「写入选中 / 只看第一条 / 取消」；`saveAll` 先查日历权限再逐条写日历+账本（source=shot），数成功/失败并如实 toast「已写入 saved / total 条」/「…（F 条没保存：原因）」。
- **实现**：`RecognizePage.ets` 新增 `BatchItem`、`batchItems/batchBusy`、`handleSpecs`（查 `loadCalendarTodos` 重复、构建行标签/勾选）、页内弹层 `batchOverlay`（逐条复选框、**全选/取消全选**、只看第一条、取消、写入选中）、`saveBatch`（`ensureCalendarAccess`→`recoverPendingTodoOps`→逐条 `addTodoWithLedger(..., 'shot', 0)`→按 `TodoOpResult` 统计→toast/状态如实报数；有成功清弹层并回调 `onBatchSaved`，Index 回首页 `loadTodos()` 重读）。本地 OCR 由只取第一条改为全部分条走 `handleSpecs`；云端多条同路。单条仍走原编辑页确认。
- **真机**（598–609）：自造双行测试图（明天下午三点交实验报告 / 后天上午十点开会，已删）→599 系统选图→**601 弹层「识别到 2 条待办」**（「交实验报告｜12-19 15:00 · 15 分钟」「开会｜12-20 10:00 · 15 分钟」均勾）→**602 取消勾第一条**（按钮变「全选」）→**603 全选恢复**→**604 点「写入选中」回首页出现两条**（15 分，备注原文），hilog `addEvent id=325/326`、`getEvents count=2`，ledger 两条 `eventId 325/326/source=shot`、pending=[]；605–607 同一图重复识别→状态「这几条日历里都有了，没有重复写入」未重复建；608 长按删两条→`deleteEvent 325/326`、`getEvents count=0`；609 重启干净首页、ledger=[]、pending=[]、测试图已删。
- **未验**：部分失败/写账本失败/权限拒绝/pending 未清/无选中/取消/只看第一条/读日历失败、云端多条（本轮无 Key，只测本地 OCR 两条）、逐条写间杀进程恢复、同步冲突对新增的拦截（`addTodoWithLedger` 未做 Android `SyncWriteGuard.forNew` 那层）、旋转保弹层、像素并排、独立审查。
- 构建 `build_multi1.log` BUILD SUCCESSFUL；unsigned 2,344,950 B SHA-256 `8C89BC01D94BCF4432428A650C48BE69B7230E3E6F6F624FBD421D75CF1506FD`；signed 2,405,977 B SHA-256 `EB2559CA2A2AA40E3A815EB1E693547B06433C397CC37989B88F1488F992AD23`；`build_multi_sign1.log` verify-app success / install bundle successfully / start ability successfully。未 push、未改 Android、未改版本号。

## 「本地模型」能力探明（平台/模型格式限制，未适配；2026-12-18 00:30–00:36，Round 39，evidence 610–619）

- **Android 蓝本**：`LocalModels.kt` 三模型全是 ModelScope `litert-community` 的 `.task`（MediaPipe LLM Inference / LiteRT），`LocalLlm.kt` 用 `LlmInference.generateResponse` 推理，`ModelDownloader.kt` 用 Android DownloadManager。大小 289,900,000 / 546,600,000 / 689,297,398 B；>90% 才 Ready。
- **本机 API 26 SDK**：`MindSporeLiteKit` 只有 `.ms` 通用张量推理（`loadModelFromFile` → `getInputs/predict(MSTensor[])`，无 tokenizer/生成/采样）；`DataAugmentationKit.localChatModel`（`init()` / `chat(...)`，since API 20）的 device metadata **只有 2in1**，MatePad 11.5（tablet）不支持；全 SDK 无 `.task` / 通用端侧 LLM 公开 API。社区 `hllama@0.0.2`（非官方旧包、只吃 GGUF）不采用。
- **模型源实测**：三个 URL 均 302→CDN 206；`Content-Range` 总长 303,950,933 / 546,660,344 / 689,297,398 B；270M 前 4096 B 是 ZIP + `TFL3` + `TF_LITE_PREFILL_DECODE`（LiteRT/MediaPipe bundle，非 `.ms`）。没下整包、没往平板推模型。
- **处理**：不改功能代码；下载/取消/进度/试跑仍 toast「该功能暂未适配」，不造假进度/结果；**不单独做下载**（没有引擎能加载 `.task`，白占 289–657 MB 且误导）。开关/切换模型照旧；删除代码已在（真机无模型文件不显示、未验）。真机 evidence 610–617（入口/页面/下载 toast/三模型列表/返回干净首页），探源 618–619。详见 `REPLICA_STATUS.md` Round 39。未 push、未改 Android、未改版本号。
- **2026-12-18 00:36–00:40 零散设置项接线（Round 41，evidence 620；真机未验=锁屏）**：SettingsPage 允许通知→notificationManager.requestEnableNotification；日历读写权限→ensureCalendarAccess；应用详情→startAbility 设置 application_info_entry + pushParams；创建本地日历→createLocalTodoCalendar（查重 createCalendar 待办 local；不改写入目标）；目标日历行→listAccessibleCalendars 显示（只显示不切换），授权/创建后刷新（calendarTargetRow 直读 @State）。build_set42 SUCCESS；真机锁屏未验。
- **2026-12-18 00:42–00:57 安卓↔鸿蒙 真机互通验证（Round 42，evidence 621–622）**：真实 realme RMX5080 Android Bellnote 3.22.0（adb）↔ MatePad 11.5 API26。Android「仅 Bellnote」新建同步空间 → BNSYNC1. 195 字符配对码 → 鸿蒙加入成功（空间号 feeb92a0… 一致）。双向：手机建 R42PHONETEST→平板立即同步新增1（621 裁测试行）；平板建 R42TABLETEST→手机新增1；平板改 R42TABLETESTX→手机修改1；平板删→手机删除1；手机删→平板删除1。之后两边停用同步、测试待办已删；手机真实待办未动；平板留有本次同步来的真实待办（39 条 ledger，未删）。未验：v2 日历范围码、真机分片/墓碑、自动同步时序。
- **2026-12-18 00:58–01:07 重新开启安卓↔鸿蒙同步 + 自动同步验证（Round 43，evidence 623）**：手机+平板重新连上新空间 13b8e286…，两边同步版本 95、保持开启；平板 39 条真实待办保留。自动同步：手机建 R43PHONE→平板回前台自动拉到（无点立即同步）、平板建 R43TAB→手机回前台自动拉到（第二次成功）、删除也自动同步（手机删→平板自动删；平板删→手机自动删）；两边 R43 测试待办已删。观察：自动同步完成后首页列表当时不重绘（需再回首页刷新），数据已更新。
- **2026-12-18 01:08–01:15 自动同步完成后首页列表刷新（Round 44，evidence 624）**：SyncAuto runner 返回 boolean（有变化）+ notifySyncApplied 监听（Index 注册 → refreshTodosFromCalendar 只改 todos）；手动立即同步/导入/冲突 resolve 也 notify。真机：手机建 R44PHONE→平板回前台一次→首页直接出现（无需再回一次）；平板建 R44TAB→手机同步页显示收到1（Android 首页仍要返回才显示=原版行为）；手机删→平板回前台自动消失；平板删→手机同步页删除1→返回首页无；最终两边版本99、同步开启、真实40条 ledger 不动。
- **2026-12-18 01:15–01:20 Round 41 零散设置 5 项真机验证（Round 45，evidence 625–628）**：①允许通知→真系统通知授权弹窗→允许→再点原版横幅提示；②日历读写权限（已授权）→「日历权限已经有了」；③应用详情→系统 Bellnote 详情页；④创建本地日历→目标行出现「待办（bellnote-local@local）」并读回（625）→临时构建删除后回 1 个；⑤目标日历授权后真列「Phone（phone）」/共1个→创建后2个→删后1个（627）；重装最终构建 ledger 40、sync 仍开。未验拒绝分支。
