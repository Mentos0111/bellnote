# 本地补传 Gitee 的包装：token / owner / repo / TAG / APK 全自动找好，不用再手设 5 个环境变量。
#
# 用法（在 bellnote 目录下）：
#   .\scripts\gitee_sync.cmd            # 给最新 tag 建 Gitee 发行版 + 传 APK
#   .\scripts\gitee_sync.cmd --latest   # 再把 latest 的 bellnote-latest.apk 和 version.json 换成这一版
#
# 参数来源：
#   · token / owner / repo  ← backup\gitee.credentials.txt（不入库）
#   · 版本号                ← CHANGELOG.md 里最新的 `## [x.y.z]`
#   · APK                   ← app\build\outputs\apk\release\app-release.apk，没有就用 dist\bellnote-<版本>.apk

param(
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Args
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$cred = Join-Path $root 'backup\gitee.credentials.txt'
if (-not (Test-Path -LiteralPath $cred)) {
    'NO CREDENTIAL：找不到 backup\gitee.credentials.txt'
    exit 1
}

$lines = Get-Content -LiteralPath $cred -Encoding UTF8
function Pick([string]$key) {
    $hit = ($lines | Where-Object { $_ -match "^$key\s*:" }) -join ''
    return ($hit -replace "^$key\s*:\s*", '').Trim()
}

$env:GITEE_TOKEN = Pick 'token'
$env:GITEE_OWNER = Pick 'owner'
$env:GITEE_REPO = Pick 'repo'
if (-not $env:GITEE_TOKEN -or -not $env:GITEE_OWNER -or -not $env:GITEE_REPO) {
    'CREDENTIAL 不完整：token / owner / repo 至少缺一个'
    exit 1
}

$version = $null
foreach ($line in (Get-Content -LiteralPath (Join-Path $root 'CHANGELOG.md') -Encoding UTF8)) {
    # 也认预发布版本号，如 3.22.2-rc.2（以前只认 x.y.z，会把 rc 的包误传到上一个正式版发行版）
    if ($line -match '^## \[([0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.]+)?)\]') { $version = $Matches[1]; break }
}
if (-not $version) {
    'NO VERSION：CHANGELOG.md 里找不到 `## [x.y.z]`'
    exit 1
}

$env:VERSION = $version
$env:TAG = "v$version"
$localApk = Join-Path $root 'app\build\outputs\apk\release\app-release.apk'
$distApk = Join-Path $root "dist\bellnote-$version.apk"
if (Test-Path -LiteralPath $localApk) {
    $env:APK_PATH = $localApk
} elseif (Test-Path -LiteralPath $distApk) {
    $env:APK_PATH = $distApk
} else {
    "NO APK：既没有 $localApk，也没有 $distApk —— 先跑 .\build.cmd assembleRelease"
    exit 1
}

"TAG = $($env:TAG)"
"APK = $($env:APK_PATH)"
& (Join-Path $root 'tools\py.cmd') (Join-Path $root 'scripts\gitee_sync.py') @Args
exit $LASTEXITCODE
