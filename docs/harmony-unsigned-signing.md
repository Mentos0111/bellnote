# 鸿蒙 HAP 自行签名说明（未签名包）

这份说明只给**愿意自己准备签名环境的开发者**看。发版时默认不带鸿蒙包；只有负责人在那次发版前明确说「发鸿蒙版」，GitHub Release 才会附带一个 `bellnote-<版本>-harmony-unsigned.hap`，以及它的 SHA-256 和这段说明。

## 先说清楚

- **未签名 HAP 不能直接安装。** 鸿蒙系统会拒绝没有签名（或签名和证书/Profile 不匹配）的安装包。
- 自己签名需要一个 HarmonyOS 开发者账号、自己的证书、Profile 和密钥库；普通用户没有这些工具，做不到“下载就装”。
- 这个未签名包**不是发布签名版**。要让不认识的人直接下载安装，需要发布证书 + 发布 Profile（在华为 AppGallery Connect 里申请），并另外走发布签名；本仓库目前没有发布级鸿蒙签名材料。
- 包名是 `com.azure.bellnote`，当前鸿蒙工程的 `AppScope/app.json5` 里 `versionName` 还是 `3.22.0`（它跟 Android 版本号不同步）。如果你自己的账号无法为 `com.azure.bellnote` 生成签名 Profile，只能从源码改包名、重新构建后再签；只下载未签名 HAP 是改不了包名的。

## 你需要准备

1. DevEco Studio（或带 `hvigorw`、`hap-sign-tool.jar` 的命令行工具）。
2. 你自己的 HarmonyOS 调试签名：
   - 证书文件（`.cer`）
   - 包含**你这台目标设备 UDID** 的 Profile（`.p7b`）
   - 密钥库（`.p12`）和口令
   
   可在 AppGallery Connect 里为自己的开发者账号创建调试证书/Profile；不同系统版本和账号的入口可能略有不同，以 DevEco Studio 的 Signing Configs 指引为准。
3. 在目标鸿蒙设备上打开开发者模式和 USB 调试（后续安装用 `hdc`）。

> 不要把密钥库口令写进命令历史、Git 仓库或聊天里。下面命令里的 `<...>` 都要换成你自己的材料路径/口令。

## 1. 下载并核对 HAP

从本次 GitHub Release 下载 `bellnote-<版本>-harmony-unsigned.hap`，并核对 Release 说明里的 SHA-256：

```powershell
Get-FileHash .\bellnote-<版本>-harmony-unsigned.hap -Algorithm SHA256
```

## 2. 用 `hap-sign-tool.jar` 签名

在仓库根目录（或在命令行工具安装目录）执行，按你的工具实际路径替换 `<java>`、`<hap-sign-tool.jar>` 和各项 `<...>`：

```powershell
& <java> -jar <hap-sign-tool.jar> sign-app `
  -mode localSign `
  -keyAlias <你的密钥别名> `
  -keyPwd <密钥口令> `
  -keystoreFile <你的密钥库.p12> `
  -keystorePwd <密钥库口令> `
  -appCertFile <你的证书.cer> `
  -profileFile <你的Profile.p7b> `
  -profileSigned 1 `
  -signAlg SHA256withECDSA `
  -compatibleVersion 26 `
  -inFile .\bellnote-<版本>-harmony-unsigned.hap `
  -outFile .\bellnote-<版本>-harmony-signed.hap
```

关键点：`keyAlias`、`keystoreFile`、`appCertFile`、`profileFile` 必须是一套；Profile 的 `bundle-name` 必须匹配 HAP 的包名，并且未过期、包含你要装的设备 UDID。

## 3. 验证并安装

```powershell
& <java> -jar <hap-sign-tool.jar> verify-app `
  -inFile .\bellnote-<版本>-harmony-signed.hap `
  -outCertChain .\verify-cert-chain.cer `
  -outProfile .\verify-profile.p7b

hdc install -r .\bellnote-<版本>-harmony-signed.hap
```

`verify-app` 通过后再安装；`hdc install` 报签名/Profile/设备相关错误时，优先检查：

- HAP 是否仍是未签名包（`sign-app` 有没有真的成功）；
- Profile 是否包含当前设备 UDID，是否过期；
- 证书、Profile、密钥库是否属于同一个开发者账号；
- 包名是不是 `com.azure.bellnote`（或你改过的包名）且与 Profile 里的 `bundle-name` 一致。

## 这不是公开发布

自行签名只适合开发者本机/自己登记的测试设备。若之后要做“任意鸿蒙用户下载安装”的公开版，请准备 AppGallery Connect 的**发布证书 + 发布 Profile**；发版流程再接发布签名，并把这里替换为正式的安装说明。
