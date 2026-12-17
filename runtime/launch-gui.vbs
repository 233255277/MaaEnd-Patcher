Option Explicit
Dim fso, shell, runtimeDir, rootDir, guiPath, env, psCommand
Set fso = CreateObject("Scripting.FileSystemObject")
Set shell = CreateObject("WScript.Shell")

runtimeDir = fso.GetParentFolderName(WScript.ScriptFullName)
rootDir = fso.GetParentFolderName(runtimeDir)
guiPath = runtimeDir & "\MaaEndPatcherGUI.dat"

Set env = shell.Environment("PROCESS")
env("MAAEND_PATCHER_HOME") = rootDir
env("MAAEND_PATCHER_GUI") = guiPath

psCommand = "powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -Command ""& ([ScriptBlock]::Create([IO.File]::ReadAllText($env:MAAEND_PATCHER_GUI, [Text.Encoding]::UTF8)))"""
shell.Run psCommand, 0, False
