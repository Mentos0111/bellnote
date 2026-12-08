@echo off
rem Release entry (local execution policy is Restricted, so always go through Bypass).
rem Same arguments as release.ps1, e.g. scripts\release.cmd -DryRun
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0release.ps1" %*
