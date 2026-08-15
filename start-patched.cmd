@echo off
rem MaaEnd Patched Launcher
rem Apply patches before starting MaaEnd.
cd /d "%~dp0"

where node >nul 2>nul
if errorlevel 1 (
  echo [ERROR] Node.js not found. Please install: https://nodejs.org/
  pause
  exit /b 1
)

node "%~dp0maaend-patcher.js" "%~dp0"
if errorlevel 1 (
  echo [ERROR] Patch failed. MaaEnd not started.
  pause
  exit /b 1
)

echo [OK] Starting MaaEnd...
start "" "%~dp0MaaEnd.exe"
