@echo off
rem CHANGELOG draft entry (same arguments as changelog_draft.ps1).
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0changelog_draft.ps1" %*
