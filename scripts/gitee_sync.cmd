@echo off
rem Local Gitee re-upload entry: token/owner/repo, TAG and APK_PATH are found automatically.
rem Usage: scripts\gitee_sync.cmd [--latest]
rem (ASCII-only on purpose: cmd.exe reads .cmd in the local ANSI codepage.)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0gitee_sync_auto.ps1" %*
