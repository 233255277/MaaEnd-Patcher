@echo off
rem MaaEnd Patcher GUI Launcher (hidden window)
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0MaaEndPatcherGUI.ps1"
