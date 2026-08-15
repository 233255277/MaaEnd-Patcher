@echo off
rem MaaEnd Patch Only
rem Apply patches without starting MaaEnd.
cd /d "%~dp0"

where node >nul 2>nul
if errorlevel 1 (
  echo [ERROR] Node.js not found. Please install: https://nodejs.org/
  pause
  exit /b 1
)

node "%~dp0maaend-patcher.js" "%~dp0"
if errorlevel 1 (
  echo [ERROR] Patch failed.
  pause
  exit /b 1
)

echo [OK] Patch applied.
pause
