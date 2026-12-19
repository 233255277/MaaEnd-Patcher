@echo off
setlocal
cd /d "%~dp0.."

set "PS_EXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%PS_EXE%" set "PS_EXE=powershell.exe"

echo === Running real GUI end-to-end tests (7 scenarios: main + assets-N01 + partial + start-stop + delay-only-N02 + version-keep + v030-ui-cdk-log) ===
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0gui-e2e.ps1" %*
exit /b %errorlevel%
