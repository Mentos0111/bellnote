# Bellnote 鸿蒙原生版（进行中 · 方向已改为 1:1 复刻 Android 3.21.9）

> **状态（2026-12-17）**：这里目前只有**可构建 / 可签名 / 可装的工程骨架**（commit `2cfbc89`）。
> 此前一版自创的「简化待办 UI」按本人指示**已撤下**：不该自创勾选完成、自定义首页/编辑页/文案，也不是按 Android 原版 1:1 做的。
> 那版没有提交，工作树已还原；平板也已重装回骨架包（启动只显示 Bellnote + 「鸿蒙原生版启动中」），**不要当完成版**。
> 下一步以 Android 3.21.9 页面/交互/功能为唯一蓝本逐屏复刻（见 `REPLICA_STATUS.md`）。

## 目录结构（当前，仅骨架）

```
harmony/
  AppScope/app.json5                  bundleName=com.azure.bellnote，versionName=1.0.0，minAPI/targetAPI=26
  AppScope/resources/                 应用名 Bellnote、app_icon（Bellnote 自己的安卓图标复用）
  build-profile.json5                 products: compatibleSdkVersion "26.0.1", runtimeOS HarmonyOS
  hvigorfile.ts / oh-package.json5
  hvigor/hvigor-config.json5
  entry/
    build-profile.json5               apiType stageMode，target default
    hvigorfile.ts / oh-package.json5
    src/main/module.json5             EntryAbility，deviceTypes tablet/phone/2in1，无网络权限
    src/main/ets/entryability/EntryAbility.ets   loadContent pages/Index（Stage UIAbility）
    src/main/ets/pages/Index.ets      占位启动页（骨架；不是复刻 UI）
    src/main/resources/base/...       strings / color / media / profile main_pages.json
  scripts/sign_install.ps1            Bellnote 独立 key/cert/profile 签名 + verify-app + hdc install -r + 启动
  evidence/01_minimal_hap.jpeg        骨架 HAP 真机启动截图（MatePad 11.5，2456x1600）
  .gitignore                          忽略 build/.hvigor/dist/*.hap/*.log 等
```

## 构建（hvigor，API26 工具链）

工具：`D:\deepseek-harness\杂项\ohos-sign\clt26full\command-line-tools`（hvigor 6.26.22，SDK HarmonyOS 26.0.1 / API 26）。
**注意**：restool 参数不能含非 ASCII 路径（原路径有「杂项」会报 restool args must be ASCII）。

环境准备（本次实测可用）：

```powershell
# 1) 把含中文的签名/工具目录映射成 ASCII 盘符（仅当前会话）
subst S: "D:\deepseek-harness\杂项\ohos-sign\clt26full"
# 2) hvigor/npm/pnpm 缓存不能写默认用户目录（会 EPERM），改到可写目录
$env:TEMP='D:\deepseek-harness\_tmp\hdc-temp'; $env:TMP=$env:TEMP
$env:HVIGOR_USER_HOME='D:\deepseek-harness\_tmp\hvigor-home'
$env:npm_config_cache='D:\deepseek-harness\_tmp\npm-cache'
$env:HVIGOR_PNPM_STORE_PATH='D:\deepseek-harness\_tmp\pnpm-store'
# 3) 在 harmony\ 下构建
cd harmony
& 'S:\command-line-tools\bin\hvigorw.bat' assembleHap --mode module -p product=default `
  -p module=entry@default -p buildMode=debug --no-daemon > build.log 2>&1
```

成功产物：`harmony\entry\build\default\outputs\default\entry-default-unsigned.hap`（未签名，build 目录已 gitignore）。

## 签名、verify、安装到 MatePad（Bellnote 独立证书）

- 包名 `com.azure.bellnote`，显示名 Bellnote；调试密钥别名 `bellnoteDebug`。
- 材料都在仓库外 `杂项\ohos-sign\bellnote\`：`key.p12`、`debug.cer`、`debug.p7b`；口令只从 `C:\Users\Azure\.dsh-bellnote-ohos-sign\password.txt` 读取，脚本不回显/不打印，**不入库**。
- 脚本 `harmony\scripts\sign_install.ps1` 用 `hap-sign-tool.jar sign-app -mode localSign -keyAlias bellnoteDebug -appCertFile bellnote\debug.cer -profileFile bellnote\debug.p7b -profileSigned 1 -signAlg SHA256withECDSA -compatibleVersion 26`，再 `verify-app`，最后 `hdc install -r` + `aa start -a EntryAbility -b com.azure.bellnote`。
- 脚本默认通过 ASCII junction `D:\deepseek-harness\_tmp\ohos-sign` 找 `jdk17/clt26/bellnote`（或传 `-OhosSignRoot`）。本次实际创建过：
  `New-Item -ItemType Junction -Path D:\deepseek-harness\_tmp\ohos-sign -Target D:\deepseek-harness\杂项\ohos-sign`
- 运行（仓库根目录）：`powershell -NoProfile -ExecutionPolicy Bypass -File harmony\scripts\sign_install.ps1 -Install -Launch`
- 签名输出在 `harmony\dist\entry-default-signed.hap`（gitignore，不入库）。
- 设备：`hdc list targets -v` → `5HFUN26212G01023 USB Connected`（HUAWEI MatePad 11.5，API 26，HarmonyOS 7.0.0.130）。hdc 前设 TEMP/TMP 为可写目录。
- 本次实测结果：`verify-app success`、`install bundle successfully`、`aa start ... start ability successfully`，前台显示骨架页（`evidence/01_minimal_hap.jpeg`）。

## 已做 / 未做 / 已撤下

- 已做（仅工程侧）：API26 Stage 工程骨架、bundleName/设备类型/应用名、hvigor 构建、Bellnote 独立证书签名/verify、hdc `install -r`、启动截图。
- 已撤下（按本人 2026-12-17 新指示，未提交）：简化待办 UI（自创首页、勾选「完成」、自创编辑页/文案/配色排布、「横/竖」「清空重填」按钮等）。它和安卓原版不一致，不代表方向，也**不算任何验收**。
- 未做（下一阶段唯一蓝本 = Android 3.21.9）：首页/快速记一条/编辑/全部日程/对账/设置等逐屏 1:1 复刻与相应功能（详见 `REPLICA_STATUS.md`）；平板横竖屏适配只能在原版外观交互对齐之后再做；OCR/AI/ntfy/跨设备同步/系统日历等能力哪些做、哪些如何降级待对照原版后定，不自行发明 UI。
