@echo off
setlocal
cd /d "%~dp0.."

where node >nul 2>nul
if errorlevel 1 (
  echo [ERROR] Node.js 18+ not found. Please install: https://nodejs.org/
  exit /b 1
)

echo === Running patcher tests ===
node "tests\patcher.test.js"
if errorlevel 1 exit /b 1

echo === Running update-check tests ===
node "tests\update-check.test.js"
if errorlevel 1 exit /b 1

echo [OK] All tests passed.
exit /b 0
