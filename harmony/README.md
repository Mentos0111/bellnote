# Bellnote 鸿蒙原生版（1:1 复刻 Android 3.21.9 · 进行中）

> **当前状态（2026-12-17 真机实测）**：占位页已删，源码是按 Android 3.21.9 原版 XML/Activity/strings/colors 复刻的
> **首页 + 抽屉 + 编辑页 + 快速记一条解析**（`Index.ets`、`model/TodoModel.ets`、`parser/QuickParse.ets`），已用 Bellnote 独立 key 签名并装到 MatePad 11.5 真机。
> 真机已看到：竖屏首页/编辑页单屏（与 Android 原版同控件同文案）、横屏左右分列（左首页+右编辑表单、中间明显分界线、选中卡片描边）、抽屉、新建保存「模电实验」后列表出现并在重装后保留、快速记「明天下午三点交实验报告」→ 编辑页「交实验报告 / 2026-12-18 15:00 / 15 分」、横竖多轮旋转未保存标题草稿保持（临时方向驱动，已卸掉后重装干净包）。
> **仍不是全量 1:1**：设置/全部日程/对账/同步/冲突/体检/引导/隐私/模型/ntfy 等页面未做；OCR/AI/ntfy/系统日历/提醒/同步未做；状态灯为原版静态默认文案；未做像素级并排量测；编辑已有保存与删除未真机点按验证。详见 `REPLICA_STATUS.md` 与 `evidence/`。
> 用户可见界面/文案里不出现「鸿蒙/原生版/平板版」等字样；只在开发文档里写 HarmonyOS。

## 目录结构

```
harmony/
  AppScope/app.json5                  bundleName=com.azure.bellnote，versionName=3.21.9，minAPI/targetAPI=26
  AppScope/resources/                 应用名 Bellnote、app_icon（Bellnote 自己的安卓图标）
  build-profile.json5                 compatibleSdkVersion "26.0.1"，runtimeOS HarmonyOS（API26）
  hvigorfile.ts / oh-package.json5 / hvigor/hvigor-config.json5
  entry/
    build-profile.json5               apiType stageMode，target default
    src/main/module.json5             EntryAbility，deviceTypes tablet/phone/2in1，无网络权限
    src/main/ets/entryability/EntryAbility.ets   Stage UIAbility，loadContent pages/Index
    src/main/ets/pages/Index.ets      首页（activity_main + item_header + item_todo + 抽屉）+ 编辑页（activity_edit）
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
- 本轮实测（干净构建 `build_replica_final.log`，commit `d5e65c3`）：`BUILD SUCCESSFUL`、`verify-app success`、`install bundle successfully`、`aa start ... start ability successfully`；真机截图见 `evidence/31–35`、`41`、`42`、`50`、`51`。

## 已做 / 未做 / 已清除

- 已写真机可操作：Android 原版浅色 Ink 主题的竖屏首页（菜单/品牌名+v3.21.9/快速记一条输入+发送+截图圆按钮/两颗状态灯/空状态/分组列表含「已过期」默认收起、「今天」进度条、卡片进度铺色、时间列/时长/备注/点击编辑/长按删除确认）、抽屉（286dp、分组与 8 个原版入口顺序/文案/图标）、编辑页（标题/时间卡/选日期/选时间/时长/重复/备注/保存到日历/删除这条待办/确认弹窗/校验 toast）、快速记一条本地解析、竖屏原版单屏、横屏左右分栏（右栏常驻原版编辑表单）。
- 真机已验证：新建「模电实验」保存后首页出现，重装覆盖后仍在；快速记「明天下午三点交实验报告」→「交实验报告 / 2026-12-18 15:00 / 15 分」带入编辑页；横竖（1600×2456 ↔ 2456×1600）多轮旋转草稿「模电实验（草稿）」不丢、进程存活。未真机点按：编辑已有保存、删除确认、长按删除、空标题 toast。
- 未做（不冒充）：设置、全部日程、对账、同步/冲突、体检/关于/隐私/引导/导入导出/配置码/模型/ntfy 等原版页面与功能；OCR/截图识别/AI/ntfy/系统日历/提醒/权限/同步；状态灯真实计算（现为原版默认静态文案）；未做与 Android 的像素级并排量测。
- 已清除（此前被本人否决）：勾选完成、自创「横/竖」按钮、自创简化表单/卡片/副标题/配色、占位启动页与「鸿蒙原生版启动中」用户可见文案。`harmony/REPLICA_STATUS.md` 第二节列出反例与 grep 自查。
