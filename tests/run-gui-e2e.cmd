@echo off
setlocal
cd /d "%~dp0.."

set "PS_EXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%PS_EXE%" set "PS_EXE=powershell.exe"

echo === Running real GUI end-to-end tests (main + assets/config-N01 + partial-launch + start-stop + delay-only-N02) ===
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0gui-e2e.ps1" %*
exit /b %errorlevel%
