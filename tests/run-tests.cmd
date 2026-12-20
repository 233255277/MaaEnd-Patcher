@echo off
setlocal
cd /d "%~dp0.."

set "NODE_EXE=%~dp0..\runtime\node.exe"
if exist "%NODE_EXE%" goto run
set "NODE_EXE="
where node >nul 2>nul
if errorlevel 1 goto no_node
set "NODE_EXE=node"
goto run

:no_node
echo [ERROR] Bundled Node.js runtime not found: runtime\node.exe
echo Please re-extract the complete release package.
exit /b 1

:run
rem Cache ACL/junction isolated tests (tests\cache-block.test.ps1, 217 assertions) are invoked at the end of tests\gui-settings.test.ps1.
echo === Running patcher tests ===
"%NODE_EXE%" "tests\patcher.test.js"
if errorlevel 1 exit /b 1

echo === Running locale/i18n tests ===
"%NODE_EXE%" --test "tests\locale-i18n.test.js"
if errorlevel 1 exit /b 1

echo === Running update-check tests ===
"%NODE_EXE%" "tests\update-check.test.js"
if errorlevel 1 exit /b 1

echo === Running adversarial state-interaction tests ===
"%NODE_EXE%" --test "tests\adversarial-qa.test.js"
if errorlevel 1 exit /b 1

echo === Running GUI settings tests ===
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "tests\gui-settings.test.ps1"
if errorlevel 1 exit /b 1

echo === Running Node.js dependency installer tests ===
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "tests\node-install.test.ps1"
if errorlevel 1 exit /b 1

echo [OK] All tests passed.
exit /b 0
