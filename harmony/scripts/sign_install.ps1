param(
    [switch]$Install,
    [switch]$Launch,
    [string]$Unsigned = '',
    [string]$Signed = '',
    [string]$BundleName = 'com.azure.bellnote',
    [string]$OhosSignRoot = ''
)
# Signs the Bellnote HarmonyOS HAP with Bellnote's OWN debug key/cert/profile
# (never the DSH Go ones). Secrets stay outside the repository and are never printed.
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File harmony\scripts\sign_install.ps1 -Install -Launch

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
if (-not $OhosSignRoot) { $OhosSignRoot = Join-Path (Split-Path $repoRoot -Parent) '_tmp\ohos-sign' }
if (-not $Unsigned) { $Unsigned = Join-Path $repoRoot 'harmony\entry\build\default\outputs\default\entry-default-unsigned.hap' }
if (-not $Signed) { $Signed = Join-Path $repoRoot 'harmony\dist\entry-default-signed.hap' }

$cert     = Join-Path $OhosSignRoot 'bellnote\debug.cer'
$profile  = Join-Path $OhosSignRoot 'bellnote\debug.p7b'
$keystore = Join-Path $OhosSignRoot 'bellnote\key.p12'
$passFile = Join-Path $env:USERPROFILE '.dsh-bellnote-ohos-sign\password.txt'
$java     = Get-ChildItem -LiteralPath (Join-Path $OhosSignRoot 'jdk17') -Recurse -Filter java.exe -File | Select-Object -First 1 -ExpandProperty FullName
$jar      = Join-Path $OhosSignRoot 'clt26\toolchains\lib\hap-sign-tool.jar'
$hdc      = Join-Path $OhosSignRoot 'clt26\toolchains\hdc.exe'

function Fail($message) { Write-Host $message; exit 1 }
function Invoke-Native($file, [string[]]$arguments) {
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $text = (& $file @arguments 2>&1 | Out-String)
        $code = $LASTEXITCODE
        return @{ Output = $text; ExitCode = $code }
    } finally {
        $ErrorActionPreference = $previous
    }
}

if (-not $java) { Fail 'Missing Java: expected jdk17 under the ohos-sign folder.' }
$missing = @()
foreach ($f in @($Unsigned, $keystore, $passFile, $java, $jar, $cert, $profile)) {
    if (-not (Test-Path -LiteralPath $f)) { $missing += $f }
}
if ($missing.Count -gt 0) {
    Write-Host 'Not ready; missing:'
    $missing | ForEach-Object { Write-Host ('  ' + $_) }
    exit 2
}
$pw = [IO.File]::ReadAllText($passFile).Trim()
if (-not $pw) { Fail 'Password file is empty.' }

$outDir = Split-Path -Parent $Signed
if (-not (Test-Path -LiteralPath $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }
if (Test-Path -LiteralPath $Signed) { Remove-Item -LiteralPath $Signed -Force }

$signArgs = @(
    '-jar', $jar, 'sign-app',
    '-mode', 'localSign',
    '-keyAlias', 'bellnoteDebug',
    '-keyPwd', $pw,
    '-keystoreFile', $keystore,
    '-keystorePwd', $pw,
    '-appCertFile', $cert,
    '-profileFile', $profile,
    '-profileSigned', '1',
    '-signAlg', 'SHA256withECDSA',
    '-compatibleVersion', '26',
    '-inFile', $Unsigned,
    '-outFile', $Signed
)
Write-Host 'Signing with Bellnote debug key (bellnoteDebug)...'
$signResult = Invoke-Native $java $signArgs
$signOut = $signResult.Output.Replace($pw, '***')
if ($signOut.Trim()) { Write-Host $signOut.Trim() }
if ($signResult.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $Signed) -or (Get-Item -LiteralPath $Signed).Length -eq 0) {
    Fail ('Signing failed (exit ' + $signResult.ExitCode + '). Check that debug.cer, debug.p7b and key.p12 belong together.')
}
Write-Host ('Signed: ' + $Signed + ' (' + (Get-Item -LiteralPath $Signed).Length + ' bytes)')

$chain = Join-Path $outDir 'verify-cert-chain.cer'
$profOut = Join-Path $outDir 'verify-profile.p7b'
$verifyResult = Invoke-Native $java @('-jar', $jar, 'verify-app', '-inFile', $Signed, '-outCertChain', $chain, '-outProfile', $profOut)
if ($verifyResult.Output.Trim()) { Write-Host $verifyResult.Output.Trim() }
if ($verifyResult.ExitCode -ne 0) { Fail ('verify-app failed (exit ' + $verifyResult.ExitCode + ').') }
Write-Host 'verify-app OK.'
Remove-Item -LiteralPath $chain, $profOut -Force -ErrorAction SilentlyContinue

if ($Install -or $Launch) {
    $hdcTmp = Join-Path $repoRoot '_tmp\hdc-temp\new'
    New-Item -ItemType Directory -Path $hdcTmp -Force | Out-Null
    $env:TEMP = $hdcTmp
    $env:TMP = $hdcTmp
    Push-Location (Split-Path $hdc -Parent)
    try {
        if ($Install) {
            Write-Host 'Installing with hdc install -r ...'
            $installResult = Invoke-Native $hdc @('install', '-r', $Signed)
            $installOut = $installResult.Output
            if ($installOut.Trim()) { Write-Host $installOut.Trim() }
            if ($installOut -notmatch 'install bundle successfully') { Fail 'The tablet did not report a successful install.' }
        }
        if ($Launch) {
            Write-Host 'Launching Bellnote...'
            $startResult = Invoke-Native $hdc @('shell', 'aa', 'start', '-a', 'EntryAbility', '-b', $BundleName)
            if ($startResult.Output.Trim()) { Write-Host $startResult.Output.Trim() }
        }
    } finally {
        Pop-Location
    }
}
