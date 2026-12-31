# 鸿蒙纯逻辑 .ets 实跑核对：一条命令用 Node 24 类型剥离直接跑仓库真实 .ets。
# 用法（在仓库任意目录）：
#   powershell -NoProfile -ExecutionPolicy Bypass -File harmony\scripts\run_ets_checks.ps1
# 可选参数：
#   -NodePath <path>  指定 Node 24+ 的 node.exe
#   -RepoRoot <path>  指定仓库根目录（默认按脚本位置推两级）
#   -KeepTemp         保留本次临时目录用来排查（默认结束自动清理）
# 说明：只是纯逻辑在 Node/JS 语义下的核对，不是 ArkTS 单测、不编译、不上真机。
[CmdletBinding()]
param(
    [string]$NodePath = '',
    [string]$RepoRoot = '',
    [switch]$KeepTemp
)

$ErrorActionPreference = 'Stop'
try {
    [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
    $OutputEncoding = [System.Text.UTF8Encoding]::new($false)
} catch {
    # 某些宿主没有控制台句柄时忽略编码设置
}

$scriptDir = Split-Path -Parent $PSCommandPath
$repo = if ($RepoRoot) {
    (Resolve-Path -LiteralPath $RepoRoot).Path
} else {
    (Resolve-Path -LiteralPath (Join-Path $scriptDir '..\..')).Path
}
$harness = Join-Path $scriptDir 'ets_checks.mjs'
if (-not (Test-Path -LiteralPath $harness)) {
    Write-Host "找不到内部执行器：$harness"
    exit 2
}

# Node 24 解析顺序：-NodePath > 环境变量 BN_NODE > 本机 CLT 自带 Node（审查员用的那个） > PATH 上的 node。
# 只接受 v24 及以上（类型剥离；v24 起默认开启）。
$candidates = @()
if ($NodePath) {
    $candidates += $NodePath
} else {
    if ($env:BN_NODE) { $candidates += $env:BN_NODE }
    $candidates += 'D:\deepseek-harness\_tmp\ohos-sign\clt26full\command-line-tools\tool\node\node.exe'
    $cmd = Get-Command node -ErrorAction SilentlyContinue
    if ($cmd) { $candidates += $cmd.Source }
}
$resolvedNode = $null
$nodeVersion = $null
foreach ($c in $candidates) {
    if (-not (Test-Path -LiteralPath $c -PathType Leaf)) { continue }
    try {
        $ver = (& $c --version 2>$null | Select-Object -First 1)
    } catch {
        continue
    }
    if ($ver -and $ver -match '^v(\d+)\.' -and [int]$Matches[1] -ge 24) {
        $resolvedNode = (Resolve-Path -LiteralPath $c).Path
        $nodeVersion = $ver
        break
    }
    Write-Host "跳过 $c（版本 $ver 不是 Node 24+）"
}
if (-not $resolvedNode) {
    Write-Host '找不到 Node 24+ 的 node.exe。请用 -NodePath 指定，或设置环境变量 BN_NODE。'
    exit 2
}

# 临时文件只放仓库 _tmp\ 下；本次运行目录由 ets_checks.mjs 创建并清理（命名 ets_checks_<pid>_<时间>）。
$tmpRoot = Join-Path $repo '_tmp'
$tmpRootExisted = Test-Path -LiteralPath $tmpRoot
if (-not $tmpRootExisted) {
    New-Item -ItemType Directory -Path $tmpRoot | Out-Null
}
$before = @()
if ($tmpRootExisted) {
    $before = @(Get-ChildItem -LiteralPath $tmpRoot -Directory -Filter 'ets_checks_*' -ErrorAction SilentlyContinue |
        ForEach-Object { $_.Name })
}

$nodeArgs = @($harness, '--repo', $repo, '--tmp-root', $tmpRoot)
if ($KeepTemp) { $nodeArgs += '--keep-temp' }

Write-Host "Node：$resolvedNode（$nodeVersion）"
& $resolvedNode @nodeArgs
$code = $LASTEXITCODE

# 清理核对：本次运行不应在 _tmp 下留下 ets_checks_* 目录（-KeepTemp 除外）。
if (-not $KeepTemp) {
    $after = @(Get-ChildItem -LiteralPath $tmpRoot -Directory -Filter 'ets_checks_*' -ErrorAction SilentlyContinue)
    $leftover = @($after | Where-Object { $before -notcontains $_.Name })
    if ($leftover.Count -gt 0) {
        Write-Host "临时目录残留 $($leftover.Count) 个，正在清理："
        foreach ($d in $leftover) {
            try {
                Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction Stop
            } catch {
                Write-Host "  无法删除：$($d.FullName) -> $($_.Exception.Message)"
            }
        }
        $still = @(Get-ChildItem -LiteralPath $tmpRoot -Directory -Filter 'ets_checks_*' -ErrorAction SilentlyContinue |
            Where-Object { $before -notcontains $_.Name })
        if ($still.Count -gt 0) {
            Write-Host "临时目录仍残留 $($still.Count) 个：$($still.Name -join ', ')"
            $code = 1
        } else {
            Write-Host '临时目录残留已清理：_tmp 下 ets_checks_* 本次残留 0 个'
        }
    } else {
        Write-Host '临时目录清理核对：_tmp 下 ets_checks_* 本次残留 0 个'
    }
}

if (-not $tmpRootExisted) {
    $remaining = @(Get-ChildItem -LiteralPath $tmpRoot -Force -ErrorAction SilentlyContinue)
    if ($remaining.Count -eq 0) {
        Remove-Item -LiteralPath $tmpRoot -Force -ErrorAction SilentlyContinue
    }
}

exit $code
