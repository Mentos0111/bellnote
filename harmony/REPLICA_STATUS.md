# 鸿蒙原生版 · 方向变更后的现状与 1:1 复刻待改清单（2026-12-17）

## 一句话现状

按本人新指示**立即停止简化首版/自创 UI**。当前仓库里只有 commit `2cfbc89` 的**工程骨架**；自创的简化待办 UI 未提交、已从工作树撤下，平板已重装回骨架包。**没有做任何 1:1 复刻，不能当完成。**

## 已完成（仅工程骨架，commit `2cfbc89`）

- `harmony/` 下 HarmonyOS 7 / API 26 Stage 工程（ArkTS，纯鸿蒙，不是套壳）：`bundleName=com.azure.bellnote`、`versionName=1.0.0`、显示名 Bellnote、deviceTypes 含 tablet。
- `hvigor assembleHap` 成功（`build_revert_skeleton.log`，产物 `entry/build/default/outputs/default/entry-default-unsigned.hap`）。
- `harmony/scripts/sign_install.ps1`：用 Bellnote 独立 `key.p12`（别名 bellnoteDebug）/`debug.cer`/`debug.p7b` 签名，`verify-app success`，`hdc install -r` 成功，`aa start` 启动成功。
- 真机（MatePad 11.5，2456x1600，Android... 更正：HarmonyOS 7.0.0.130 / API26，hdc 序列号 `5HFUN26212G01023`）运行骨架页，截图 `harmony/evidence/01_minimal_hap.jpeg`。
- 构建/签名踩坑记录见 `harmony/README.md`（工具路径不能有中文→用 subst S:；HVIGOR_USER_HOME/npm cache/pnpm store 要指可写目录）。

## 已撤下 / 不算数（按本人指示）

此前做了一版「简化核心待办」并在平板装过（仅本地、未提交）：自创首页标题/副标题、自创列表卡片、**勾选完成**、自创「新建待办 / 编辑 / 删除 / 清空重填」表单、自创「横/竖」测试按钮、自创配色文案排布。本人指出**画面很多和安卓版不一样、擅自加了勾选功能**。处理：

- 从工作树还原 `harmony/entry/src/main/ets/pages/Index.ets` 为骨架版，删除未提交的 `model/TodoModel.ets`、`model/UiState.ets`；
- 平板重装回骨架 HAP，不再把它当完成版；
- 相关截图/layout JSON 从 `harmony/evidence/` 移除（只在被忽略的 `.testlab/harmony_wrong_ui_backup/` 留本地备份，不进库）；
- **这些简化版的功能测试（建待办、编辑、勾选完成、旋转草稿等）全部作废，不能当作新口径验收证据。**

## 唯一蓝本：当前 Android 3.21.9

需要逐屏对照 `app/src/main/res/layout`、`app/src/main/res/values*/strings.xml`、`app/src/main/java/com/bellnote/ui/*.kt`、`docs/screenshots/` 与 `.shots/` 真实截图来做；不再用「首版只需核心待办」当范围。

Android 现有布局清单（`app/src/main/res/layout`）：
`activity_main / item_todo / item_day_header / item_header / activity_edit / activity_quick_add（如有）/ activity_all_events / item_all_event / activity_reconcile / item_diff / activity_settings / activity_sync / activity_sync_conflict / item_sync_version / activity_health / item_health / activity_message_log / item_message / activity_ntfy / activity_ntfy_guide / item_ntfy_topic / dialog_ntfy_topic / activity_about / activity_backup(导入导出 activity_import/config_code) / activity_config_code / activity_privacy / activity_onboarding / activity_feedback / activity_third_party / activity_cloud_model / activity_local_model / activity_sync_conflict / dialog_update 等`。

Android Activity 清单（`app/src/main/java/com/bellnote/ui`）：
`MainActivity`（首页 + 抽屉 + 快速记一条 + 分组列表）、`EditActivity`、`QuickAddActivity`、`AllEventsActivity`、`ReconcileActivity`、`SettingsActivity`、`SyncActivity`、`SyncConflictActivity`、`HealthActivity`、`MessageLogActivity`、`NtfyActivity`、`NtfyGuideActivity`、`OnboardingActivity`、`AboutActivity`、`PrivacyActivity`、`ConfigCodeActivity`、`ImportActivity`、`FeedbackActivity`、`ThirdPartyActivity`、`CloudModelActivity`、`LocalModelActivity`、`SidebarCaptureActivity`（截图/分享入口）等。

已知 Android 首页关键控件（`activity_main.xml` ids，先照着核对而不是自己取名字/排布）：
`drawer / btnMenu / brandHalo / brandPill / tvBrandName / tvVersionTop / brandGlyph / etQuick / btnQuickGo / btnShotIcon / healthChip / statusChip / emptyView / recycler / drawerPanel / navAddManual / navQuick / navVoice / navCamera / navAllEvents / navReconcile / navSettings / navHelp`。
参考截图：`docs/screenshots/main.png / drawer.png / step.png / settings.png / health.png / reconcile.png / onboarding-1..3.png` 以及 `.shots/` 里 3.21.x 的真机截图。

## 待改清单（按顺序）

1. **先读原版**：逐屏读 `activity_main.xml` + `MainActivity.kt`（首页、抽屉、快速记一条、分组列表、空状态、顶栏品牌徽章/版本、健康与状态 chip、展开/收起分组、对账入口、帮助/引导），读 `activity_edit.xml + EditActivity.kt`、`QuickAddActivity`、`item_todo.xml`、`item_day_header.xml`，列出 Android 的控件层级、图标、文案、颜色（`values/colors.xml`、主题）、交互（点击哪去哪、长按、菜单、弹窗、toast）；以 `docs/screenshots/*.png` 与 `.shots/` 3.21.x 真机图做像素/布局对照基准。
2. **1:1 复刻首页（竖屏先与安卓一致）**：恢复 Android 原版的品牌顶栏（Bellnote 版本角标/品牌药丸）、快速记一条输入 + 按钮、截图入口（能复刻的入口先保留原样，不能做的能力后续明确降级方式，不自己删控件或改文案）、健康/状态 chip、按 今天/明天/后天/已过期/日期 分组列表、item_todo 的勾选/完成形态与滑动/点击交互（照 Android 真实实现来，不自创）、空状态、抽屉菜单。**去掉自创的列表卡片/「新建待办」按钮/自创标题副标题/自创「横/竖」类按钮。**
3. **1:1 复刻编辑/快速记一条**：按 `activity_edit.xml` 的真实字段、标签、按钮、日期时间/重复/提醒/备注等控件与交互；输入校验与 toast 文案照 Android strings；不自创「清空重填」等原版没有的控件。
4. **能复刻的都对齐**：全部日程、对账、设置（各项与真实文案）、健康/引导/关于/隐私等；同步/联网/AI/OCR/ntfy/系统日历/提醒哪些在当前纯鸿蒙首版能做、哪些需降级，先对照原版入口后给本人明确清单，不悄悄删改或自创半截网络功能。
5. **平板横竖屏（本卡原有重点，但只在保持原版外观/交互前提下做）**：竖屏先与 Android 一致；横屏/宽屏合理双栏/留白（本人另提，可做）；旋转不丢当前页面/未保存输入/选中项/滚动位置，频繁旋转不崩不重叠（用真实系统旋转/窗口尺寸变化验证；之前简化版的旋转测试作废）。
6. **再写真机证据与回执**：逐步替换 `harmony/evidence/` 为 1:1 复刻后的真机截图（首页、抽屉、编辑、设置等）并重写回执；在此之前回执只写现状/未完成。

## 下一步立即动作

- 先做第 1 步的逐屏对照清单（读原版布局/strings/Activity/截图），确认首页与编辑页的 1:1 结构和可复刻/不可复刻功能清单；
- 首页 1:1 复刻完成并真机截图对照后再继续编辑页及其他页面；不要再用自创 UI 当交付。
